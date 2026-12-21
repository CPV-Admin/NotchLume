import XCTest
@testable import NotchLumeBuds

final class PresenceTriggerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testFarIsIgnored() {
        var t = PresenceTrigger()
        XCTAssertEqual(t.observe(key: "a", rssi: -80, at: t0), .ignore)
        XCTAssertEqual(t.observe(key: "a", rssi: 127, at: t0), .ignore)
    }

    func testAppearThenUpdate() {
        var t = PresenceTrigger()
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0), .appear)
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0 + 5), .update)
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0 + 19), .update)
    }

    func testCooldownAfterAbsence() {
        var t = PresenceTrigger()
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0), .appear)
        // Caixa fechada 20 s e aberta outra vez: ainda dentro dos 60 s de pausa.
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0 + 20), .update)
        // Fechada mais de 15 s e já passaram os 60 s: aparece outra vez.
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0 + 90), .appear)
    }

    func testKeysAreIndependent() {
        var t = PresenceTrigger()
        XCTAssertEqual(t.observe(key: "a", rssi: -40, at: t0), .appear)
        XCTAssertEqual(t.observe(key: "b", rssi: -40, at: t0 + 1), .appear)
    }
}
