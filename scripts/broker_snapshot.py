"""Read-only adapters for an existing authorized cash-account session.

Return only PanBar's simulation CSV in memory. No login, credentials, network
server, trading methods or file writes. See docs/BROKER.md before integration.
"""
import csv
import io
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


def xtquant_snapshot(trader, account, *, broker):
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
    return _render(broker, "xtquant", stamp, cash, positions)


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

    def onQueryPositionByPage(self, data, count, sequence, reference, request, last, session):
        try:
            self._validate(request, self._position_request, last, session)
            _check(not self._last and self._next is None and count == self.PAGE_SIZE)
            if data:
                _check(sequence == self._page_count + 1 and sequence <= count and len(self._positions) < 10_000)
                # EMT trading market identifiers are reversed from the quote API.
                market = {1: "SZ", 2: "SH"}[data["market"]]
                self._positions.append(_position(data["ticker"], market, data["total_qty"], data["sellable_qty"]))
                self._page_count += 1
            else:
                _check(last and sequence == 0 and self._page_count == 0)
            if sequence == count:
                _check(last and type(reference) is int and reference > 0 and reference not in self._references)
                self._references.add(reference)
                self._next = reference
            elif last:
                self._last = True
        except (KeyError, ValueError, TypeError):
            self._failed = True

    def snapshot(self):
        _check(not self._failed and self._cash is not None and self._last)
        return _render("eastmoney", "emt", self._stamp, self._cash, self._positions)
