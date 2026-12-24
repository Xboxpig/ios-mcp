import test from 'node:test'
import assert from 'node:assert/strict'
import { Repl } from './repl.mjs'

function phone(t) {
  const calls = []
  const element = { type: 'control', text: '测试', clickable: true, rect: { x: 10, y: 20, width: 80, height: 30 } }
  const screen = { width: 390, height: 844, device_state: { ready: true } }
  const front = { bundleId: 'test.app' }
  const snap = { frontmost: front, screen, elements: [element], screenshot: 'AAAA', screenshot_mime: 'image/jpeg' }
  const responses = {
    get_screen_info: screen, get_frontmost_app: front, describe_screen: snap,
    screenshot: { type: 'image', data: 'AAAA', mimeType: 'image/jpeg' },
  }
  const r = new Repl(async (name, params) => {
    calls.push([name, params])
    if (responses[name] instanceof Error) throw responses[name]
    return responses[name] ?? 'OK'
  })
  t.after(() => r.vm.dispose())
  async function run(code, error) {
    const result = await r.execute({ code })
    if (error) {
      assert.equal(result.isError, true)
      assert.match(result.content.at(-1).text, error)
    } else assert.ok(!result.isError, JSON.stringify(result))
    return result.content
  }
  return { r, run, calls, screen, snap, front, responses }
}

test('session, numbered AX, delta, image blocks and reset', async t => {
  const { r, run, snap } = phone(t)
  const [, ax, image] = await run('let app = await cua.getApp(); await app.getAXStateAndScreenshot()')
  assert.equal(image.type, 'image')
  assert.equal(JSON.parse(ax.text).elements[0].id, 1)
  assert.ok(!ax.text.includes('AAAA'))
  const diff = async () => JSON.parse((await run('await app.getAXState({diff:true})'))[0].text)
  assert.deepEqual((await diff()).added, [])
  snap.elements = [{ ...snap.elements[0], text: '更新' }]
  const delta = await diff()
  assert.deepEqual(delta.removed, [1])
  assert.equal(delta.added[0].id, 2)
  assert.equal((await run('await app.getScreenshot()'))[0].mimeType, 'image/jpeg')
  r.reset()
  await run('await app.getScreenshot()', /app/)
})

test('fresh AX hit and coordinate gestures use points', async t => {
  const { run, calls } = phone(t)
  await run('let app=await cua.getApp("test.app"); await app.getAXState(); await app.click(1)')
  assert.deepEqual(calls.at(-1), ['tap_screen', { x: 50, y: 35 }])
  await run('await app.click([180,390], {clickCount:2})')
  assert.deepEqual(calls.at(-1), ['double_tap', {x:180, y:390}])
  await run('await app.click([20,30], {mouseButton:"right"})')
  assert.equal(calls.at(-1)[0], 'long_press')
  await run('await app.drag([10,20],[22,32])')
  assert.deepEqual(calls.at(-1), ['drag_and_drop', {fromX:10,fromY:20,toX:22,toY:32}])
  await run('await app.scroll([100,400],"down",2)')
  assert.deepEqual(calls.at(-1), ['swipe_screen', {fromX:100,fromY:400,toX:100,toY:240}])
})

test('stale IDs, changed app, invalid points and lock prevent touch', async t => {
  const { run, calls, screen, snap, front } = phone(t)
  await run('let app=await cua.getApp(); await app.getAXState()')
  snap.elements = []
  await run('await app.click(1)', /Stale/)
  await run('await app.click(10)', /Unknown/)
  await run('await app.click([390,0])', /outside/)
  front.bundleId = 'other'
  await run('await app.click([10,20])', /Foreground/)
  screen.device_state.ready = false
  await run('await app.click([10,20])', /ready/)
  assert.ok(!calls.some(([name]) => name === 'tap_screen'))
})

test('special keys and text fallback only on confirmed failure', async t => {
  const { run, calls, responses } = phone(t)
  await run('let app=await cua.getApp(); await app.pressKey("Return")')
  assert.deepEqual(calls.at(-1), ['press_key', {key:'enter'}])
  responses.input_text = Object.assign(new Error('Input failed'), {inputFailed:true})
  await run('await app.typeText("中文")')
  assert.deepEqual(calls.at(-1), ['type_text', {text:'中文'}])
  responses.input_text = new Error('transport')
  await run('await app.typeText("中文")', /transport/)
  assert.equal(calls.at(-1)[0], 'input_text')
})

test('guest isolation, no unawaited tap, timeout and recovery', async t => {
  const { r, run, calls } = phone(t)
  assert.equal((await run('console.log(typeof process + typeof require)'))[0].text, 'undefinedundefined')
  await run('let app=await cua.getApp(); app.click([10,20])', /Await/)
  assert.ok(!calls.some(([name]) => name === 'tap_screen'))
  assert.ok((await r.execute({ code:'while(true){}', timeout_ms:25 })).isError)
  await run('await cua.getState()')
})
