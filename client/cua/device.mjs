// Only these high-level operations cross the guest boundary. The phone still
// enforces its own lock guard for every interaction.
function check(ok, message) {
  if (!ok) throw new Error(message)
}

function point(p, screen) {
  check(Array.isArray(p) && p.length === 2 && p.every(Number.isFinite),
    'Expected [x, y] in screen points')
  const [x, y] = p
  check(x >= 0 && y >= 0 && x < screen.width && y < screen.height, 'Point outside screen')
  return { x, y }
}

function key({ text, type, rect, clickable }) {
  return JSON.stringify([text, type, clickable, rect?.x, rect?.y, rect?.width, rect?.height])
}

function assertFront(app, actual) {
  check(app && actual?.bundleId === app, 'Foreground app changed. Call cua.getApp() again.')
}

function image(data, mimeType) {
  check(data && mimeType?.startsWith('image/'), 'Screenshot unavailable')
  return { type: 'image', data, mimeType }
}

export class Device {
  constructor() {
    this.next = 1
    this.nodes = new Map()
  }

  async observe(app, options, shot, emit) {
    const snap = await this.call('describe_screen', {
      clickable_only: false, include_screenshot: shot, include_ocr: !!options.ocr,
      ...(options.engine ? { engine: options.engine } : {}),
    })
    assertFront(app, snap.frontmost)
    check(Array.isArray(snap.elements), 'AX unavailable')
    const delta = options.diff && app === this.lastApp
    const old = app === this.lastApp ? this.nodes : new Map()
    const byKey = new Map()
    for (const [id, el] of old) {
      const k = key(el)
      if (!byKey.has(k)) byKey.set(k, [])
      byKey.get(k).push(id)
    }
    const rows = new Map()
    for (const el of snap.elements) {
      const id = byKey.get(key(el))?.shift() ?? this.next++
      rows.set(id, { id, ...el })
    }
    const result = { bundleId: app, screen: snap.screen, count: rows.size,
      ...(delta ? {
        added: [...rows.values()].filter(el => !old.has(el.id)),
        removed: [...old.keys()].filter(id => !rows.has(id)),
      } : { elements: [...rows.values()] }),
      ocr: snap.ocr_texts, ocrError: snap.ocr_error,
    }
    if (!rows.size) result.hint = 'No visible AX elements. Try screenshot or OCR.'
    emit(result)
    if (shot) emit(image(snap.screenshot, snap.screenshot_mime))
    this.lastApp = app
    this.nodes = rows
    return result
  }

  async target(app, id) {
    const el = this.nodes.get(id)
    check(app === this.lastApp && el?.rect, 'Unknown AX id. Refresh getAXState().')
    const snap = await this.call('describe_screen', { clickable_only: false })
    assertFront(app, snap.frontmost)
    check(snap.elements?.some(candidate => key(candidate) === key(el)),
      'Stale AX id. Refresh getAXState().')
    const { x, y, width, height } = el.rect
    check(width > 0 && height > 0, 'Element has no tap point')
    return [x + width / 2, y + height / 2]
  }

  async run(op, app, args, emit) {
    const [a, b, c] = args
    const show = value => { emit(value); return value }
    switch (op) {
      case 'write': return show(a)
      case 'getState': {
        const screen = await this.call('get_screen_info')
        return show({ screen, frontmost: await this.call('get_frontmost_app') })
      }
      case 'listApps': return show((await this.call('list_apps', { type: a ?? 'all' })).apps)
      case 'listRunningApps': return show((await this.call('list_running_apps')).apps)
      case 'listWindows': return show([await this.call('get_frontmost_app')])
      case 'getApp': {
        const front = await this.call('get_frontmost_app')
        check(front.bundleId, 'No foreground bundleId')
        if (a !== undefined && a !== null) assertFront(typeof a === 'string' ? a : a.bundleId, front)
        return show(front)
      }
      case 'launch_app': {
        const bundle_id = typeof a === 'string' ? a : a?.bundle_id ?? a?.bundleId
        check(typeof bundle_id === 'string' && bundle_id, 'Expected a bundle ID')
        return show(await this.call('launch_app', { bundle_id }))
      }
      case 'openURL': {
        check(typeof a === 'string' && /^https?:\/\//i.test(a), 'Expected HTTP(S) URL')
        return show(await this.call('open_url', { url: a }))
      }
      case 'getAXState':
      case 'getAXStateAndScreenshot':
        return this.observe(app, a ?? {}, op === 'getAXStateAndScreenshot', emit)
    }

    if (op === 'getScreenshot') {
      assertFront(app, await this.call('get_frontmost_app'))
      const block = await this.call('screenshot')
      emit(image(block.data, block.mimeType))
      return { mimeType: block.mimeType }
    }
    const screen = await this.call('get_screen_info')
    check(screen.device_state?.ready === true, 'iPhone not ready. Check lock state and screen.')
    if (op !== 'click' || !Number.isInteger(a)) assertFront(app, await this.call('get_frontmost_app'))
    switch (op) {
      case 'click': {
        const { clickCount = 1, mouseButton = 'left' } = b ?? {}
        check(['right', 'left'].includes(mouseButton) && [1, 2].includes(clickCount)
          && !(mouseButton === 'right' && clickCount === 2), 'Unsupported click options')
        const pos = point(Number.isInteger(a) ? await this.target(app, a) : a, screen)
        const tool = mouseButton === 'right' ? 'long_press' : clickCount === 2 ? 'double_tap' : 'tap_screen'
        return show(await this.call(tool, pos))
      }
      case 'drag':
      case 'scroll': {
        const { x: fromX, y: fromY } = point(a, screen)
        let end
        if (op === 'drag') end = point(b, screen)
        else {
          const steps = c ?? 1
          check(Number.isFinite(steps) && steps > 0, 'Expected positive scroll amount')
          const direction = new Map([['down', [0,-1]], ['up', [0,1]], ['left', [1,0]], ['right', [-1,0]]]).get(b)
          check(direction, 'Unknown scroll direction')
          const clamp = (n, max) => Math.min(max - 1, Math.max(0, n))
          end = { x: clamp(fromX + direction[0] * 80 * steps, screen.width),
            y: clamp(fromY + direction[1] * 80 * steps, screen.height) }
          check(end.x !== fromX || end.y !== fromY, 'Move scroll origin away from edge')
        }
        return show(await this.call(op === 'drag' ? 'drag_and_drop' : 'swipe_screen',
          { fromX, fromY, toX: end.x, toY: end.y }))
      }
      case 'pressKey': {
        const name = String(a).toLowerCase()
        if (name === 'home') return show(await this.call('press_home'))
        const key = name === 'return' ? 'enter' : name
        check(['enter','tab','delete','backspace','space','up','down','left','right'].includes(key),
          'Unsupported iOS key')
        return show(await this.call('press_key', { key }))
      }
      case 'typeText':
      case 'typeCharacters': {
        check(typeof a === 'string', 'Expected text')
        if (op === 'typeText') {
          try { return show(await this.call('input_text', { text: a })) }
          catch (err) {
            if (!err.inputFailed) throw err
            assertFront(app, await this.call('get_frontmost_app'))
          }
        }
        return show(await this.call('type_text', { text: a }))
      }
      default: throw new Error('Unsupported iPhone operation')
    }
  }
}
