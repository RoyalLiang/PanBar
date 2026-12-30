import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class EastMoneyWebTests: XCTestCase {
    private let now = QuoteClock.compact("20260605103000", market: .a)!
    private let account = Portfolio(name: "Local", baseCurrency: .cny)
    private func data(mask: String = "12****5678", quantity: String = "700",
                      code: String = "600000") throws -> EastMoneyWeb.Snapshot {
        let rows = [[code, "示例", quantity, "200", "9.812"]]
        let bytes = try JSONSerialization.data(withJSONObject: ["rows": rows, "mask": mask] as [String: Any])
        return try EastMoneyWeb.Snapshot(json: String(decoding: bytes, as: UTF8.self))
    }

    private func saved() -> [Holding] {
        [Holding(portfolioID: account.id, symbol: SymbolID(code: "600000", market: .a),
                 name: "Alias", quantity: 700, costPrice: 9.812)]
    }

    func testNavigationIsRestrictedAndOnlyPositionsCanBeRead() {
        for page in EastMoneyWeb.allCases {
            XCTAssertTrue(EastMoneyWeb.allows(page.url))
            XCTAssertEqual(EastMoneyWeb.canRead(page.url), page == .positions)
        }
        for address in ["http://jywg.18.cn/Search/Position", "https://jywg.18.cn.invalid/Search/Position",
                        "https://jywg.18.cn@invalid.example/Search/Position", "https://x@jywg.18.cn/Search/Position",
                        "https://jywg.18.cn:8443/Search/Position", "https://jywg.18.cn./Search/Position",
                        "file:///Search/Position", "about:blank", "data:text/plain,demo"] {
            XCTAssertFalse(EastMoneyWeb.allows(URL(string: address)))
            XCTAssertFalse(EastMoneyWeb.canRead(URL(string: address)))
        }
        for path in ["/Search/Position/Other", "/Search/Position?other", "/Search/Position#login",
                     "/Search%2FPosition", "/Search/Orders", "/Login", "/Trade/Buy"] {
            XCTAssertFalse(EastMoneyWeb.canRead(URL(string: "https://jywg.18.cn" + path)))
        }
        XCTAssertTrue(EastMoneyWeb.canRead(URL(string: "https://jywg.18.cn/Search/Position/")))
    }

    func testNoAccountMarkerMeansManualReviewOnly() throws {
        let snapshot = try EastMoneyWeb.Snapshot(json: #"{"rows":[["600000","示例","700","200","9.812"]]}"#)
        XCTAssertNil(snapshot.mask)
        XCTAssertThrowsError(try EastMoneyWeb.Grant(snapshot: snapshot, account: account, saved: saved(), now: now))
        XCTAssertThrowsError(try data(mask: "12345678"))
        XCTAssertThrowsError(try data(quantity: "100"))
        XCTAssertThrowsError(try data(code: "1"))
        XCTAssertThrowsError(try EastMoneyWeb.Snapshot(json: #"{"rows":[]}"#))
        XCTAssertThrowsError(try EastMoneyWeb.Snapshot(json: #"{"rows":[["000001","X","200","100","1","extra"]]}"#))
        XCTAssertThrowsError(try EastMoneyWeb.Snapshot(json: #"{"rows":[["000001","X\nY","200","100","1"]]}"#))
        XCTAssertThrowsError(try EastMoneyWeb.Grant(snapshot: data(quantity: "1000"), account: account, saved: saved(), now: now))
    }

    func testDifferentAccountSymbolOrTimeCannotReachWriter() throws {
        var grant = try EastMoneyWeb.Grant(snapshot: data(), account: account, saved: saved(), now: now)
        let later = now.addingTimeInterval(60)
        for different in [try data(mask: "13****9876"), try data(code: "000001")] {
            XCTAssertThrowsError(try grant.update(different, at: later) { _ in XCTFail(); return [] })
        }
        for seconds: TimeInterval in [-1, 1, 54, 101, 1800] {
            XCTAssertThrowsError(try grant.update(data(), at: now.addingTimeInterval(seconds)) { _ in XCTFail(); return [] })
        }
        let dayEnd = try XCTUnwrap(QuoteClock.compact("20260605235930", market: .a))
        let prior = try EastMoneyWeb.Grant(snapshot: data(), account: account, saved: saved(), now: dayEnd)
        XCTAssertThrowsError(try prior.validate(at: dayEnd.addingTimeInterval(60)))
    }

    func testFixedAuthorizationLifetimeAndSavedBaseline() throws {
        var holdings = saved()
        var grant = try EastMoneyWeb.Grant(snapshot: data(), account: account, saved: holdings, now: now)
        for minute in 1...29 {
            let next = try data(quantity: "800")
            let count = try grant.update(next, at: now.addingTimeInterval(60 * Double(minute))) { review in
                XCTAssertEqual(review.changes.first?.before, holdings.first)
                holdings[0].quantity = 800
                return holdings
            }
            XCTAssertEqual(count, minute == 1 ? 1 : 0)
        }
        XCTAssertThrowsError(try grant.update(data(), at: now.addingTimeInterval(1800)) { _ in XCTFail(); return [] })
    }
}
