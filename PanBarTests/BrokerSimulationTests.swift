import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class BrokerSimulationTests: XCTestCase {
    typealias Book = BrokerSimulation
    private let now = QuoteClock.compact("20260605113000", market: .a)!
    private func read(_ lines: String, _ broker: Book.Broker = .eastmoney) throws -> Book {
        try Book(csv: Data((Book.header + "\n" + lines).utf8), broker: broker, now: now)
    }

    func testBothTemplatesPreserveLeadingZerosAndNeverSumCash() throws {
        for broker in Book.Broker.allCases {
            let book = try Book(csv: Data(Book.example(broker).utf8), broker: broker, now: now)
            XCTAssertEqual(book.cash, 20000)
            XCTAssertEqual(book.positions, Book.sample(broker).positions)
            XCTAssertEqual(book.positions["000001"]?.sellable, 200)
            XCTAssertEqual(book.capturedAt, "20260605103000")
            XCTAssertTrue(book.orders.isEmpty)
        }
    }

    func testBridgeAndEmptyAccount() throws {
        let emt = try read("eastmoney,emt,20260605102500,123.45,600000,300,0")
        XCTAssertEqual(emt.positions["600000"]?.sellable, 0)
        XCTAssertThrowsError(try emt.preview(.sell, code: "600000", quantity: "100", limit: "10.00"))
        let empty = try read("cms,xtquant,20260605102500,321.99,,,", .cms)
        XCTAssertTrue(empty.positions.isEmpty)
        let order = try empty.preview(.buy, code: "000001", quantity: "100", limit: "0.01")
        XCTAssertEqual(order.amount, 1)
    }

    func testRejectsAmbiguousBrokerDatesCashAndPositions() {
        let first = "eastmoney,emt,20260605102500,1000,600000,800,200"
        for line in [
            first + "\n" + first, first + "\neastmoney,emt,20260605102500,1001,000001,200,100",
            first + "\neastmoney,emt,20260605102600,1000,000001,200,100",
            first + "\ncms,manual,20260605102500,1000,000001,200,100",
            "eastmoney,emt,20260605102500,1000,600000,100,101",
            "eastmoney,emt,20260605102500,1000,600000,100,",
            "eastmoney,emt,20260605102500,1000,1,100,10",
            "eastmoney,emt,20260605102500,1000,600000,100,-1",
            "eastmoney,emt,20260605102500,1e3,600000,100,20",
            "eastmoney,emt,20260605113001,1,600000,1,1",
            "eastmoney,emt,20260230102500,1000,,,",
            "eastmoney,emt,20260605102500,NaN,,,",
            "eastmoney,unknown,20260605102500,1000,,,",
            "eastmoney,manual,20260605102500,1000,,,private"
        ] { XCTAssertThrowsError(try read(line), line) }
        XCTAssertThrowsError(try read(first, .cms))
        XCTAssertThrowsError(try read("cms,emt,20260605102500,1000,,,", .cms))
        XCTAssertThrowsError(try Book(csv: Data(repeating: 0, count: CashImport.limit + 1), broker: .cms))
    }

    func testPaperBuyReservesCashAndCancelsOnlyUnfilledShares() throws {
        var book = Book.sample(.eastmoney)
        let order = try book.preview(.buy, code: "601000", quantity: "300", limit: "10.12")
        XCTAssertNil(book.positions["601000"])
        XCTAssertEqual(book.cash, 20000)
        try book.confirm(order)
        XCTAssertEqual(book.cash, 16964)
        XCTAssertThrowsError(try book.preview(.buy, code: "000001", quantity: "200", limit: "90"))
        try book.fill(order, shares: 100)
        XCTAssertEqual(book.positions["601000"], Book.Position(total: 100, sellable: 0))
        XCTAssertThrowsError(try book.preview(.sell, code: "601000", quantity: "100", limit: "10"))
        try book.cancel(book.orders[0])
        XCTAssertEqual(book.cash, 18988)
        XCTAssertEqual(book.orders[0].filled, 100)
        XCTAssertTrue(book.orders[0].cancelled)
        XCTAssertThrowsError(try book.fill(book.orders[0], shares: 100))
    }

    func testPaperSellFreezesSharesAndCreditsOnlyFills() throws {
        var book = Book.sample(.cms)
        let order = try book.preview(.sell, code: "600000", quantity: "400", limit: "10.01")
        try book.confirm(order)
        XCTAssertEqual(book.positions["600000"], Book.Position(total: 800, sellable: 100))
        XCTAssertEqual(book.cash, 20000)
        XCTAssertThrowsError(try book.preview(.sell, code: "600000", quantity: "200", limit: "10"))
        try book.fill(order, shares: 100)
        XCTAssertEqual(book.cash, 21001)
        try book.cancel(book.orders[0])
        XCTAssertEqual(book.positions["600000"], Book.Position(total: 700, sellable: 400))
        XCTAssertThrowsError(try book.cancel(book.orders[0]))
        XCTAssertEqual(book.positions["600000"]?.sellable, 400)
    }

    func testPreviewAndFillCannotBeReplayedOrTransferred() throws {
        var a = Book.sample(.eastmoney), b = Book.sample(.cms)
        let buy = try a.preview(.buy, code: "600000", quantity: "200", limit: "10")
        XCTAssertThrowsError(try b.confirm(buy))
        try a.confirm(buy)
        XCTAssertThrowsError(try a.confirm(buy))
        let stale = try a.preview(.sell, code: "600000", quantity: "100", limit: "11")
        XCTAssertThrowsError(try a.fill(buy, shares: 201))
        try a.fill(buy, shares: 100)
        XCTAssertThrowsError(try a.confirm(stale))
        XCTAssertThrowsError(try a.fill(buy, shares: 100))
        XCTAssertThrowsError(try a.cancel(buy))
        try a.fill(a.orders[0], shares: 100)
        XCTAssertFalse(a.orders[0].active)
        XCTAssertThrowsError(try a.cancel(a.orders[0]))
        XCTAssertEqual(a.positions["600000"], Book.Position(total: 1000, sellable: 500))
        XCTAssertEqual(a.cash, 18000)
        XCTAssertEqual(b.cash, 20000)
        XCTAssertTrue(b.orders.isEmpty)
    }

    func testMainBoardLimitsAndOddLotExit() throws {
        var book = try read("cms,manual,20260605102500,20000,000001,250,250", .cms)
        for code in ["1", "000000", "600000.SH", "688001", "300750", "510300", "830001", "00001A"] {
            XCTAssertThrowsError(try book.preview(.buy, code: code, quantity: "100", limit: "10"))
        }
        for qty in ["0", "-100", "1e2", "200.0", "50", "1000100"] {
            XCTAssertThrowsError(try book.preview(.buy, code: "000001", quantity: qty, limit: "0.01"))
        }
        for price in ["", "0", "1.001", "1e1", "-10", "10元", " 10"] {
            XCTAssertThrowsError(try book.preview(.buy, code: "000001", quantity: "100", limit: price))
        }
        XCTAssertThrowsError(try book.preview(.sell, code: "000001", quantity: "50", limit: "1"))
        let exit = try book.preview(.sell, code: "000001", quantity: "250", limit: "1")
        try book.confirm(exit)
        try book.fill(exit, shares: 250)
        XCTAssertEqual(book.positions["000001"], Book.Position())
        XCTAssertEqual(book.cash, 20250)
    }
}
