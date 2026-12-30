"""Offline contract tests. Clients expose read methods only."""
import csv
import io
import json
from datetime import datetime
from tempfile import TemporaryDirectory
from pathlib import Path
import unittest
from types import SimpleNamespace as Row
from unittest.mock import patch

from broker_snapshot import EmtSnapshot, EmtFeedCycle, ReadOnlyLink, publish, xtquant_snapshot


class EmtClient:
    def __init__(self):
        self.calls = []

    def queryAsset(self, session, request):
        self.calls.append((session, request))
        return 0

    def queryPositionByPage(self, params, session, request):
        self.calls.append((session, request, params))
        return 0


class XtClient:
    def __init__(self):
        fields = dict(account_id="redacted", account_type=2)
        self.asset = Row(cash=12500.08, frozen_cash=1000, **fields)
        self.positions = [Row(stock_code="000001.SZ", volume=250, can_use_volume=50, **fields)]
        self.account = Row(**fields)

    def query_stock_asset(self, account):
        return self.asset

    def query_stock_positions(self, account):
        return self.positions


class ContractTests(unittest.TestCase):
    def test_swift_inputs_match_read_only_adapters(self):
        from broker_scenarios import FIXTURE, examples
        self.assertEqual(json.loads(FIXTURE.read_text(encoding="utf8")), examples())


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.client = EmtClient()
        self.emt = EmtSnapshot(81, 11, 12)
        self.emt.query(self.client)
        self.asset = dict(buying_power=1000.05, account_type=0, total_asset=92000, private_data="secret")
        self.row = dict(market=2, ticker="600000", total_qty=1000, sellable_qty=500, account="secret")

    def test_emt_requires_both_responses_and_redacts_identifiers(self):
        self.assertEqual(self.client.calls, [(81, 11), (81, 12, dict(reference=0, req_count=200, reserved=0))])
        self.emt.onQueryPositionByPage(self.row, 200, 1, 900, 12, True, 81)
        with self.assertRaises(ValueError):
            self.emt.snapshot()
        self.emt.onQueryAsset(self.asset, {}, 11, True, 81)
        result = self.emt.snapshot()
        self.assertNotIn("secret", result)
        rows = list(csv.reader(io.StringIO(result)))
        self.assertEqual(rows[0], "broker,source,captured_at,cash,code,total,sellable".split(","))
        self.assertEqual(rows[1][:2], ["eastmoney", "emt"])
        self.assertEqual(rows[1][3:], ["1000.05", "600000", "1000", "500"])

    def test_emt_complete_page_needs_another_request(self):
        self.emt.onQueryAsset(self.asset, {"error_id": 0}, 11, True, 81)
        for i in range(1, 201):
            row = dict(self.row, ticker=str(600000 + i))
            self.emt.onQueryPositionByPage(row, 200, i, 1000 + i, 12, i == 200, 81)
        self.assertTrue(self.emt.needs_page)
        with self.assertRaises(ValueError):
            self.emt.snapshot()
        with self.assertRaises(ValueError):
            self.emt.next_page(self.client, 12)
        self.emt.next_page(self.client, 13)
        self.assertEqual(self.client.calls[-1], (81, 13, dict(reference=1200, reserved=0, req_count=200)))
        self.emt.onQueryPositionByPage({}, 200, 0, 0, 13, True, 81)
        self.assertEqual(len(self.emt.snapshot().splitlines()), 201)

    def test_emt_invalid_asset_or_wrong_session_cannot_recover_with_another_callback(self):
        for asset, error, request, session in [
            (dict(self.asset, account_type=1), {}, 11, 81),
            (self.asset, {"error_id": 5}, 11, 81), (self.asset, {}, 10, 81),
            (self.asset, {}, 11, 999), (dict(self.asset, buying_power=float("nan")), {}, 11, 81),
        ]:
            snap = EmtSnapshot(81, 11, 12)
            snap.query(self.client)
            snap.onQueryAsset(asset, error, request, True, session)
            snap.onQueryAsset(self.asset, {}, 11, True, 81)
            snap.onQueryPositionByPage({}, 200, 0, 0, 12, True, 81)
            with self.assertRaises(ValueError):
                snap.snapshot()

    def test_emt_rejects_gaps_repeats_and_exchange_mismatch(self):
        for row, sequence in [(self.row, 1), (self.row, 2), (self.row, 3), (dict(self.row, market=1), 2)]:
            snap = EmtSnapshot(81, 11, 12)
            snap.query(self.client)
            snap.onQueryAsset(self.asset, {}, 11, True, 81)
            snap.onQueryPositionByPage(self.row, 200, 1, 1001, 12, False, 81)
            snap.onQueryPositionByPage(row, 200, sequence, 1002, 12, True, 81)
            with self.assertRaises(ValueError):
                snap.snapshot()

    def test_emt_query_error_blocks_output(self):
        snap = EmtSnapshot(81, 11, 12)
        with patch.object(self.client, "queryPositionByPage", return_value=-1):
            with self.assertRaises(ValueError):
                snap.query(self.client)
        with self.assertRaises(ValueError):
            snap.snapshot()

    @patch("broker_snapshot._stamp", return_value="20260605102500")
    def test_xtquant_uses_available_not_frozen_funds(self, _):
        xt = XtClient()
        rows = xtquant_snapshot(xt, xt.account, broker="cms").splitlines()
        self.assertEqual(rows[1], "cms,xtquant,20260605102500,12500.08,000001,250,50")
        xt.positions = []
        self.assertTrue(xtquant_snapshot(xt, xt.account, broker="cms").endswith("12500.08,,,\r\n"))

    def test_xtquant_rejects_cross_account_or_invalid_rows(self):
        for key, value in [("account_id", "another"), ("account_type", 3), ("can_use_volume", 251),
                           ("stock_code", "000001.SH"), ("volume", True), ("stock_code", "300750.SZ")]:
            xt = XtClient()
            setattr(xt.positions[0], key, value)
            with self.assertRaises(ValueError):
                xtquant_snapshot(xt, xt.account, broker="cms")
        xt = XtClient()
        xt.asset.account_id = "another"
        with self.assertRaises(ValueError):
            xtquant_snapshot(xt, xt.account, broker="cms")



