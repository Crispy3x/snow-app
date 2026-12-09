import XCTest
@testable import RidgelineCore

final class AppearanceDefaultTests: XCTestCase {
    func testNewInstallOpensDark() {
        var p = BusinessProfile()
        XCTAssertEqual(p.resolvedAppearance, "dark")
        XCTAssertTrue(p.migrateAppearanceToDarkDefault())
        XCTAssertEqual(p.resolvedAppearance, "dark")
        XCTAssertEqual(p.appearanceMigratedToDarkDefault, true)
    }

    func testStoredMatchMyDeviceMovesToDarkOnce() {
        var p = BusinessProfile()
        p.appearance = "system"
        XCTAssertTrue(p.migrateAppearanceToDarkDefault())
        XCTAssertEqual(p.appearance, "dark")
        // Picking Match my device again afterwards is kept: the move does not run twice.
        p.appearance = "system"
        XCTAssertFalse(p.migrateAppearanceToDarkDefault())
        XCTAssertEqual(p.appearance, "system")
        XCTAssertEqual(p.resolvedAppearance, "system")
    }

    func testLightChoiceIsKept() {
        var p = BusinessProfile()
        p.appearance = "light"
        p.migrateAppearanceToDarkDefault()
        XCTAssertEqual(p.resolvedAppearance, "light")
    }

    func testOldSavedFileWithoutTheFlagDecodesAndMigrates() throws {
        var old = AppData()
        old.profile.appearance = "system"
        old.profile.appearanceMigratedToDarkDefault = nil
        let bytes = try FileStore.encoder.encode(old)
        var back = try FileStore.decoder.decode(AppData.self, from: bytes)
        XCTAssertNil(back.profile.appearanceMigratedToDarkDefault)
        XCTAssertTrue(back.profile.migrateAppearanceToDarkDefault())
        XCTAssertEqual(back.profile.resolvedAppearance, "dark")
    }

    func testTheFlagStaysOnThePhoneAndIsNotShared() {
        var p = BusinessProfile()
        p.appearanceMigratedToDarkDefault = true
        XCTAssertNil(AccountMoneySettings.shared(p).appearanceMigratedToDarkDefault)
    }
}
