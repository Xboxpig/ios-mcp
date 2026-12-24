import test from 'node:test'
import assert from 'node:assert/strict'
import { Repl } from './repl.mjs'

function pilot(t) {
  const status = { ready:true, bundleId:'com.local.PilotBrowser' }
  const rows = []
  const calls = []
  const tab = {id:'a',active:true}
  const base = '/var/mobile/Containers/Data/Application/00000000-0000-0000-0000-000000000001/Library/Caches/pilot-'
  const repl = new Repl(async (name, args) => {
    calls.push(name)
    switch (name) {
      case 'type_text': (status.keys ??= []).push(args.text); return {}
      case 'get_screen_info': return {width:390,height:844,device_state:{ready:status.ready}}
      case 'tap_screen': status.lastTap = args; return 'Tapped'
      case 'get_unlock_state': return {ready:status.ready}
      case 'get_frontmost_app': return {bundleId:status.bundleId}
      case 'get_app_info': return {data_container:base.split('/Library')[0]}
      case 'write_file':
        assert.equal(args.path,base+'in.json')
        rows.push(JSON.parse(args.content))
        return {}
      case 'read_file': {
        assert.equal(args.path,base+'out.json')
        const {rid,op} = rows.at(-1)
        const value = ({
          tabs:[tab], count:{count:1}, tapTarget:{point:status.point ?? {x:30,y:60}},
          editTarget:status.edit ?? {point:{x:80,y:120}},
          characterTarget:status.edit ?? {point:{x:80,y:120}},
          replaceSelection:status.reply ?? (rows.at(-1).mode === 'characters' && rows.at(-1).text
            ? {readyForInput:true} : {updated:true}),
          verifyPrefix:status.prefix ?? {readyForInput:true},
          verifyEdit:{updated:true},
        })[op] ?? tab
        return {content:JSON.stringify({rid,value})}
      }
      default: throw new Error('Unexpected operation ' + name)
    }
  })
  t.after(() => repl.vm.dispose())
  return {status, rows, calls, run:code=>repl.execute({code})}
}

test('Pilot maps tab methods to structured operations and isolates input strings', async t => {
  const {run,rows} = pilot(t)
  assert.ok(!(await run('let tab=await cua.createBrowserTab("pilot","https://example.com")')).isError)
  const value = "你好 '); alert(1) //"
  assert.ok(!(await run('await tab.locator("#input").fill(' + JSON.stringify(value) + ')')).isError)
  assert.equal(rows.at(-1).text,value)
  assert.deepEqual(rows.at(-2).target,{css:'#input'})
  assert.ok(rows.at(-2).editID)
  assert.equal(rows.at(-1).editID,rows.at(-2).editID)
  assert.ok(!(await run('await tab.selectText("element-1","你好")')).isError)
  assert.deepEqual(rows.at(-1).target,{id:'element-1'})
  assert.deepEqual(rows.map(r=>r.op),['new','info','editTarget','replaceSelection','selectText'])
  assert.equal(rows.at(-1).tab,'a')
})

test('Pilot refuses locked, background, non-web and unknown commands', async t => {
  const {run,status,calls} = pilot(t)
  assert.ok((await run('await cua.createBrowserTab("pilot","file:///etc/hosts")')).isError)
  assert.ok((await run('await request("pilot",null,["run_command"])')).isError)
  assert.equal(calls.length,0)
  status.ready = false
  assert.ok((await run('await cua.getTab()')).isError)
  status.ready = true
  status.bundleId = 'other.app'
  assert.ok((await run('await cua.listTabs()')).isError)
  assert.ok(!calls.includes('write_file'))
})

test('a locator tap is issued once and rejected outside the screen', async t => {
  const {run,status,calls} = pilot(t)
  await run('let tab=await cua.getTab("a")')
  assert.ok(!(await run('await tab.locator("button").click()')).isError)
  assert.deepEqual(status.lastTap,{x:30,y:60})
  status.point={x:-7,y:10}
  assert.ok((await run('await tab.click("bad-id")')).isError)
  status.ready=false
  assert.ok((await run('await tab.setValue("id","a")')).isError)
  assert.equal(calls.filter(c=>c==='tap_screen').length,1)
})

test('focused editor skips tap, readback failure stops the cell', async t => {
  const {run,status,calls,rows} = pilot(t)
  status.edit={focused:true}
  status.reply={error:'Value did not persist'}
  const r=await run('let tab=await cua.getTab("a"); await tab.setValue("first",""); await tab.click("submit")')
  assert.ok(r.isError)
  assert.match(r.content.at(-1).text,/Value did not persist/)
  assert.ok(!calls.includes('tap_screen'))
  assert.deepEqual(rows.map(r=>r.op),['activate','editTarget','replaceSelection'])
})

test('reload policy and character fill remain explicit over the bridge', async t => {
  const {run,rows,status} = pilot(t)
  const res = await run(`let tab=await cua.getTab("a")
    await tab.reload()
    await tab.reload({scroll:"restore"})
    await tab.locator("textarea").fill("👋🏽你好",{mode:"characters"})
    await tab.setValue("b","",{mode:"characters"})`)
  assert.ok(!res.isError,JSON.stringify(res.content))
  assert.deepEqual(rows.map(x=>x.op),['activate','reload','info','reloadRestoringScroll','info',
    'characterTarget','replaceSelection','verifyPrefix','verifyPrefix','verifyEdit',
    'characterTarget','replaceSelection'])
  assert.deepEqual(status.keys,['👋🏽','你','好'])
  assert.deepEqual(rows.slice(7,10).map(x=>x.text),['👋🏽','👋🏽你','👋🏽你好'])
  assert.ok(rows.slice(7,10).every(x=>x.editID===rows[5].editID))
  assert.match(JSON.stringify(res.content),/ios-mcp.type_text/)
  assert.doesNotMatch(JSON.stringify(res.content),/"automated"/)
  for (const i of [5,10]) {
    assert.equal(rows[i+1].mode,'characters')
    assert.equal(rows[i].editID,rows[i+1].editID)
  }
  assert.equal(rows[6].text,'👋🏽你好')
  assert.equal(rows[11].text,'')
  const before = rows.length
  assert.ok((await run('await tab.reload({scroll:"bad"})')).isError)
  assert.ok((await run('await tab.locator("input").fill("x",{mode:"bad"})')).isError)
  assert.equal(rows.length,before)
})

test('keyboard entry stops immediately if the field or selection changes', async t => {
  const {run,status,rows} = pilot(t)
  status.prefix={error:'Field or caret changed'}
  const result = await run('let t=await cua.getTab("a");await t.locator("input").fill("abc",{mode:"characters"})')
  assert.ok(result.isError)
  assert.match(result.content.at(-1).text,/caret changed/)
  assert.deepEqual(status.keys,['a'])
  assert.equal(rows.at(-1).op,'verifyPrefix')
})
