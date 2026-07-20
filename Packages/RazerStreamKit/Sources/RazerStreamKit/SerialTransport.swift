import Foundation
import IOKit
import IOKit.usb
import IOKit.serial

// Finds the Razer Stream Controller by VID/PID and opens a serial connection
// using IOKit + POSIX termios + DispatchIO.

/// A synchronous serial transport whose mutable descriptor state is protected
/// by `stateLock`. Reads deliberately happen outside the lock so `close()` can
/// close the descriptor and unblock a pending POSIX `read()`.
public final class SerialTransport: @unchecked Sendable {

    // MARK: - Public

    public let devicePath: String

    public init(devicePath: String) {
        self.devicePath = devicePath
    }

    // MARK: - Device Discovery

    /// Returns the /dev/cu.* path for the first matching Razer Stream Controller.
    public static func findDevice(
        vendorID: UInt16 = RazerStreamController.vendorID,
        productID: UInt16 = RazerStreamController.productID
    ) throws -> String {
        let matchingDict = IOServiceMatching(kIOSerialBSDServiceValue)
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDict, &iterator)
        guard result == KERN_SUCCESS else {
            throw TransportError.iokit("IOServiceGetMatchingServices failed: \(result)")
        }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }

            // Walk up the parent tree to find the USB device with our VID/PID
            guard matchesVIDPID(service: service, vendorID: vendorID, productID: productID) else {
                continue
            }

            // Get the BSD path (e.g. /dev/cu.usbmodem14401)
            if let path = serialBSDPath(for: service) {
                return path
            }
        }

        throw TransportError.deviceNotFound(
            "No Razer Stream Controller found (VID=0x\(String(vendorID, radix: 16)) PID=0x\(String(productID, radix: 16)))"
        )
    }

    /// Returns every supported Razer controller with its concrete model.
    public static func discoverDevices() throws -> [DiscoveredDevice] {
        var devices: [DiscoveredDevice] = []
        for model in DeviceModel.allCases {
            if let path = try? findDevice(vendorID: model.vendorID, productID: model.productID) {
                devices.append(DiscoveredDevice(path: path, model: model))
            }
        }
        return devices
    }

    public static func findDevice(model: DeviceModel) throws -> String {
        try findDevice(vendorID: model.vendorID, productID: model.productID)
    }

    // MARK: - Open / Close

    // Separate descriptors for read and write, mirroring the proven-working
    // shell pattern (`cat port &` + `printf > port`). A single O_RDWR fd
    // never receives data from this device's CDC interface.
    private let stateLock = NSLock()
    private var readFD: Int32 = -1
    private var writeFD: Int32 = -1
    private var readThread: Thread?
    private var readThreadFinished: DispatchSemaphore?
    private var keepReading = false

    /// Opens the serial port (separate read and write descriptors) and
    /// configures termios.
    public func open() throws {
        // Configure termios via a throwaway fd first, exactly like `stty -f`
        let cfgFD = Darwin.open(devicePath, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard cfgFD >= 0 else {
            throw TransportError.openFailed(devicePath, errno)
        }
        do {
            try configureTermios(fd: cfgFD)
        } catch {
            Darwin.close(cfgFD)
            throw error
        }
        // Discard anything still sitting in the kernel's serial buffers from
        // before this session opened the port. On a warm reconnect (app
        // relaunched, device never unplugged) stale bytes can otherwise be
        // there waiting, and get fed straight into the handshake/frame
        // parser as soon as reading starts, confusing it into thinking the
        // handshake failed or a frame is malformed.
        tcflush(cfgFD, TCIOFLUSH)
        // Assert DTR + RTS so the device knows a host is listening
        var modemBits: Int32 = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(cfgFD, TIOCMBIS, &modemBits)
        Darwin.close(cfgFD)

        let openedReadFD = Darwin.open(devicePath, O_RDONLY | O_NOCTTY)
        guard openedReadFD >= 0 else {
            throw TransportError.openFailed(devicePath, errno)
        }

        let openedWriteFD = Darwin.open(devicePath, O_WRONLY | O_NOCTTY)
        guard openedWriteFD >= 0 else {
            Darwin.close(openedReadFD)
            throw TransportError.openFailed(devicePath, errno)
        }

        stateLock.withLock {
            readFD = openedReadFD
            writeFD = openedWriteFD
        }
    }

    public func close() {
        let (descriptors, thread, finished) = stateLock.withLock {
            () -> ((read: Int32, write: Int32), Thread?, DispatchSemaphore?) in
            keepReading = false
            let descriptors = (readFD, writeFD)
            readFD = -1
            writeFD = -1
            return (descriptors, readThread, readThreadFinished)
        }
        if descriptors.read >= 0 {
            Darwin.close(descriptors.read)   // unblocks any pending read()
        }
        if descriptors.write >= 0 {
            Darwin.close(descriptors.write)
        }

        // Wait for the read thread to actually exit before returning, so a
        // stale thread can't survive into the next open()/reconnect. Skip the
        // join when close() is being called *from* the read thread itself
        // (via onDisconnect) — a thread can't wait on its own completion.
        if let thread, let finished, Thread.current !== thread {
            // The read thread only takes stateLock briefly (readingState);
            // we hold no lock here, so it can finish and signal.
            _ = finished.wait(timeout: .now() + 2)
            stateLock.withLock {
                if readThread === thread {
                    readThread = nil
                    readThreadFinished = nil
                }
            }
        }
    }

    // MARK: - Async Read

    /// Starts a background thread that blocks on read() and calls `handler`
    /// for each chunk of bytes. `onDisconnect` fires once if the port dies
    /// (USB unplugged, read error, or a run of EOFs). Call after `open()`.
    public func startReading(
        handler: @escaping @Sendable (Data) -> Void,
        onDisconnect: @escaping @Sendable () -> Void = {}
    ) throws {
        guard stateLock.withLock({ readFD >= 0 }) else { throw TransportError.notOpen }

        let debug = ProcessInfo.processInfo.environment["RSTREAM_DEBUG"] != nil
        stateLock.withLock { keepReading = true }
        // Signaled when the read thread exits, so close() can join it. Captured
        // locally by the thread body so it survives the property being cleared.
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            defer { finished.signal() }
            var buf = [UInt8](repeating: 0, count: 4096)
            if debug { print("[read-thread] started, fd=\(self?.readingState().fd ?? -99)") }
            var zeroReads = 0
            var disconnected = false
            while let self {
                let state = self.readingState()
                guard state.keepReading, state.fd >= 0 else { break }
                let n = Darwin.read(state.fd, &buf, buf.count)
                if n > 0 {
                    if debug { print("[read-thread] got \(n) bytes") }
                    zeroReads = 0
                    handler(Data(buf[0..<n]))
                } else if n == 0 {
                    // With VMIN=1 a live port blocks; a flood of instant EOFs
                    // means the device was pulled. Treat a sustained run as a
                    // disconnect rather than spinning forever.
                    zeroReads += 1
                    if zeroReads >= 200 {
                        disconnected = true
                        break
                    }
                    usleep(5000)      // 5ms; avoid a busy spin on a dead port
                } else {
                    if errno == EINTR { continue }
                    // Any real read error on a serial port means it's gone
                    if self.readingState().keepReading {
                        if debug { print("[read-thread] read failed: errno \(errno) (\(String(cString: strerror(errno))))") }
                        disconnected = true
                    }
                    break
                }
            }
            if debug { print("[read-thread] exiting (disconnected=\(disconnected))") }
            // Only signal if we weren't asked to stop (close() sets keepReading=false)
            if disconnected, let self, self.readingState().keepReading {
                onDisconnect()
            }
        }
        thread.name = "com.razerstream.serial-read"
        thread.qualityOfService = .userInteractive
        stateLock.withLock {
            readThread = thread
            readThreadFinished = finished
        }
        thread.start()
    }

    // MARK: - Write

    public func write(_ data: Data) throws {
        let fd = stateLock.withLock { writeFD }
        guard fd >= 0 else { throw TransportError.notOpen }
        let written = data.withUnsafeBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return 0 }
            return Darwin.write(fd, base, data.count)
        }
        if written < 0 {
            throw TransportError.writeFailed(errno)
        }
    }

    private func readingState() -> (keepReading: Bool, fd: Int32) {
        stateLock.withLock { (keepReading, readFD) }
    }

    // MARK: - Termios configuration

    private func configureTermios(fd: Int32) throws {
        var tios = termios()
        guard tcgetattr(fd, &tios) == 0 else {
            throw TransportError.termiosFailed("tcgetattr", errno)
        }

        cfmakeraw(&tios)

        // 9600 8N1, no flow control — mirrors the config `stty raw` produces,
        // which is confirmed working with this device. Notably: ONE stop bit
        // (CSTOPB off) and carrier handling left on (CLOCAL off, HUPCL on);
        // the device's CDC firmware ignores frames sent with other settings.
        cfsetispeed(&tios, speed_t(B9600))
        cfsetospeed(&tios, speed_t(B9600))

        tios.c_cflag &= ~UInt(PARENB)               // no parity
        tios.c_cflag &= ~UInt(CSTOPB)               // 1 stop bit
        tios.c_cflag &= ~UInt(CSIZE)
        tios.c_cflag |= UInt(CS8)                   // 8 data bits
        tios.c_cflag &= ~UInt(CRTSCTS)              // no hardware flow control
        tios.c_cflag &= ~UInt(CLOCAL)
        tios.c_cflag |= UInt(CREAD | HUPCL)

        // VMIN=1: block until at least one byte arrives. VMIN=0 would make
        // read() return 0 on an idle port, which DispatchIO treats as EOF
        // and permanently stops the read stream.
        withUnsafeMutableBytes(of: &tios.c_cc) { ptr in
            ptr[Int(VMIN)]  = 1
            ptr[Int(VTIME)] = 0
        }

        guard tcsetattr(fd, TCSANOW, &tios) == 0 else {
            throw TransportError.termiosFailed("tcsetattr", errno)
        }
    }

    // MARK: - IOKit helpers

    private static func matchesVIDPID(service: io_object_t, vendorID: UInt16, productID: UInt16) -> Bool {
        var parent: io_object_t = IO_OBJECT_NULL
        var current = service
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        // Walk up the IORegistry tree to find the USB device node
        while true {
            let vid = ioRegistryInteger(service: current, key: "idVendor")
            let pid = ioRegistryInteger(service: current, key: "idProduct")
            if let vid = vid, let pid = pid {
                return UInt16(vid) == vendorID && UInt16(pid) == productID
            }
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS,
                  parent != IO_OBJECT_NULL else {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return false
    }

    private static func serialBSDPath(for service: io_object_t) -> String? {
        let key = kIOCalloutDeviceKey as CFString
        guard let cfValue = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String else {
            return nil
        }
        return cfValue
    }

    private static func ioRegistryInteger(service: io_object_t, key: String) -> Int? {
        guard let cfValue = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() else { return nil }
        return (cfValue as? Int) ?? (cfValue as? NSNumber).map { $0.intValue }
    }
}

// MARK: - Errors

public enum TransportError: Error, CustomStringConvertible {
    case deviceNotFound(String)
    case openFailed(String, Int32)
    case termiosFailed(String, Int32)
    case notOpen
    case writeFailed(Int32)
    case iokit(String)

    public var description: String {
        switch self {
        case .deviceNotFound(let msg):  return "Device not found: \(msg)"
        case .openFailed(let p, let e): return "Failed to open \(p): errno \(e)"
        case .termiosFailed(let fn, let e): return "\(fn) failed: errno \(e)"
        case .notOpen:                  return "Serial port not open"
        case .writeFailed(let e):       return "Write failed: errno \(e)"
        case .iokit(let msg):           return "IOKit error: \(msg)"
        }
    }
}
