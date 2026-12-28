import XCTest
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class WidgetTests: XCTestCase {
    func testNormalizeAndAppendNewWidgets() {
        let values = MenuWidget.normalized([.unrealized, .value, .unrealized])
        XCTAssertEqual(values, [.unrealized, .value, .session, .sinceClose])
    }
    func testMissingDailyImpactIsNotZero() {
        XCTAssertNil(MenuWidget.session.read(.empty).amount)
        var snap = PortfolioSnapshot.empty
        snap.missingCurrencies = [.usd]
        XCTAssertNil(MenuWidget.value.read(snap).amount)
    }
}

#if canImport(GRDB)
import GRDB

final class WorkspaceTests: XCTestCase {
    private func bundle() -> BackupBundle {
        BackupBundle(schemaVersion: 2, exportedAt: Date(), appVersion: "1.0.0",
                     holdings: [Holding(symbol: apple, name: "Apple", quantity: 2, costPrice: 100)],
                     watchlist: [], alerts: [], settings: ["privateKey": "fake-secret", "proxy": "private"],
                     portfolios: [], trades: [], daily: [], events: [])
    }

    func testPeerPreviewRejectsRevisedFilesAndDropsSettings() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = SyncFolder(directory: dir.appendingPathComponent("mac-one"), deviceID: UUID())
        let b = SyncFolder(directory: dir.appendingPathComponent("mac-two"), deviceID: UUID())
        let data = bundle()
        try await a.publish(data)
        let own = try await a.peers()
        XCTAssertTrue(own.isEmpty)
        try await b.publish(data)
        let filename = await a.deviceID.uuidString + ".panbar"
        let sender = await a.folder
        let recipient = await b.folder
        func transfer() throws {
            let bytes = try Data(contentsOf: sender.appendingPathComponent(filename))
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("fake-secret"))
            try bytes.write(to: recipient.appendingPathComponent(filename), options: .atomic)
        }
        try transfer()
        let devices = try await b.peers()
        let peer = try XCTUnwrap(devices.first)
        XCTAssertEqual(peer.payload.holdings, data.holdings)
        XCTAssertEqual(peer.localizing(to: ["device":"here"]).settings, ["device":"here"])
        var changed = data
        changed.holdings[0].quantity = 3
        XCTAssertEqual(peer.changes(from: changed).changed, 1)
        try await a.publish(changed)
        try transfer()
        do {
            _ = try await b.read(peer.deviceID, expecting: peer.revision)
            XCTFail("A revised snapshot must be reviewed again")
        } catch StoreError.changed {}
    }

    func testSessionsAndIndustryRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pool = try DatabasePool(path: dir.appendingPathComponent("test.sqlite").path)
        defer { try? pool.close() }
        try Migrations.register(pool)
        let portfolio = PortfolioRepository(dbPool: pool)
        let store = BackupStore(dbPool: pool)
        var record = SessionReturn(portfolioID: nil, market: .us, day: "2026-06-01", profit: 1,
                                   capital: 100, benchmarks: ["SPX":0.03])
        try await portfolio.recordSessions([record])
        record.benchmarks = [:]
        try await portfolio.recordSessions([record])
        var lot = bundle().holdings[0]
        lot.industry = "Software"
        try portfolio.append(holdings: [lot])
        let bytes = try BackupCodec.encode(store.export(version: "test"))
        try store.restore(BackupCodec.decode(bytes), merge: false)
        let sessions = try portfolio.list(SessionReturn.self)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.benchmarks["SPX"], 0.03)
        XCTAssertEqual(try portfolio.loadPortfolio().holdings.first?.industry, "Software")
    }
}
#endif
