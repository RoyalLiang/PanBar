"""Read-only adapters for an existing authorized cash-account session.

Return a simulation CSV or read-only JSON snapshot in memory. No login, credentials, network
server or trading methods. Only publish() writes a local file. See docs/BROKER.md before integration.
"""
import csv
import hashlib
import io
import json
import os
import tempfile
from uuid import uuid4
from pathlib import Path
import re
from datetime import datetime, timedelta, timezone
from decimal import Decimal

_SHANGHAI = timezone(timedelta(hours=8))


def _stamp():
    return datetime.now(_SHANGHAI).strftime("%Y%m%d%H%M%S")


def _check(condition):
    if not condition:
        raise ValueError("Inconsistent or unsupported cash account snapshot")


def _cash(value):
    _check(type(value) in (Decimal, int, float))
    amount = Decimal(str(value))
    _check(amount.is_finite() and 0 <= amount < 10**15 and amount == amount.quantize(Decimal(".01")))
    return format(abs(amount), ".2f")


def _position(code, market, total, sellable):
    _check(isinstance(code, str) and re.fullmatch(r"(?:60[0135]|00[0123])[0-9]{3}", code))
    _check(code != "000000" and market == ("SH" if code.startswith("6") else "SZ"))
    _check(type(total) is int and type(sellable) is int and 0 <= sellable <= total < 10**10)
    return code, total, sellable


def _render(broker, source, stamp, cash, positions):
    _check(len(positions) <= 10_000 and len({row[0] for row in positions}) == len(positions))
    output = io.StringIO(newline="")
    writer = csv.writer(output)
    writer.writerow(("broker", "source", "captured_at", "cash", "code", "total", "sellable"))
    for row in sorted(positions) or [("", "", "")]:
        writer.writerow((broker, source, stamp, cash, *row))
    return output.getvalue()


def _xt_balances(trader, account, broker):
    """Use only with an already connected, broker-approved XtQuant terminal."""
    _check(broker in ("eastmoney", "cms"))
    account_id = account.account_id
    _check(isinstance(account_id, str) and account_id.strip() and account.account_type == 2)
    stamp = _stamp()
    asset = trader.query_stock_asset(account)
    _check(asset is not None and asset.account_id == account_id and asset.account_type == 2)
    cash = _cash(asset.cash)
    rows = trader.query_stock_positions(account)
    _check(isinstance(rows, (list, tuple)) and len(rows) <= 10_000)
    positions = []
    for row in rows:
        _check(row.account_id == account_id and row.account_type == 2)
        code, _, market = row.stock_code.partition(".")
        positions.append(_position(code, market, row.volume, row.can_use_volume))
    return stamp, cash, positions


def xtquant_snapshot(trader, account, *, broker):
    return _render(broker, "xtquant", *_xt_balances(trader, account, broker))


