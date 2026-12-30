import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class MainlandPositionsTests: XCTestCase {
    private func read(_ text: String) throws -> MainlandPositions {
        try MainlandPositions(Data(text.utf8))
    }

    func testBrokerTableAndTabSeparatedColumnsKeepLeadingZeros() throws {
        let table = try read("\u{feff}" + MainlandPositions.example)
        XCTAssertEqual(table.rows.map { $0.symbol.code }, ["600000", "000001"])
        XCTAssertEqual(table.rows.first?.shares, 800)
        XCTAssertEqual(table.rows.first?.sellable, 500)
        XCTAssertEqual(table.rows.first?.cost, 9.856)
        let tab = try read("成本价（元）\t股票代码\t持仓数量\t股票名称\t参考市值\r\n10.002100\t300750\t1,234\t宁德时代\t99")
        XCTAssertEqual(tab.rows.first?.shares, 1234)
        XCTAssertEqual(tab.rows.first?.cost, 10.0021)
        XCTAssertNil(tab.rows.first?.sellable)
        XCTAssertEqual(try read("名称,代码,成本价,证券余额\n样本,688001,1.123456,\"2,000\"").rows.first?.shares, 2000)
    }

    func testRejectsSensitiveColumnsAmbiguityAndInvalidNumbers() throws {
        let header = "证券代码,证券名称,股票余额,可用数量,成本价"
        let good = "600000,示例,800,500,8.25"
        for extra in ["资金账号", "股东代码", "密码", "股票代码", "可卖数量", "证券数量", "成本价格"] {
            XCTAssertThrowsError(try read(header + "," + extra + "\n" + good + ",1"))
        }
        for bad in ["1,示例,100,0,1", "000000,示例,100,0,1", "510050,基金,100,0,1",
                    "600000,示例,10.5,2,1", "600000,示例,100,101,1", "000001,示例,800,200,-1",
                    "600000,示例,100,0,1e5", "600000,示例,100,0,0", "600000,=test,100,0,1",
                    "600000,示例,100,0,1.1234567", "600000,示例,100,0,1元", good + "\n" + good] {
            XCTAssertThrowsError(try read(header + "\n" + bad), bad)
        }
        XCTAssertThrowsError(try read("证券代码,证券名称,可用数量,成本价\n600000,示例,20,1"))
        XCTAssertThrowsError(try MainlandPositions(Data(repeating: 0, count: CashImport.limit + 1)))
    }

    func testReviewIsScopedAndNeverInfersASale() throws {
        let account = Portfolio(name: "A", baseCurrency: .cny)
        let input = try read(MainlandPositions.example)
        let local = Holding(portfolioID: account.id, symbol: input.rows[0].symbol, name: "自定义", quantity: 800, costPrice: 9.856)
        let other = Holding(symbol: input.rows[1].symbol, name: "其他账户", quantity: 400, costPrice: 3)
        let absent = Holding(portfolioID: account.id, symbol: SymbolID(code: "603300", market: .a),
                             name: "保留", quantity: 600, costPrice: 1)
        let plan = try MainlandPositions.Review(input, account: account, holdings: [local, absent, other])
        XCTAssertEqual(plan.changeCount, 1)
        XCTAssertEqual(plan.changes[0].before?.id, local.id)
        XCTAssertNil(plan.changes[1].before)
        XCTAssertEqual(plan.omitted, [absent])
        XCTAssertThrowsError(try MainlandPositions.Review(input, account: account, holdings: [local, local]))
        var fund = local
        fund.assetClass = .fund
        XCTAssertThrowsError(try MainlandPositions.Review(input, account: account, holdings: [fund]))
        XCTAssertThrowsError(try MainlandPositions.Review(input, account: Portfolio(name: "B", baseCurrency: .usd), holdings: []))
    }
}
