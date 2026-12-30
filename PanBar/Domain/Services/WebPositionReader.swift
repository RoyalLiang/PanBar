/// Runs in an isolated WKContentWorld on the main frame of the positions page
/// only. Never read input values, page HTML, links, cookies or web storage.
/// Unknown columns (including shareholder identifiers) are not serialized.
extension EastMoneyWeb {
    static let readPositions = #"""
    (() => {
      "use strict";
      if (window !== window.top || location.origin !== "https://jywg.18.cn" ||
          !/^\/search\/position\/?$/i.test(location.pathname) || location.search ||
          location.hash || document.readyState !== "complete") return "";
      const shown = e => {
        if (!e || !e.getClientRects().length || e.closest('[hidden],[aria-hidden="true"]')) return false;
        const css = getComputedStyle(e);
        return css.visibility === "visible" && css.opacity !== "0" && css.display !== "none";
      };
      if (Array.from(document.querySelectorAll(
          'input[type="password"],input[autocomplete="one-time-code"],dialog[open],[role="dialog"],[aria-busy="true"]'
      )).some(shown)) return "";
      const text = e => e.innerText.trim();
      // Never treat a recognizably paginated view as a complete snapshot.
      if (Array.from(document.querySelectorAll(
          'a[rel="next"],.pagination,.pager,[aria-label="分页"],[aria-label="下一页"]'
      )).some(shown)) return "";
      const columns = [
        ["证券代码","股票代码","代码"],
        ["证券名称","股票名称","名称"],
        ["股票余额","证券余额","持仓数量","持仓股数","当前持仓","证券数量","持仓数量(股)","持仓数量（股）"],
        ["可用余额","可用股份","可卖数量","可用数量","可卖股数","可卖余额","可用数量(股)","可用数量（股）"],
        ["成本价","成本价格","持仓成本价","成本价(元)","成本价（元）"]
      ];
      let rows = null;
      for (const table of document.querySelectorAll("table")) {
        if (!shown(table)) continue;
        const visible = Array.from(table.rows).filter(shown);
        if (!visible.length) continue;
        const cells = Array.from(visible[0].cells);
        const names = cells.map(c => shown(c) ? text(c).replace(/\s/g, "") : "");
        const indices = columns.map(group => names.flatMap((n,i) => group.includes(n) ? [i] : []));
        if (indices.some(a => a.length === 0)) continue;
        if (rows || indices.some(a => a.length !== 1) || visible.length < 2 || visible.length > 10001 ||
            cells.some(c => c.colSpan !== 1 || c.rowSpan !== 1)) return "";
        rows = [];
        for (const row of visible.slice(1)) {
          if (row.cells.length !== cells.length || Array.from(row.cells).some(c => c.colSpan !== 1 || c.rowSpan !== 1)) return "";
          const selected = indices.map(([i]) => row.cells[i]);
          if (selected.some(c => !shown(c) || c.querySelector("input,select,textarea,table"))) return "";
          const values = selected.map(text);
          if (values.some(s => !s || s.length > 32 || /[\t\r\n]/.test(s))) return "";
          rows.push(values);
        }
      }
      if (!rows) return "";
      // Accept only an already masked, explicitly labelled cash-account marker.
      // An absent, ambiguous or unmasked marker limits the user to a one-off review.
      const markers = new Set();
      for (const label of document.querySelectorAll("span,label,dt,th,div,p,li")) {
        if (label.childElementCount > 1 || label.closest("form,table tbody") || !shown(label)) continue;
        const start = label.firstChild;
        if (!start || start.nodeType !== 3 || !start.nodeValue.trimStart().startsWith("资金")) continue;
        const s = text(label);
        if (!/^资金(?:账号|帐号|账户)\s*[：:]/.test(s)) continue;
        const match = s.match(/^资金(?:账号|帐号|账户)\s*[：:]\s*([0-9]{0,4}\*{2,12}[0-9]{4})$/);
        markers.add(match ? match[1] : "");
      }
      const mask = markers.size === 1 ? [...markers][0] || null : null;
      return JSON.stringify({mask,rows});
    })()
    """#
}