class EmtSnapshot:
    """One session with dedicated asset and paged position requests. Route callbacks serially.

    Signatures match vnpy_emt 2.10.0. Discard the collector on disconnect
    or timeout. No account identifier or unfiltered callback is retained.
    """

    PAGE_SIZE = 200

    def __init__(self, session, asset_request, position_request):
        _check(all(type(i) is int and i > 0 for i in (session, asset_request, position_request)))
        _check(asset_request != position_request)
        self._session = session
        self._asset_request = asset_request
        self._position_request = position_request
        self._requests = {asset_request, position_request}
        self._references = {0}
        self._next = None
        self._page_count = 0
        self._stamp = None
        self._failed = False
        self._cash = None
        self._positions = []
        self._received = 0
        self._last = False

    def query(self, client):
        """Register callback routing before calling. These are the only SDK requests."""
        _check(self._stamp is None and not self._failed)
        self._stamp = _stamp()
        try:
            _check(client.queryAsset(self._session, self._asset_request) == 0)
            self._page(client, 0)
        except Exception:
            self._failed = True
            raise

    def _page(self, client, reference):
        params = {"req_count": self.PAGE_SIZE, "reference": reference, "reserved": 0}
        _check(client.queryPositionByPage(params, self._session, self._position_request) == 0)

    @property
    def needs_page(self):
        return not self._failed and self._next is not None

    def next_page(self, client, request):
        """Dispatch outside the callback with a new request ID."""
        _check(self.needs_page and type(request) is int and request > 0 and request not in self._requests)
        self._requests.add(request)
        self._position_request = request
        reference, self._next = self._next, None
        self._page_count = 0
        try:
            self._page(client, reference)
        except Exception:
            self._failed = True
            raise

    def _validate(self, request, expected, last, session):
        _check(not self._failed and self._stamp and session == self._session
               and request == expected and type(last) is bool)

    def onQueryAsset(self, data, error, request, last, session):
        try:
            self._validate(request, self._asset_request, last, session)
            _check(not error or isinstance(error, dict) and error.get("error_id") == 0)
            _check(last and self._cash is None and data["account_type"] == 0)
            self._cash = _cash(data["buying_power"])
        except (KeyError, ArithmeticError, ValueError, TypeError):
            self._failed = True

    def _append(self, data):
        # EMT trading market identifiers are reversed from the quote API.
        market = {1: "SZ", 2: "SH"}[data["market"]]
        self._positions.append(_position(data["ticker"], market, data["total_qty"], data["sellable_qty"]))

    def onQueryPositionByPage(self, data, count, sequence, reference, request, last, session):
        self._receive(data, count, sequence, reference, request, last, session)

    def _receive(self, data, count, sequence, reference, request, last, session):
        try:
            self._validate(request, self._position_request, last, session)
            _check(not self._last and self._next is None and count == self.PAGE_SIZE)
            if data:
                _check(sequence == self._page_count + 1 and sequence <= count and self._received < 10_000)
                self._append(data)
                self._received += 1
                self._page_count += 1
            else:
                _check(last and sequence == 0 and self._page_count == 0)
            if sequence == count:
                _check(last and type(reference) is int and reference > 0 and reference not in self._references)
                self._references.add(reference)
                self._next = reference
            elif last:
                self._last = True
        except (KeyError, ArithmeticError, ValueError, TypeError):
            self._failed = True

    def snapshot(self):
        _check(not self._failed and self._cash is not None and self._last)
        return _render("eastmoney", "emt", self._stamp, self._cash, self._positions)


def _fill(code, market, time, side, qty, price, amount, fee, execution, order):
    _position(code, market, qty, 0)
    _check(0 < qty <= 1_000_000 and isinstance(execution, str) and execution.strip() and order)
    _check(Decimal(_cash(price)) * qty == Decimal(_cash(amount)) > 0)
    identity = [market, time[:8], execution, str(order)]
    return identity, dict(code=code, time=time, side=side, shares=qty, price=_cash(price),
                          fee=None if fee is None else _cash(fee))


class EmtFeedCycle(EmtSnapshot):
    """Query balances and positions first, then all trade pages on the same session."""

    def __init__(self, session, asset_request, position_request):
        super().__init__(session, asset_request, position_request)
        self._trades = False
        self._fills = []

    @property
    def needs_trades(self):
        return not self._failed and self._last and self._cash is not None and not self._trades

    @property
    def ready(self):
        return self._trades and self._last and not self._failed

    def query_trades(self, client, request):
        _check(self.needs_trades and type(request) is int and request > 0 and request not in self._requests)
        self._trades = True
        self._last = False
        self._references = {0}
        self._received = 0
        self._next = 0
        self.next_page(client, request)

    def _page(self, client, reference):
        if not self._trades:
            return super()._page(client, reference)
        params = {"req_count": self.PAGE_SIZE, "reference": reference, "reserved": 0}
        _check(client.queryTradesByPage(params, self._session, self._position_request) == 0)

    def onQueryPositionByPage(self, *args):
        if self._trades:
            self._failed = True
        self._receive(*args)

    def onQueryTradeByPage(self, *args):
        if not self._trades:
            self._failed = True
        self._receive(*args)

    def _append(self, data):
        if not self._trades:
            return super()._append(data)
        time = str(data["trade_time"])
        _check(len(time) == 17 and time.isascii() and time.isdigit() and data["business_type"] == 0)
        self._fills.append(_fill(data["ticker"], {1: "SZ", 2: "SH"}[data["market"]], time[:14],
                                 {1: "buy", 2: "sell"}[data["side"]], data["quantity"], data["price"],
                                 data["trade_amount"], None, data["exec_id"], data["order_emt_id"]))


