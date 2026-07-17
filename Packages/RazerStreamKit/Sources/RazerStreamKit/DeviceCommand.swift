import Foundation

// MARK: - Commands sent to the device

public enum DeviceCommand {
    case setBrightness(UInt8)                          // 0–10
    case setButtonColor(button: Int, r: UInt8, g: UInt8, b: UInt8)
    case setButtonImage(button: Int, rgb565: Data)     // 90×90 px RGB565
    case setDisplayImage(display: DisplayID, x: Int, y: Int, w: Int, h: Int, rgb565: Data)
    case vibrate(Haptic)
    case requestVersion
    case requestSerial
    case reset
}

public enum DeviceCommandError: Error, LocalizedError, Sendable {
    case unsupported(DeviceModel, String)
    case invalidImageSize(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let model, let feature):
            "\(feature) is not supported by \(model.rawValue)"
        case .invalidImageSize(let expected, let actual):
            "Expected \(expected) RGB565 bytes, got \(actual)"
        }
    }
}

// MARK: - Serialization to protocol bytes (payload only, not the WS frame wrapper)

extension DeviceCommand {
    /// Returns (command byte, payload bytes) for the protocol frame.
    func encode(for model: DeviceModel = .streamController) throws -> (Command, Data) {
        switch self {

        case .setBrightness(let level):
            // Payload is a single byte 0–10. (A leading 0x00 gets read as
            // "brightness zero" and blanks the panel.)
            let clamped = min(level, maxBrightness)
            return (.setBrightness, Data([clamped]))

        case .setButtonColor(let btn, let r, let g, let b):
            guard model.capabilities.contains(.buttonLEDs) else {
                throw DeviceCommandError.unsupported(model, "Button LEDs")
            }
            // SET_COLOR payload: [buttonID, r, g, b]
            return (.setColor, Data([UInt8(btn), r, g, b]))

        case .setButtonImage(let button, let rgb565):
            guard button >= 0 && button < model.keyCount else {
                throw DeviceCommandError.unsupported(model, "Key \(button)")
            }
            let expected = model.keySize * model.keySize * 2
            guard rgb565.count == expected else {
                throw DeviceCommandError.invalidImageSize(expected: expected, actual: rgb565.count)
            }
            let col = button % model.keyColumns
            let row = button / model.keyColumns
            let x = model.centerXOffset + col * model.keySize
            let y = row * model.keySize
            let w = model.keySize
            let h = model.keySize
            return (.frameBuffer, Self.imagePayload(
                x: x, y: y, w: w, h: h,
                displayID: model.displayID,
                rgb565: rgb565
            ))

        case .setDisplayImage(_, let x, let y, let w, let h, let rgb565):
            return (.frameBuffer, Self.imagePayload(
                x: x, y: y, w: w, h: h,
                displayID: model.displayID,
                rgb565: rgb565
            ))

        case .vibrate(let haptic):
            guard model.capabilities.contains(.haptics) else {
                throw DeviceCommandError.unsupported(model, "Haptics")
            }
            return (.setVibration, Data([haptic.rawValue]))

        case .requestVersion:
            return (.version, Data())

        case .requestSerial:
            return (.serial, Data())

        case .reset:
            return (.reset, Data())
        }
    }

    // MARK: - Private helpers

    private static func imagePayload(
        x: Int, y: Int, w: Int, h: Int, displayID: [UInt8],
        rgb565: Data
    ) -> Data {
        // [display ID "\x00M" (2 bytes), x(2 BE), y(2 BE), w(2 BE), h(2 BE), pixels LE]
        var payload = Data(capacity: 2 + 8 + rgb565.count)
        payload.append(contentsOf: displayID)
        payload.appendUInt16BE(UInt16(x))
        payload.appendUInt16BE(UInt16(y))
        payload.appendUInt16BE(UInt16(w))
        payload.appendUInt16BE(UInt16(h))
        payload.append(rgb565)
        return payload
    }
}

// MARK: - Data helpers

extension Data {
    mutating func appendUInt16BE(_ value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    func readUInt16BE(at offset: Int) -> UInt16 {
        guard offset + 1 < count else { return 0 }
        return (UInt16(self[offset]) << 8) | UInt16(self[offset + 1])
    }
}
