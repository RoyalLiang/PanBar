"""Synthetic terminal replies used by both Python and the app test target."""
import json
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace as Row
from unittest.mock import patch

from broker_snapshot import ReadOnlyLink, EmtFeedCycle


class Terminal:
    def __init__(self):
        self.filled = False
        self.account = Row(account_id="fixture-private", account_type=2)

    def queryAsset(self, session, request):
        return 0

    def queryPositionByPage(self, params, session, request):
        return 0

    def queryTradesByPage(self, params, session, request):
        return 0

    def query_stock_asset(self, account):
        return Row(**vars(account), cash=18998 if self.filled else 20000)

    def query_stock_positions(self, account):
        return [Row(**vars(account), stock_code="600000.SH", volume=900 if self.filled else 800, can_use_volume=500)]

    def query_stock_trades(self, account):
        if not self.filled:
            return []
        return [Row(**vars(account), stock_code="600000.SH", order_type=23, traded_id="fixture-fill",
                    order_id=107, traded_amount=1000, traded_volume=100, traded_price=10, commission=2,
                    traded_time=int(datetime.fromisoformat("2026-06-05T10:30:05+08:00").timestamp()))]

    def emt(self, link, base):
        cycle = EmtFeedCycle(1, base, base+1)
        cycle.query(self)
        cycle.onQueryAsset(dict(buying_power=18998 if self.filled else 20000, account_type=0),
                           {}, base, True, 1)
        cycle.onQueryPositionByPage(dict(ticker="600000", market=2, total_qty=900 if self.filled else 800,
                                         sellable_qty=500), 200, 1, 0, base+1, True, 1)
        cycle.query_trades(self, base+2)
        trade = dict(ticker="600000", market=2, side=1, quantity=100, price=10, trade_time=20260605103005000,
                     business_type=0, exec_id="fixture-fill", order_emt_id=107, trade_amount=1000)
        cycle.onQueryTradeByPage(trade if self.filled else {}, 200, int(self.filled), 0, base+2, True, 1)
        return link.emt(cycle)


def examples():
    terminal = Terminal()
    with patch("broker_snapshot.uuid4", side_effect=["c0324215-e446-4ebb-86af-7d5e42d49eb0",
                                                   "109fd0ec-0788-49e9-9309-da909d02fb3d"]):
        east, cms = ReadOnlyLink("eastmoney"), ReadOnlyLink("cms")
    results = {}
    for index, stamp in enumerate(["20260605103000", "20260605103010"]):
        terminal.filled = bool(index)
        with patch("broker_snapshot._stamp", return_value=stamp):
            results["emt-" + str(index)] = json.loads(terminal.emt(east, 10 + 3*index))
            results["xt-" + str(index)] = json.loads(cms.xtquant(terminal, terminal.account))
    return results


FIXTURE = Path(__file__).with_name("broker_scenarios.json")
if __name__ == "__main__":
    FIXTURE.write_text(json.dumps(examples(), indent=2) + "\n", encoding="utf8")