class ReadOnlyLink:
    """Keep one object per logged-in session. Recreate it on reconnect or account change."""

    def __init__(self, broker):
        _check(broker in ("eastmoney", "cms"))
        self.broker = broker
        self._connection = str(uuid4())
        self._owner = None

    def _digest(self, parts):
        return hashlib.sha256(json.dumps([self._connection, parts]).encode()).hexdigest()

    def _bind(self, source, owner):
        token = self._digest([source, owner])
        if self._owner is None:
            self._owner = token
        _check(self._owner == token)

    def xtquant(self, trader, account):
        self._bind("xtquant", account.account_id)
        stamp, cash, positions = _xt_balances(trader, account, self.broker)
        trades = trader.query_stock_trades(account)
        _check(isinstance(trades, (list, tuple)) and len(trades) <= 10_000)
        fills = []
        for row in trades:
            _check(row.account_id == account.account_id and row.account_type == 2)
            code, _, market = row.stock_code.partition(".")
            time = datetime.fromtimestamp(row.traded_time, _SHANGHAI).strftime("%Y%m%d%H%M%S")
            fills.append(_fill(code, market, time, {23: "buy", 24: "sell"}[row.order_type], row.traded_volume,
                               row.traded_price, row.traded_amount, getattr(row, "commission", None),
                               row.traded_id, row.order_id))
        return self._packet("xtquant", stamp, cash, positions, fills)

    def emt(self, cycle):
        _check(self.broker == "eastmoney" and cycle.ready)
        self._bind("emt", cycle._session)
        return self._packet("emt", cycle._stamp, cycle._cash, cycle._positions, cycle._fills)

    def _packet(self, source, start, cash, positions, fills):
        stamp = _stamp()
        _check(start[:8] == stamp[:8] and start <= stamp)
        fmt = "%Y%m%d%H%M%S"
        _check(datetime.strptime(stamp, fmt) - datetime.strptime(start, fmt) <= timedelta(seconds=120))
        _check(len({p[0] for p in positions}) == len(positions))
        unique = {}
        for identity, fill in fills:
            _check(start[:8] == fill["time"][:8] and fill["time"] <= stamp)
            datetime.strptime(fill["time"], "%Y%m%d%H%M%S")
            key = self._digest(identity)
            item = dict(reference=key, **fill)
            _check(key not in unique or item == unique[key])
            unique[key] = item
        rows = [dict(code=c, total=t, sellable=s) for c, t, s in sorted(positions)]
        return json.dumps(dict(version=1, broker=self.broker, connection=self._connection, source=source,
                               capturedAt=stamp, cash=cash, positions=rows, fills=list(unique.values())),
                          separators=(",", ":")).encode()


def publish(path, packet):
    """Atomically replace a dedicated local file previously selected for the read-only feed."""
    target = Path(path)
    _check(target.name.endswith(".panbar.json") and not target.is_symlink() and len(packet) <= 2 * 1024**2)
    tmp = tempfile.NamedTemporaryFile(dir=target.parent, delete=False)
    try:
        with tmp:
            tmp.write(packet)
        os.replace(tmp.name, target)
    finally:
        if os.path.exists(tmp.name):
            os.unlink(tmp.name)
