import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class BrokerFeedTests: XCTestCase {
    private let now = QuoteClock.compact("20260605103050", market: .a)!
    private let link = "2717d4d1-faba-42d6-aab4-26c9b86c995d"
    private let buy = """
        {"reference":"\(String(repeating: "1", count: 64))","code":"600000","side":"buy",
         "shares":100,"price":"10.00","time":"20260605103005","fee":"2.00"}
        """
    private let sell = """
        {"reference":"\(String(repeating: "2", count: 64))","code":"600000","side":"sell",
         "shares":200,"price":"11.00","time":"20260605103020","fee":"3.00"}
        """
    private func packet(_ time: String = "20260605103000", _ cash: String = "20000.00", _ total: Int = 800,
                        _ free: Int = 500, _ fills: [String] = [], connection: String? = nil) -> Data {
        let data = """
            {"version":1,"broker":"eastmoney","source":"emt","connection":"\(connection ?? link)",
             "capturedAt":"\(time)","cash":"\(cash)","positions":[{"code":"600000","total":\(total),"sellable":\(free)}],
             "fills":[\(fills.joined(separator: ","))]}
            """
        return Data(data.utf8)
    }
    private func start() throws -> BrokerFeed {
        try BrokerFeed(preview: .init(packet(), broker: .eastmoney, now: now))
    }

    func testAuthorizedRefreshFillsDeduplicationAndRevoke() throws {
        var feed = try start()
        let updated = packet("20260605103010", "18998.00", 900, 500, [buy, buy])
        XCTAssertThrowsError(try feed.refresh(updated, now: now))
        try feed.authorize(at: now)
        try feed.refresh(updated, now: now)
        XCTAssertEqual(feed.current.fills.count, 1)
        XCTAssertEqual(feed.result?.tradeMovement, -1002)
        XCTAssertTrue(try XCTUnwrap(feed.result).matches)
        try feed.refresh(updated, now: now)
        try feed.refresh(packet("20260605103030", "21195", 700, 300, [sell, buy]), now: now)
        XCTAssertEqual(feed.result?.added, 2)
        XCTAssertEqual(feed.result?.tradeMovement, 1195)
        XCTAssertTrue(try XCTUnwrap(feed.result).matches)
        let snapshot = feed.current
        var copy = snapshot.simulation
        let order = try copy.preview(.sell, code: "600000", quantity: "300", limit: "10")
        try copy.confirm(order)
        try copy.fill(order, shares: 300)
        XCTAssertEqual(feed.current, snapshot)
        feed.revoke()
        XCTAssertThrowsError(try feed.refresh(updated, now: now))
        XCTAssertEqual(feed.current, snapshot)
    }

    func testUnknownFeesAndPriorDifferencesStayVisible() throws {
        var feed = try start()
        try feed.authorize(at: now)
        let noFee = buy.replacingOccurrences(of: "\"2.00\"", with: "null")
        try feed.refresh(packet("20260605103010", "19000", 900, 500, [noFee]), now: now)
        XCTAssertEqual(feed.result?.missingFees, 1)
        XCTAssertEqual(feed.result?.residual, 0)
        XCTAssertFalse(try XCTUnwrap(feed.result).matches)
        for date in ["20260605103020", "20260605103030"] {
            try feed.refresh(packet(date, "18900", 950, 500, [noFee]), now: now)
            XCTAssertEqual(feed.result?.residual, -100)
            XCTAssertEqual(feed.result?.differences["600000"], 50)
        }
    }

    func testCrossAccountStaleMissingOrRevisedTradeStopsSync() throws {
        let revised = buy.replacingOccurrences(of: "10.00", with: "11.00")
        let accepted = packet("20260605103010", "18998", 900, 500, [buy])
        for bad in [
            packet("20260605103011", "18998", 900, 500, [buy], connection: UUID().uuidString),
            packet("20260605103011", "18998", 900, 500, []),
            packet("20260605103011", "18998", 900, 500, [revised]),
            packet("20260605103011", "18998", 900, 500, [buy, revised]),
            packet("20260605103009", "18998", 900, 500, [buy]),
            packet("20260605103010", "18997", 900, 500, [buy]),
            packet("20260605103011", "18998", 900, 901, [buy]),
            packet("20260605103051"), Data("{}".utf8)
        ] {
            var feed = try start()
            try feed.authorize(at: now)
            try feed.refresh(accepted, now: now)
            let before = feed.current
            XCTAssertThrowsError(try feed.refresh(bad, now: now))
            XCTAssertEqual(feed.current, before)
            XCTAssertFalse(feed.authorized)
        }
    }

    func testInitialWindowExpiryAndTradingDayBoundary() throws {
        var feed = try start()
        let midnight = try XCTUnwrap(QuoteClock.compact("20260606000000", market: .a))
        let late = packet("20260605235950")
        var overnight = try BrokerFeed(preview: .init(late, broker: .eastmoney, now: midnight))
        XCTAssertThrowsError(try overnight.authorize(at: midnight))
        try overnight.authorize(at: midnight.addingTimeInterval(-1))
        XCTAssertThrowsError(try overnight.refresh(late, now: midnight))
        XCTAssertFalse(overnight.authorized)
        XCTAssertThrowsError(try feed.authorize(at: now.addingTimeInterval(71)))
        try feed.authorize(at: now)
        XCTAssertThrowsError(try feed.refresh(packet(), now: now.addingTimeInterval(71)))
        XCTAssertFalse(feed.authorized)
        try feed.authorize(at: now)
        XCTAssertThrowsError(try feed.refresh(packet("20260608103000"), now: now.addingTimeInterval(3 * 86400)))
        XCTAssertFalse(feed.authorized)
        XCTAssertThrowsError(try BrokerFeed.Snapshot(packet(), broker: .cms, now: now))
        XCTAssertThrowsError(try BrokerFeed.Snapshot(packet("20260605103000", "20000", 800, 500, [buy]),
                                                      broker: .eastmoney, now: now))
    }

    func testTerminalToReconciliationToSimulatedSaleSmoke() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/broker_scenarios.json")
        let examples = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (name, broker) in [("emt", BrokerSimulation.Broker.eastmoney), ("xt", .cms)] {
            let opening = try JSONSerialization.data(withJSONObject: XCTUnwrap(examples[name + "-0"]))
            let updated = try JSONSerialization.data(withJSONObject: XCTUnwrap(examples[name + "-1"]))
            var feed = try BrokerFeed(preview: .init(opening, broker: broker, now: now))
            try feed.authorize(at: now)
            try feed.refresh(updated, now: now)
            let diff = try XCTUnwrap(feed.result)
            XCTAssertTrue(diff.differences.isEmpty)
            XCTAssertEqual(diff.added, 1)
            XCTAssertEqual(diff.matches, name == "xt")
            XCTAssertEqual(diff.residual, name == "xt" ? 0 : -2)
            var desk = TradingDesk(book: feed.current.simulation)
            feed.revoke()
            let order = try desk.book.preview(.sell, code: "600000", quantity: "300", limit: "11")
            let market = TradingMarket(snapshot: .empty, now: now, clock: MarketClock(), online: false)
            try desk.preview(order, market: market)
            try desk.confirm(XCTUnwrap(desk.draft), market: market)
            try desk.fill(order, shares: 100, market: market)
            try desk.cancel(desk.book.orders[0], at: now)
            XCTAssertEqual(desk.book.cash, 20098)
            XCTAssertEqual(desk.book.positions["600000"], .init(total: 800, sellable: 400))
            XCTAssertEqual(feed.current.cash, 18998)
            XCTAssertEqual(feed.current.positions["600000"]?.total, 900)
        }
    }
}
