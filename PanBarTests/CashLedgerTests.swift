import XCTest
#if canImport(GRDB)
import GRDB
#endif
#if SWIFT_PACKAGE
@testable import PanBarCore
#else
@testable import PanBar
#endif

final class CashLedgerTests: XCTestCase {
    private var empty: CashLedger { CashLedger(account: Portfolio.defaultID, currency: .usd) }

    private let body = """
    opening,2026-03-01,USD,balance,500,10000
    private-reference,2026-03-06,USD,deposit,1000,
    middle,2026-03-06,USD,balance,1500,12000
    b,2026-03-07,USD,buy,100,
    sale,2026-03-07,USD,sell,40,
    costs,2026-03-09,USD,fee,2,
    tax,2026-03-10,USD,tax,1,
    interest,2026-03-11,USD,interest,5,
    dividend,2026-03-11,USD,dividend,5,
    end,2026-03-11,USD,balance,1447,13200
    """

    private func parse(_ entries: String, into ledger: CashLedger? = nil) throws -> CashImport {
        let csv = "\u{feff}" + CashImport.header + "\r\n" + entries + "\r\n"
        return try CashImport.parse(Data(csv.utf8), ledger: ledger ?? empty)
    }

    func testDownloadedTemplateForEveryCurrency() throws {
        for unit in Currency.allCases {
            let ledger = CashLedger(account: UUID(), currency: unit)
            let sample = Data(CashImport.example(unit).utf8)
            let batch = try CashImport.parse(sample, ledger: ledger)
            let r = CashReport(batch.result)
            XCTAssertEqual(batch.additions.count, 6)
            XCTAssertEqual(r.latestCash, 1398)
            XCTAssertEqual(try XCTUnwrap(r.moneyWeighted), 0.21, accuracy: 1e-10)
            XCTAssertEqual(try XCTUnwrap(r.timeWeighted), 0.21, accuracy: 1e-10)
        }
    }

    func testReconciliationUsesClosingBalancesAndActualDaysAcrossDST() throws {
        let ledger = try parse(body).result
        let r = CashReport(ledger)
        XCTAssertTrue(ledger.valid)
        XCTAssertNil(r.gap)
        XCTAssertEqual(r.checks, 2)
        XCTAssertEqual(r.latestCash, 1447)
        XCTAssertEqual(r.netExternal, 1000)
        XCTAssertEqual(r.feesAndTaxes, 3)
        XCTAssertEqual(r.gain, 2200)
        XCTAssertEqual(try XCTUnwrap(r.moneyWeighted), 0.21, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(r.timeWeighted), 0.21, accuracy: 1e-10)
        let unobserved = ledger.removing(try XCTUnwrap(ledger.lines.first { $0.id == "middle" }))
        let sparse = CashReport(unobserved)
        XCTAssertNil(sparse.timeWeighted)
        XCTAssertEqual(try XCTUnwrap(sparse.moneyWeighted), 0.21, accuracy: 1e-10)
    }

    func testTimingOfLargeDepositChangesMoneyReturn() throws {
        let r = CashReport(try parse("""
            open,2026-03-01,USD,balance,0,100
            paid,2026-03-06,USD,deposit,100,
            mid,2026-03-06,USD,balance,100,225
            end,2026-03-11,USD,balance,100,180
            """).result)
        XCTAssertEqual(r.gain, -20)
        // 100 grows by 25%, 100 is added, then the entire portfolio loses 20%.
        XCTAssertEqual(try XCTUnwrap(r.timeWeighted), 0, accuracy: 1e-10)
        let gross = 1 + (try XCTUnwrap(r.moneyWeighted))
        XCTAssertLessThan(gross, 1)
        XCTAssertEqual(100 * gross + 100 * sqrt(gross), 180, accuracy: 1e-9)
    }

