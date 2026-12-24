import { randomUUID } from 'node:crypto'
import { setTimeout as delay } from 'node:timers/promises'

const bundle = 'com.local.PilotBrowser'
const actions = new Set(['tabs','new','activate','info','goto','reload','back','forward',
  'close','snapshot','click','text','count','setValue','selectText','screenshot','combined'])
const navigations = new Set(['new','goto','back','forward','reload'])

function webURL(url) {
  const parsed = new URL(url)
  if (!['https:', 'http:'].includes(parsed.protocol) || parsed.username || parsed.password)
    throw new Error('Expected HTTP(S) URL without credentials')
  return parsed.href
}

export class Pilot {
  async run(call, args, emit, fromAX = false) {
    const [op, tab, target, text, mode='bulk'] = args
    if (op === 'browsers') {
      const browsers = [{ id:'pilot', name:'Pilot', bundleId:bundle }]
      emit(browsers)
      return browsers
    }
    if (!actions.has(op)) throw new Error('Unknown Pilot operation')
    const payload = { op, tab }
    if (op === 'reload') {
      if (!['top', 'restore'].includes(target)) throw new Error('Expected scroll: top or restore')
      if (target === 'restore') payload.op = 'reloadRestoringScroll'
    }
    if (op === 'setValue' && !['bulk', 'characters'].includes(mode))
      throw new Error('Expected fill mode: bulk or characters')
    if (op === 'new' || op === 'goto')
      payload.url = op === 'new' && target === 'about:blank' ? target : webURL(target)
    if (['click','text','count','setValue','selectText'].includes(op)) {
      if (fromAX) payload.target = target
      else if (typeof target?.id === 'string') payload.target = { id:target.id }
      else if (typeof target?.css === 'string') payload.target = { css:target.css }
      else throw new Error('Expected DOM ID or locator')
      if (op === 'setValue' || op === 'selectText') {
        if (typeof text !== 'string') throw new Error('Expected text')
        payload.text = text
      }
    }
    const needsTouch = op === 'click' || op === 'setValue'
    const screen = needsTouch ? await call('get_screen_info') : null
    const state = needsTouch ? screen.device_state : await call('get_unlock_state')
    if (!state?.ready) throw new Error('iPhone not ready')
    const foreground = async () => (await call('get_frontmost_app')).bundleId === bundle
    if (!await foreground()) {
      if (op !== 'new') throw new Error('Bring Pilot to the foreground first')
      await call('launch_app', { bundle_id:bundle })
      this.path = null
    }
    if (!this.path) {
      const { data_container } = await call('get_app_info', { bundle_id:bundle })
      if (!/^(?:\/private)?\/var\/mobile\/Containers\/Data\/Application\/[a-f0-9-]{36}$/i.test(data_container))
        throw new Error('Missing Pilot data container')
      this.path = data_container + '/Library/Caches/pilot-'
    }
    const send = async request => {
      const rid = randomUUID()
      const content = JSON.stringify({ ...request, rid, expires:Date.now()/1000 + 8 })
      await call('write_file', { path:this.path + 'in.json', content, encoding:'utf8' })
      for (let i = 0; i < 12; i++) {
        if (i) await delay(130)
        let file
        try { file = await call('read_file', {path:this.path + 'out.json'}) }
        catch (e) {
          if (!await foreground()) throw new Error('Pilot interrupted by a system prompt or app switch. Check the screen before retrying.')
          if (i < 2) continue
          throw e
        }
        const reply = JSON.parse(file.content)
        if (reply.rid !== rid) continue
        if (reply.value?.error) throw new Error(reply.value.error)
        return reply.value
      }
      throw new Error('Pilot did not acknowledge the request. Check the screen before retrying.')
    }
    try {
      if (fromAX || (op === 'activate' && tab == null)) {
        const front = (await send({op:'tabs'})).find(t => t.active)
        if (!front) throw new Error('No active Pilot tab')
        payload.tab = front.id
      }
      if (op === 'screenshot') payload.op = 'info'
      if (op === 'combined') payload.op = 'snapshot'
      if (op === 'click') payload.op = 'tapTarget'
      if (op === 'setValue') {
        payload.op = mode === 'characters' ? 'characterTarget' : 'editTarget'
        payload.editID = randomUUID()
      }
      const requested = Date.now()
      let result = await send(payload)
      if (op === 'click' || (op === 'setValue' && !result.updated)) {
        if (!(op === 'setValue' && result.focused)) {
          const {x, y} = result.point ?? {}
          if (!Number.isFinite(x) || !Number.isFinite(y) ||
              !(x >= 0 && y >= 0 && x < screen.width && y < screen.height))
            throw new Error('Invalid or unavailable tap point')
          if (!await foreground()) throw new Error('Pilot lost focus before tap')
          if (Date.now() - requested > 3000) throw new Error('Tap coordinates expired. Refresh the snapshot.')
          await call('tap_screen',{x,y})
        }
        if (op === 'click') result = {clicked:true}
        else {
          result = await send({op:'replaceSelection',tab:payload.tab,editID:payload.editID,text,mode})
          if (mode === 'characters' && text && !result.updated) {
            // Use the existing iPhone keyboard tool. Each subsequent key requires
            // confirmation that the original editor still owns the caret.
            const parts = new Intl.Segmenter('und', {granularity:'grapheme'}).segment(text)
            for (const {segment, index} of parts) {
              if (result.readyForInput !== true || !await foreground())
                throw new Error('Keyboard target unavailable. Inspect the current field.')
              await call('type_text', {text:segment})
              const end = index + segment.length
              result = await send({op:end === text.length ? 'verifyEdit' : 'verifyPrefix',
                tab:payload.tab, editID:payload.editID, text:text.slice(0,end)})
            }
            result = {...result, inputMethod:'ios-mcp.type_text'}
          }
          if (result.updated !== true) throw new Error('Unable to verify the edited value')
        }
      }
      if (navigations.has(op)) {
        for (let i = 0; i < 16; i++) {
          result = await send({op:'info',tab:result.id})
          if (result.failure) throw new Error(result.failure)
          if (!result.loading) break
        }
        if (result.loading) throw new Error('Tab still loading. Check tab.info().')
      }
      if (op !== 'screenshot') emit(result)
      if (op === 'combined' || op === 'screenshot') {
        if (!await foreground()) throw new Error('Pilot is no longer in the foreground')
        const block = await call('screenshot')
        if (block.type !== 'image') throw new Error('Screenshot unavailable')
        emit(block)
      }
      return op === 'count' ? result.count : op === 'text' ? result.text : result
    } catch (e) {
      this.path = null
      throw e
    }
  }
}
