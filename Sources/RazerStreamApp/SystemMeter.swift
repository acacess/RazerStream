import Foundation
import Darwin

// CPU and memory usage via the same public Mach host APIs Activity Monitor
// itself is built on; no private frameworks, no entitlements.
enum SystemMeter {
    // CPU usage is a delta between two tick snapshots, so it needs shared
    // state (the previous snapshot) across calls. Every call site is
    // nonisolated and may fire from more than one render Task, so the shared
    // state is guarded by `lock` for real — the `unsafe` opt-out is honored by
    // never touching these outside the lock, not by an unproven "always
    // serial" assumption.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastCPUTicks: host_cpu_load_info?
    nonisolated(unsafe) private static var cachedFraction: Double = 0
    nonisolated(unsafe) private static var lastSampleAt: Date?
    // Minimum spacing between real recomputes. Two meter widgets rendered
    // back to back (e.g. a meter tile plus a meter knob in one refresh cycle)
    // would otherwise diff a sub-millisecond tick window, read ~0%, and leave
    // the second widget stuck near zero. Below this interval we return the
    // last real fraction instead.
    private static let minSampleInterval: TimeInterval = 0.9

    /// Fraction (0...1) of total CPU used since the last sample. The first
    /// call after launch has nothing to diff against, so returns 0; calls
    /// closer together than `minSampleInterval` reuse the last real fraction.
    static func cpuUsage() -> Double {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        if let last = lastSampleAt, now.timeIntervalSince(last) < minSampleInterval {
            return cachedFraction
        }

        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return cachedFraction }
        lastSampleAt = now
        defer { lastCPUTicks = info }
        guard let last = lastCPUTicks else { return cachedFraction }

        let user = Double(info.cpu_ticks.0 &- last.cpu_ticks.0)
        let system = Double(info.cpu_ticks.1 &- last.cpu_ticks.1)
        let idle = Double(info.cpu_ticks.2 &- last.cpu_ticks.2)
        let nice = Double(info.cpu_ticks.3 &- last.cpu_ticks.3)
        let total = user + system + idle + nice
        guard total > 0 else { return cachedFraction }
        cachedFraction = (user + system + nice) / total
        return cachedFraction
    }

    /// Fraction (0...1) of physical memory in use (active + wired +
    /// compressed pages), roughly matching Activity Monitor's "Memory Used".
    static func memoryUsage() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }

        let pageSize = Double(getpagesize())
        let used = Double(stats.active_count + stats.wire_count + stats.compressor_page_count) * pageSize
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        guard total > 0 else { return 0 }
        return used / total
    }
}