    func testImportReportsRowAndGapBeforeCommit() throws {
        let bad = body.replacingOccurrences(of: "1500,", with: "1499.99,")
        let preview = try parse(bad)
        XCTAssertEqual(preview.gap?.day, "2026-03-06")
        XCTAssertTrue(preview.original.lines.isEmpty)
        XCTAssertThrowsError(try parse(body + "\nwrong,2026-03-12,CNY,fee,1,")) { error in
            guard case CashFailure.row(12) = error else { return XCTFail("Missing row diagnostic") }
        }
        let many = String(repeating: "example,2026-03-01,USD,fee,1,\n", count: CashLedger.maxLines + 1)
        XCTAssertThrowsError(try parse(many)) { error in
            guard case CashFailure.tooLarge = error else { return XCTFail("Missing size diagnostic") }
        }
    }

    func testMismatchAtIntermediateCloseHidesGainsEvenIfFinalCashMatches() throws {
        let r = CashReport(try parse(body.replacingOccurrences(of: "1500,", with: "1499.99,")).result)
        XCTAssertEqual(r.gap?.day, "2026-03-06")
        XCTAssertEqual(r.gap?.difference, Decimal(string: "-0.01"))
        XCTAssertNil(r.gain)
        XCTAssertNil(r.moneyWeighted)
        XCTAssertNil(r.timeWeighted)
    }

    func testStatementBoundariesAndProjectedCashDoNotChangeMeasuredGain() throws {
        let a = try parse(body).result
        let added = try parse("""
            outside,2026-03-01,USD,deposit,50,
            future,2026-03-12,USD,withdrawal,300,
            """, into: a).result
        let r = CashReport(added)
        XCTAssertEqual(r.latestCash, 1147)
        XCTAssertEqual(r.outside, 2)
        XCTAssertEqual(r.gain, 2200)
        XCTAssertEqual(r.netExternal, 1000)
        let one = CashReport(try parse("a,2026-03-01,USD,balance,5,30").result)
        XCTAssertNil(one.gain)
        XCTAssertEqual(one.latestCash, 5)
        let none = CashReport(try parse("a,2026-03-01,USD,deposit,5,").result)
        XCTAssertNil(none.latestCash)
        XCTAssertEqual(none.outside, 1)
    }

    func testFullWithdrawalAndMultipleSignChanges() throws {
        let exit = CashReport(try parse("""
            a,2026-03-01,USD,balance,0,100
            b,2026-03-02,USD,sell,110,
            c,2026-03-02,USD,withdrawal,110,
            d,2026-03-02,USD,balance,0,0
            """).result)
        XCTAssertEqual(try XCTUnwrap(exit.moneyWeighted), 0.1, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(exit.timeWeighted), 0.1, accuracy: 1e-10)
        let mixed = CashReport(try parse("""
            a,2026-03-01,USD,balance,100,100
            b,2026-03-02,USD,withdrawal,50,
            c,2026-03-03,USD,deposit,200,
            d,2026-03-04,USD,balance,250,250
            """).result)
        XCTAssertEqual(mixed.gain, 0)
        XCTAssertNil(mixed.moneyWeighted)
        XCTAssertNil(mixed.timeWeighted)
    }

    func testImportConflictValidationAndDuplicateProtection() throws {
        let a = try parse(body).result
        let copy = try parse(body, into: a)
        XCTAssertEqual(copy.result, a)
        XCTAssertTrue(copy.additions.isEmpty)
        XCTAssertEqual(copy.skipped, 10)
        let repeated = try parse("a,2026-03-01,USD,fee,0.01,\na,2026-03-01,USD,fee,0.01,")
        XCTAssertEqual(repeated.skipped, 1)
        for row in ["b,2026-03-07,USD,buy,123,", "another,2026-03-01,USD,balance,500,10000",
                    "x,2026-03-01,GBP,fee,1,", "x,2026-02-29,USD,fee,1,",
                    "x,2026-02-15,USD,deposit,-1,", "x,2026-02-15,USD,fee,1,10",
                    "x,2026-02-15,USD,fee,1e2,", "x,2026-02-15,USD,fee,0.0000001,",
                    "x,2026-02-15,USD,balance,10,9", "x,2026-02-15,USD,balance,10,",
                    "x,2026-02-15,USD,other,1,", "x,2026-02-15,USD,fee,1",
                    "=SUM,2026-02-15,USD,fee,2,"] {
            XCTAssertThrowsError(try parse(row, into: a), row)
        }
        XCTAssertThrowsError(try CashImport.parse(Data(repeating: 65, count: CashImport.limit + 1), ledger: a))
    }

