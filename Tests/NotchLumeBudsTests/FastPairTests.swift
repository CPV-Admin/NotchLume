import XCTest
@testable import NotchLumeBuds

final class FastPairTests: XCTestCase {
    func testDiscoverableModelID() {
        // Anúncio real dos CMF Buds Pro 2 em modo de emparelhamento.
        XCTAssertEqual(FastPairParser.parse([0xF2, 0x95, 0x66]), .discoverable(modelID: "F29566"))
    }

    func testCMFNotDiscoverableHasNoBattery() {
        // Os CMF mandam FE2C=[00 00]: nada de bateria.
        XCTAssertEqual(FastPairParser.parse([0x00, 0x00]),
                       .notDiscoverable(showUI: true, battery: nil, batteryShowUI: false))
    }

    func testBatteryField() {
        // flags, filtro (tipo 0, 2 bytes), bateria com UI (tipo 3, 3 bytes): esq. 80, dir. 70 a carregar, caixa desconhecida.
        let bytes: [UInt8] = [0x00, 0x20, 0xAA, 0xBB, 0x33, 0x50, 0xC6, 0x7F]
        guard case .notDiscoverable(let showUI, let battery, let batteryShowUI)? = FastPairParser.parse(bytes) else {
            return XCTFail("esperava notDiscoverable")
        }
        XCTAssertTrue(showUI)
        XCTAssertTrue(batteryShowUI)
        XCTAssertEqual(battery?.left, BatteryLevel(percent: 80, charging: false))
        XCTAssertEqual(battery?.right, BatteryLevel(percent: 70, charging: true))
        XCTAssertNil(battery?.caseLevel)
    }

    func testHiddenBatteryAndSaltAreSkipped() {
        // salt (tipo 1, 1 byte), bateria sem UI (tipo 4).
        let bytes: [UInt8] = [0x00, 0x11, 0x42, 0x34, 0x64, 0x64, 0x32]
        guard case .notDiscoverable(let showUI, let battery, let batteryShowUI)? = FastPairParser.parse(bytes) else {
            return XCTFail("esperava notDiscoverable")
        }
        XCTAssertFalse(showUI)
        XCTAssertFalse(batteryShowUI)
        XCTAssertEqual(battery, BatteryInfo(left: .init(percent: 100, charging: false),
                                            right: .init(percent: 100, charging: false),
                                            caseLevel: .init(percent: 50, charging: false)))
    }

    func testTruncatedFieldStops() {
        XCTAssertEqual(FastPairParser.parse([0x00, 0x33, 0x50, 0x60]),
                       .notDiscoverable(showUI: false, battery: nil, batteryShowUI: false))
    }

    func testEmpty() {
        XCTAssertNil(FastPairParser.parse([]))
    }
}
