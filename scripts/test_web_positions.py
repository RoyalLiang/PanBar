"""Optional Playwright DOM tests. All requests intercepted, synthetic data only."""
from pathlib import Path
import json
import os
import shutil
script=(Path(__file__).resolve().parents[1] / "PanBar/Domain/Services/WebPositionReader.swift").read_text().split('#"""')[1].split('"""#')[0]
base='https://jywg.18.cn/Search/Position'
table="""<table><thead><tr><th>证券名称</th><th>证券代码</th><th>股东代码</th><th>可用余额</th><th>股票余额</th><th>成本价</th></tr></thead>
<tbody><tr><td>测试</td><td>000001</td><td>do-not-export</td><td>200</td><td>1,200</td><td>10.345</td></tr></tbody></table>"""
label='<span>资金账号：12****5678</span>'


if __name__ == "__main__":
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        browser=p.chromium.launch(executable_path=os.getenv('CHROMIUM') or shutil.which('chromium'),headless=True)
        context=browser.new_context(offline=True,service_workers='block')
        page=context.new_page()
        # Every request fulfilled with synthetic HTML. Never contact the broker.
        context.route("**/*",lambda route: route.fulfill(status=200,content_type='text/html; charset=utf-8',body='<html><body></body></html>'))
        passed=[]
        def run(name,html,url=base,expected=''):
            page.goto(url)
            page.set_content('<!doctype html><meta charset="utf-8">'+html)
            result=page.evaluate(script)
            if expected:
                value=json.loads(result)
                assert value["rows"]==[['000001','测试','1,200','200','10.345']],value
                assert value["mask"]==('12****5678' if expected=='auto' else None)
                assert 'do-not-export' not in result
            else: assert result=='',name
            passed.append(name)
        run('valid',label+table,expected='auto')
        run('missing-mask',table,expected='once')
        run('unmasked',label.replace('****','1234')+table,expected='once')
        run('ambiguous',label+label.replace('5678','9876')+table,expected='once')
        run('hidden label',label.replace('<span','<span hidden')+table,expected='once')
        run('login','<input type=password value="do-not-export">'+label+table)
        run('challenge','<input autocomplete="one-time-code">'+label+table)
        run('dialog','<dialog open>Confirm</dialog>'+label+table)
        run('wrong-origin',label+table,url='https://example.invalid/Search/Position')
        run('orders',label+table,url='https://jywg.18.cn/Search/Orders')
        run('login-route',label+table,url='https://jywg.18.cn/Login')
        run('query',label+table,url=base+'?return=x')
        run('hash',label+table,url=base+'#other')
        run('multiple',label+table+table)
        run('hidden table',label+table.replace('<table>','<table hidden>'))
        run('pages','<div class="pagination">2</div>'+label+table)
        run('merged',label+table.replace('<td>200','<td colspan=2>200'))
        run('missing available',label+table.replace('可用余额','其它'))
        run('duplicate quantity',label+table.replace('股东代码','证券数量'))
        run('empty cell',label+table.replace('>200<','><'))
        run('field',label+table.replace('>测试<','><input value="do-not-export"><'))
        run('no header',label+table.split('</thead>')[1])
        print('Verified offline DOM scenarios:',len(passed))
        browser.close()