    func testCashInsightsExcludeAmountsDatesAccountAndIdentifiers() throws {
        let ledger = try parse(body).result
        var snap = PortfolioSnapshot.empty
        let r = CashReport(ledger)
        func request(_ report: CashReport) -> InsightRequest {
            InsightRequest(snapshot: snap, topic: .cash, chinese: false, cash: report)
        }
        XCTAssertTrue(request(r).facts.isEmpty)
        snap.portfolioID = ledger.account
        XCTAssertEqual(request(r).facts.count, 3)
        XCTAssertTrue(request(r).prompt.contains("21.00%"))
        for item in ["private-reference", "1447", "13200", "2026-03", ledger.account.uuidString] {
            XCTAssertFalse(request(r).prompt.contains(item))
        }
        XCTAssertTrue(request(CashReport(ledger.removing(ledger.lines[1]))).facts.isEmpty)
    }

    #if canImport(GRDB)
    func testAtomicWriteRestoreMergeConflictAndNoHoldingsReplay() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabasePool(path: dir.appendingPathComponent("test.sqlite").path)
        try Migrations.register(db)
        let repo = PortfolioRepository(dbPool: db)
        let store = BackupStore(dbPool: db)
        let ledger = try parse(body).result
        try await repo.saveLedger(ledger, replacing: empty)
        do {
            try await repo.saveLedger(empty, replacing: empty)
            XCTFail("A stale preview must not erase newer entries")
        } catch StoreError.changed {}
        let bundle = try store.export(version: "1.5.0")
        XCTAssertEqual(bundle.cashCount, 10)
        XCTAssertEqual(bundle.holdings.count, 0)
        XCTAssertEqual(bundle.trades?.count, 0)
        XCTAssertEqual(bundle.schemaVersion, 3)
        var broken = bundle
        broken.cashLedgers = nil
        XCTAssertThrowsError(try store.restore(broken, merge: false))
        broken.cashLedgers = [ledger, ledger]
        XCTAssertThrowsError(try store.restore(broken, merge: false))
        broken.cashLedgers = [CashLedger(account: UUID(), currency: .usd)]
        XCTAssertThrowsError(try store.restore(broken, merge: false))
        let backup = try BackupCodec.decode(BackupCodec.encode(bundle))
        try store.restore(backup, merge: false)
        try store.restore(backup, merge: true)
        let peer = try DeviceSnapshot.decode(DeviceSnapshot(deviceID: UUID(), bundle: bundle).encoded())
        XCTAssertEqual(peer.payload.cashLedgers, [ledger])
        var conflict = backup
        conflict.cashLedgers = [try parse("new,2026-03-05,USD,fee,5,\nb,2026-03-07,USD,buy,5,").result]
        XCTAssertThrowsError(try store.restore(conflict, merge: true))
        let current = try await repo.cashLedger(account: ledger.account, currency: ledger.currency)
        XCTAssertEqual(current, ledger)
        let hk = try await repo.cashLedger(account: ledger.account, currency: .hkd)
        XCTAssertTrue(hk.lines.isEmpty)
        try await repo.saveLedger(empty, replacing: current)
        XCTAssertEqual(try store.export(version: "1.5.0").cashCount, 0)
    }
    #endif
}