@patch("broker_snapshot._stamp", return_value="20260605103030")
class LinkTests(unittest.TestCase):
    def test_xtquant_account_binding_roundtrip_and_repeated_fills(self, _):
        xt = XtClient()
        trade = Row(account_id="redacted", account_type=2, traded_id="private-01", order_id=87654321,
                    stock_code="000001.SZ", order_type=23, traded_volume=100, traded_price=12.34,
                    traded_amount=1234, traded_time=int(datetime.fromisoformat("2026-06-05T10:30:05+08:00").timestamp()),
                    commission=5.10)
        xt.query_stock_trades = lambda account: [trade, trade]
        channel = ReadOnlyLink("cms")
        first = channel.xtquant(xt, xt.account)
        self.assertNotIn(b"redacted", first)
        self.assertNotIn(b"private-01", first)
        self.assertNotIn(b"87654321", first)
        parsed = json.loads(first)
        self.assertEqual(len(parsed["fills"]), 1)
        self.assertEqual(parsed["fills"][0]["fee"], "5.10")
        self.assertEqual(parsed["fills"][0]["time"], "20260605103005")
        self.assertEqual(first, channel.xtquant(xt, xt.account))
        with TemporaryDirectory() as folder:
            path = Path(folder) / "account.panbar.json"
            publish(path, first)
            self.assertEqual(path.read_bytes(), first)
            with self.assertRaises(ValueError):
                publish(path.with_name("another.json"), first)
        xt.account.account_id = "other"
        with self.assertRaises(ValueError):
            channel.xtquant(xt, xt.account)

    def test_slow_query_cannot_relabel_old_balances_as_fresh(self, stamp):
        xt = XtClient()
        xt.query_stock_trades = lambda account: []
        stamp.side_effect = ["20260605103000", "20260605103201"]
        with self.assertRaises(ValueError):
            ReadOnlyLink("cms").xtquant(xt, xt.account)

    def test_xtquant_rejects_mismatched_execution_and_bad_amount(self, _):
        xt = XtClient()
        trade = Row(account_id="other", account_type=2)
        xt.query_stock_trades = lambda account: [trade]
        link = ReadOnlyLink("cms")
        with self.assertRaises(ValueError):
            link.xtquant(xt, xt.account)
        trade = Row(account_id="redacted", account_type=2, traded_id="X", order_id=10,
                    stock_code="000001.SZ", order_type=24, traded_volume=100, traded_price=12.34,
                    traded_amount=1235, traded_time=1780626600)
        with self.assertRaises(ValueError):
            link.xtquant(xt, xt.account)

    def cycle(self):
        client = EmtClient()
        client.queryTradesByPage = lambda params, session, request: 0
        cycle = EmtFeedCycle(101, 21, 22)
        cycle.query(client)
        cycle.onQueryPositionByPage(dict(market=2, ticker="600000", total_qty=100, sellable_qty=0),
                                    200, 1, 1, 22, True, 101)
        self.assertFalse(cycle.needs_trades)
        cycle.onQueryAsset(dict(buying_power=8900, account_type=0), {}, 21, True, 101)
        self.assertTrue(cycle.needs_trades)
        self.assertFalse(cycle.ready)
        cycle.query_trades(client, 23)
        self.assertFalse(cycle.ready)
        return cycle

    def test_emt_waits_for_complete_trade_pages_and_preserves_unknown_fees(self, _):
        channel = ReadOnlyLink("eastmoney")
        cycle = self.cycle()
        with self.assertRaises(ValueError):
            channel.emt(cycle)
        trade = dict(ticker="600000", market=2, trade_time=20260605103015000, business_type=0, side=1,
                     quantity=100, price=11, trade_amount=1100, exec_id="private", order_emt_id=123)
        cycle.onQueryTradeByPage(trade, 200, 1, 1, 23, True, 101)
        self.assertTrue(cycle.ready)
        packet = channel.emt(cycle)
        self.assertNotIn(b"private", packet)
        fill = json.loads(packet)["fills"][0]
        self.assertIsNone(fill["fee"])
        self.assertEqual((fill["time"], fill["side"], fill["price"]), ("20260605103015", "buy", "11.00"))
        with self.assertRaises(ValueError):
            ReadOnlyLink("cms").emt(cycle)

    def test_emt_rejects_incorrect_session_and_phase(self, _):
        channel = ReadOnlyLink("eastmoney")
        for request, session in [(22, 101), (23, 102)]:
            cycle = self.cycle()
            cycle.onQueryTradeByPage({}, 200, 0, 0, request, True, session)
            self.assertFalse(cycle.ready)
            with self.assertRaises(ValueError):
                channel.emt(cycle)
        cycle = self.cycle()
        cycle.onQueryPositionByPage({}, 200, 0, 0, 23, True, 101)
        with self.assertRaises(ValueError):
            channel.emt(cycle)


if __name__ == "__main__":
    unittest.main()
