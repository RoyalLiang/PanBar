#if canImport(WebKit) && !SWIFT_PACKAGE
import XCTest
import WebKit
@testable import PanBar

/// Exercise the real WebKit script in an isolated world on local synthetic
/// HTML only. Inject location as a function argument, never navigate to a site.
final class WebPositionReaderTests: XCTestCase {
    @MainActor func testIsolatedReaderAndLoginGuard() async throws {
        let session = EastMoneyWebSession()
        let web = session.browser
        defer { session.close() }
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(session.opened)
        XCTAssertNil(web.url)
        web.navigationDelegate = nil
        web.loadHTMLString("""
            <!DOCTYPE html><meta charset="utf-8">
            <span>资金账号：12****5678</span>
            <table><tr><th>证券代码</th><th>股东代码</th><th>证券名称</th><th>股票余额</th><th>可用数量</th><th>成本价</th></tr>
            <tr><td>600000</td><td>do-not-export</td><td>示例</td><td>800</td><td>500</td><td>9.856</td></tr></table>
            """, baseURL: nil)
        for _ in 0..<120 {
            try await Task.sleep(nanoseconds: 50_000_000)
            if !web.isLoading { break }
        }
        XCTAssertFalse(web.isLoading)
        let script = """
            ((location) => \(EastMoneyWeb.readPositions))({
                origin:"https://jywg.18.cn", pathname:"/Search/Position", search:"", hash:""
            })
            """
        let first = try await web.evaluateJavaScript(script, in: nil, in: .defaultClient)
        let json = try XCTUnwrap(first as? String)
        XCTAssertFalse(json.contains("do-not-export"))
        let result = try EastMoneyWeb.Snapshot(json: json)
        XCTAssertEqual(result.mask, "12****5678")
        XCTAssertEqual(result.positions.rows.first?.shares, 800)
        XCTAssertEqual(result.positions.rows.first?.sellable, 500)
        let actual = try await web.evaluateJavaScript(EastMoneyWeb.readPositions, in: nil, in: .defaultClient)
        XCTAssertEqual(actual as? String, "")
        _ = try await web.evaluateJavaScript("document.body.appendChild(document.createElement('input')).type='password'")
        let hidden = try await web.evaluateJavaScript(script, in: nil, in: .defaultClient)
        XCTAssertEqual(hidden as? String, "")
    }
}
#endif
