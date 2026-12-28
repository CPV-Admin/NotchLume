import XCTest
@testable import NotchLumeParcels

/// Todos os códigos são inventados.
final class CarrierLinksTests: XCTestCase {
    private func link(_ code: String, _ key: Int?, _ site: String? = nil) -> CarrierLinks.Destination {
        CarrierLinks.destination(code: code, carrierKey: key, officialSite: site)
    }
    private func url(_ s: String) -> URL { URL(string: s)! }

    func testDPDDropsTheCheckLetter() {
        let expected = CarrierLinks.Destination.direct(url("https://tracking.dpd.pt/track-and-trace?reference=12345678901234"))
        XCTAssertEqual(link("12345678901234E", 100204), expected)
        XCTAssertEqual(link("1234 5678 9012 34", 100204), expected)
    }

    func testCTTAndCTTExpress() {
        let ctt = CarrierLinks.Destination.direct(url("https://appserver.ctt.pt/CustomerArea/PublicArea_Detail?ObjectCodeInput=RR123456785PT&SearchInput=RR123456785PT"))
        XCTAssertEqual(link("RR123456785PT", 16101), ctt)
        XCTAssertEqual(link("RR123456785PT", 100114), ctt)
        XCTAssertEqual(link("rr 123456785 pt", nil), ctt)
        XCTAssertEqual(link("0012345678901234567890", 100114),
                       .direct(url("https://www.cttexpress.com/localizador-de-envios/?sc=0012345678901234567890")))
    }

    func testYunExpressWithAndWithoutCarrier() {
        let yun = CarrierLinks.Destination.direct(url("https://www.yuntrack.com/parcelTracking?id=YT2612345678901234"))
        XCTAssertEqual(link("YT2612345678901234", 190008), yun)
        XCTAssertEqual(link("YT2612345678901234", nil), yun)
    }

    func testChosenCarrierBeatsTheCodeFormat() {
        XCTAssertEqual(link("RR123456785PT", 190012), .direct(url("https://track.yw56.com.cn/en/querydel?nums=RR123456785PT")))
    }

    func testHashLinksKeepTheCode() {
        XCTAssertEqual(link("4PX3000123456789CN", 190094).url.absoluteString, "https://track.4px.com/#/result/0/4PX3000123456789CN")
    }

    func testOtherCarriersOpenTheirOfficialSite() {
        XCTAssertEqual(link("123456789", 999, " https://example.com/"), .site(url("https://example.com/")))
        XCTAssertEqual(link("123456789", 100363, "https://www.vaspexpresso.pt/"),
                       .site(url("https://www.vaspexpresso.pt/pt/geral/track-and-trace/")))
    }

    func testUnknownCarrierAndUnsafeSitesFallBackTo17Track() {
        let fallback = CarrierLinks.Destination.fallback(url("https://t.17track.net/pt#nums=123456789"))
        XCTAssertEqual(link("123456789", nil), fallback)
        XCTAssertEqual(link("123456789", 999), fallback)
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "www.example.com", ""] {
            XCTAssertEqual(link("123456789", 999, bad), fallback, bad)
        }
    }
}
