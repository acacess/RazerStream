import Foundation

// MARK: - Events emitted by the device

public enum DeviceEvent: Sendable {
    /// A logical LCD key, used by the Stream Controller X.
    case keyPress(index: Int, pressed: Bool)
    case buttonPress(id: Int, pressed: Bool)
    case knobRotate(id: Int, delta: Int)
    case touchStart(x: Int, y: Int, touchID: Int)
    case touchMove(x: Int, y: Int, touchID: Int)
    case touchEnd(x: Int, y: Int, touchID: Int)
    case connected
    case disconnected(reason: String)
    case firmwareVersion(String)
    case serialNumber(String)
    case error(Swift.Error)
}

extension DeviceEvent: CustomStringConvertible {
    public var description: String {
        switch self {
        case .keyPress(let index, let pressed):
            return "Key \(index + 1) \(pressed ? "pressed" : "released")"
        case .buttonPress(let id, let pressed):
            return "Button \(id) \(pressed ? "pressed" : "released")"
        case .knobRotate(let id, let delta):
            return "Knob \(id) \(delta > 0 ? "+\(delta)" : "\(delta)")"
        case .touchStart(let x, let y, let tid):
            return "Touch start  (\(x), \(y))  id=\(tid)"
        case .touchMove(let x, let y, let tid):
            return "Touch move   (\(x), \(y))  id=\(tid)"
        case .touchEnd(let x, let y, let tid):
            return "Touch end    (\(x), \(y))  id=\(tid)"
        case .connected:
            return "Device connected"
        case .disconnected(let reason):
            return "Device disconnected: \(reason)"
        case .firmwareVersion(let v):
            return "Firmware: \(v)"
        case .serialNumber(let s):
            return "Serial: \(s)"
        case .error(let e):
            return "Error: \(e)"
        }
    }
}

// MARK: - Button → grid coordinate helpers

public extension DeviceEvent {
    static func streamControllerXKeyEvent(rawButtonID: Int, pressed: Bool) -> DeviceEvent? {
        guard let index = RazerStreamDevice.streamControllerXKeyIndex(forRawButtonID: rawButtonID) else {
            return nil
        }
        return .keyPress(index: index, pressed: pressed)
    }

    static func gridPosition(forKey index: Int, model: DeviceModel) -> (col: Int, row: Int)? {
        guard index >= 0 && index < model.keyCount else { return nil }
        return (col: index % model.keyColumns, row: index / model.keyColumns)
    }
}
