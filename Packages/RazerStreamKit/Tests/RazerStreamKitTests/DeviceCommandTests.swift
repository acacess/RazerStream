import XCTest
@testable import RazerStreamKit

final class DeviceCommandTests: XCTestCase {

    func testSetBrightnessEncoding() {
        let (cmd, payload) = try! DeviceCommand.setBrightness(7).encode()
        XCTAssertEqual(cmd, .setBrightness)
        XCTAssertEqual(payload, Data([0x07]), "Single byte — a 0x00 prefix blanks the panel")
    }

    func testSetBrightnessClamped() {
        let (_, payload) = try! DeviceCommand.setBrightness(99).encode()
        XCTAssertEqual(payload[0], maxBrightness, "Should clamp to maxBrightness")
    }

    func testSetButtonColor() {
        let (cmd, payload) = try! DeviceCommand.setButtonColor(button: 3, r: 255, g: 128, b: 0).encode()
        XCTAssertEqual(cmd, .setColor)
        XCTAssertEqual(payload, Data([0x03, 255, 128, 0]))
    }

    func testButtonImageOffset() {
        // Button 4 is row=1, col=0 → x=60 (center offset), y=90
        let image = Data(repeating: 0, count: 90 * 90 * 2)
        let (cmd, payload) = try! DeviceCommand.setButtonImage(button: 4, rgb565: image).encode()
        XCTAssertEqual(cmd, .frameBuffer)
        // payload[0..1] = display ID "\0M", then x(2), y(2), w(2), h(2)
        XCTAssertEqual(payload[0], 0x00)
        XCTAssertEqual(payload[1], 0x4D)
        let x = Int(payload[2]) << 8 | Int(payload[3])
        let y = Int(payload[4]) << 8 | Int(payload[5])
        XCTAssertEqual(x, 60)
        XCTAssertEqual(y, 90)
    }

    func testVibrateEncoding() {
        let (cmd, payload) = try! DeviceCommand.vibrate(.short).encode()
        XCTAssertEqual(cmd, .setVibration)
        XCTAssertEqual(payload, Data([Haptic.short.rawValue]))
    }

    func testRequestVersion() {
        let (cmd, payload) = try! DeviceCommand.requestVersion.encode()
        XCTAssertEqual(cmd, .version)
        XCTAssertTrue(payload.isEmpty)
    }

    func testReset() {
        let (cmd, _) = try! DeviceCommand.reset.encode()
        XCTAssertEqual(cmd, .reset)
    }

    func testStreamControllerXKeyCoordinates() {
        let image = Data(repeating: 0, count: 96 * 96 * 2)
        let expected: [(Int, Int, Int)] = [(0, 0, 0), (4, 384, 0), (5, 0, 96), (14, 384, 192)]

        for (index, x, y) in expected {
            let (_, payload) = try! DeviceCommand.setButtonImage(button: index, rgb565: image)
                .encode(for: .streamControllerX)
            XCTAssertEqual(payload.readUInt16BE(at: 2), UInt16(x), "key \(index) x")
            XCTAssertEqual(payload.readUInt16BE(at: 4), UInt16(y), "key \(index) y")
            XCTAssertEqual(payload.readUInt16BE(at: 6), 96)
            XCTAssertEqual(payload.readUInt16BE(at: 8), 96)
            XCTAssertEqual(payload.count, 10 + 96 * 96 * 2)
        }
    }

    func testStreamControllerXInputIDs() {
        XCTAssertEqual(RazerStreamDevice.streamControllerXKeyIndex(forRawButtonID: 0x1B), 0)
        XCTAssertEqual(RazerStreamDevice.streamControllerXKeyIndex(forRawButtonID: 0x29), 14)
        XCTAssertNil(RazerStreamDevice.streamControllerXKeyIndex(forRawButtonID: 0x1A))

        guard case .keyPress(let first, let firstPressed)? = DeviceEvent.streamControllerXKeyEvent(
            rawButtonID: 0x1B, pressed: true
        ) else {
            return XCTFail("Expected an X key press event")
        }
        XCTAssertEqual(first, 0)
        XCTAssertTrue(firstPressed)

        guard case .keyPress(let last, let lastPressed)? = DeviceEvent.streamControllerXKeyEvent(
            rawButtonID: 0x29, pressed: false
        ) else {
            return XCTFail("Expected an X key release event")
        }
        XCTAssertEqual(last, 14)
        XCTAssertFalse(lastPressed)
    }

    func testStreamControllerXRejectsUnsupportedOutput() {
        XCTAssertThrowsError(try DeviceCommand.setButtonColor(button: 7, r: 1, g: 2, b: 3)
            .encode(for: .streamControllerX))
        XCTAssertThrowsError(try DeviceCommand.vibrate(.short).encode(for: .streamControllerX))
    }
}
