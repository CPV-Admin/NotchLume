import XCTest
@testable import NotchLumeBuds

/// Bytes reais dos anúncios dos CMF Buds Pro 2 (3C:B0:ED:C4:45:E7, confirmado no system_profiler).
final class ClassicAddressTests: XCTestCase {
    let cmf = "3C:B0:ED:C4:45:E7"
    let bare: [UInt8] = [0xE7, 0x45, 0xC4, 0xED, 0xB0, 0x3C]
    let nothing: [UInt8] = [0xCB, 0x0C, 0x01, 0x01, 0xB1, 0x72, 0xE7, 0x45, 0xC4, 0xED, 0xB0, 0x3C]
    let swiftPair: [UInt8] = [0x06, 0x00, 0x03, 0x01, 0x80, 0xE7, 0x45, 0xC4, 0xED, 0xB0, 0x3C,
                              0x04, 0x04, 0x24, 0xCB, 0x0C]

    func testBareSixBytes() {
        XCTAssertEqual(ClassicAddress.address(from: bare, isPaired: { _ in false }), cmf)
    }

    func testNothingCompanyData() {
        XCTAssertEqual(ClassicAddress.nothing(nothing), cmf)
        XCTAssertEqual(ClassicAddress.address(from: nothing, isPaired: { _ in false }), cmf)
    }

    func testSwiftPair() {
        XCTAssertEqual(ClassicAddress.swiftPair(swiftPair), cmf)
        XCTAssertEqual(ClassicAddress.address(from: swiftPair, isPaired: { _ in false }), cmf)
    }

    func testPairedCandidateWins() {
        // Swift Pair diz uma coisa, os últimos bytes outra: ganha o que já está emparelhado.
        var m = swiftPair
        m[5] = 0x11 // Swift Pair passa a dizer 3C:B0:ED:C4:45:11
        let nothingStyle: [UInt8] = [0xCB, 0x0C] + m.dropFirst(2)
        XCTAssertNil(ClassicAddress.swiftPair(nothingStyle))
        let paired = ClassicAddress.format(Array(nothingStyle.suffix(6)))
        XCTAssertEqual(ClassicAddress.address(from: nothingStyle, isPaired: { $0 == paired }), paired)
        // Com Swift Pair válido e nenhum emparelhado, ganha o Swift Pair.
        XCTAssertEqual(ClassicAddress.address(from: m, isPaired: { _ in false }), "3C:B0:ED:C4:45:11")
    }

    func testRandomAddressIsRejected() {
        // Primeiro byte (depois de inverter) 0x7A: bit 0x02 a 1 → administrado localmente.
        let random: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x7A]
        XCTAssertNil(ClassicAddress.address(from: random, isPaired: { _ in false }))
        XCTAssertFalse(ClassicAddress.isPublic("00:00:00:00:00:00"))
    }

    func testOtherVendorTrailingBytesIgnored() {
        // Apple (0x004C) com 6 bytes no fim: não é Nothing nem Swift Pair.
        let apple: [UInt8] = [0x4C, 0x00, 0x10, 0x05, 0xE7, 0x45, 0xC4, 0xED, 0xB0, 0x3C]
        XCTAssertNil(ClassicAddress.address(from: apple, isPaired: { _ in false }))
    }

    func testNormalize() {
        XCTAssertEqual(ClassicAddress.normalize("3c-b0-ed-c4-45-e7"), cmf)
        XCTAssertEqual(ClassicAddress.normalize("7cfe6274ab87"), "7C:FE:62:74:AB:87")
    }
}
