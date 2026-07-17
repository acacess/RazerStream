import XCTest
@testable import RazerStreamApp
import RazerStreamKit

final class ProfileTests: XCTestCase {
    func testLegacyProfileDefaultsToOriginalController() throws {
        let data = Data("{\"name\":\"Legacy\"}".utf8)
        let profile = try JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(profile.deviceModel, .streamController)
        XCTAssertEqual(profile.pages[0].tiles.count, 12)
        XCTAssertEqual(profile.pages[0].knobs.count, 6)
        XCTAssertEqual(profile.pages[0].buttons.count, 8)
    }

    func testXProfileHasOnlyFifteenKeys() {
        let profile = Profile(deviceModel: .streamControllerX)
        XCTAssertEqual(profile.pages[0].tiles.count, 15)
        XCTAssertTrue(profile.pages[0].knobs.isEmpty)
        XCTAssertTrue(profile.pages[0].buttons.isEmpty)
        XCTAssertTrue(profile.globalKnobs.isEmpty)
    }

    func testXProfileNormalizesPersistedControlArrays() throws {
        let data = Data("{\"deviceModel\":\"streamControllerX\",\"pages\":[{\"id\":\"00000000-0000-0000-0000-000000000001\",\"name\":\"X\",\"tiles\":[],\"knobs\":[{}],\"buttons\":[{}]}]}".utf8)
        let profile = try JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(profile.pages[0].tiles.count, 15)
        XCTAssertTrue(profile.pages[0].knobs.isEmpty)
        XCTAssertTrue(profile.pages[0].buttons.isEmpty)
    }

    func testLastActiveProfileIsRememberedPerModel() {
        let url = temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = ProfileStore(storeURL: url)
        let originalID = store.activeProfile.id
        store.activateProfile(for: .streamControllerX)
        let xID = store.activeProfile.id
        XCTAssertEqual(store.activeProfile.deviceModel, .streamControllerX)
        XCTAssertNotEqual(xID, originalID)

        let reloaded = ProfileStore(storeURL: url)
        reloaded.activateProfile(for: .streamController)
        XCTAssertEqual(reloaded.activeProfile.id, originalID)
        reloaded.activateProfile(for: .streamControllerX)
        XCTAssertEqual(reloaded.activeProfile.id, xID)
    }

    func testImportAndExportPreserveDeviceModel() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("RazerStreamProfileTests-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = directory.appendingPathComponent("source.json")
        let targetURL = directory.appendingPathComponent("target.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = ProfileStore(storeURL: sourceURL)
        source.activateProfile(for: .streamControllerX)
        let data = source.exportData(for: source.activeProfile.id)!
        let target = ProfileStore(storeURL: targetURL)
        XCTAssertTrue(target.importProfile(from: data))
        XCTAssertEqual(target.activeProfile.deviceModel, .streamControllerX)
        XCTAssertEqual(target.activeProfile.pages[0].tiles.count, 15)
    }

    private func temporaryStoreURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("RazerStreamProfileTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("profiles.json")
    }
}
