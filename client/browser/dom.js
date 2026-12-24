// Bundled function body executed only in the main frame's client content world.
// "request" is a structured WebKit argument. Never compile a locator or text.
const { op, target, text } = request
const fail = error => ({ error })
const state = globalThis.__pilot ??= {
  epoch: Date.now().toString(36) + Math.random().toString(36).slice(2),
  next: 1, ids: new WeakMap(), nodes: new Map()
}
function label(el) {
  return (el.getAttribute('aria-label') || el.labels?.[0]?.innerText ||
    el.getAttribute('placeholder') || el.innerText || el.getAttribute('alt') || '').trim().slice(0, 180)
}
function describe(el) {
  if (!state.ids.has(el)) state.ids.set(el, state.epoch + '-' + state.next++)
  const id = state.ids.get(el)
  const name = label(el)
  state.nodes.set(id, { el, name })
  const {x,y,width,height} = el.getBoundingClientRect()
  return { id, tag:el.localName, role:el.getAttribute('role'), name,
    disabled:el.matches(':disabled'), rect:{x,y,width,height} }
}
const visible = el => el.getClientRects().length && getComputedStyle(el).visibility === 'visible'
if (op === 'snapshot') {
  state.nodes.clear()
  const elements = []
  for (const el of document.querySelectorAll('a[href],button,input,textarea,select,summary,[role],[tabindex],[contenteditable],h1,h2,h3')) {
    if (visible(el)) elements.push(describe(el))
    if (elements.length === 200) break
  }
  return { title:document.title, url:location.href, text:document.body?.innerText.slice(0,12000) || '', elements }
}
const isInput = el => el.matches('textarea,input:not([type]),input:is([type=text],[type=search],[type=email],[type=tel],[type=url],[type=number])')
function editable(el) {
  return (isInput(el) || el.isContentEditable) && !el.readOnly &&
    !el.matches(':disabled,[aria-disabled="true"],[aria-readonly="true"]')
}
const valueOf = el => isInput(el) ? el.value : el.innerText
// Resolve once before the tap. A new document or replacement node invalidates
// the pending edit, even if the new input matches the same CSS selector.
if (op === 'replaceSelection' || op === 'verifyEdit' || op === 'verifyPrefix') {
  const edit = state.edit
  if (!edit || !request.editID || edit.id !== request.editID || !edit.el.isConnected)
    return fail('Edit target changed. Refresh the page snapshot.')
  const el = edit.el
  if (op === 'verifyEdit') {
    delete state.edit
    return valueOf(el) === text ? {updated:true} : fail('Value did not persist. Inspect the field before retrying.')
  }
  if (!editable(el) || !visible(el) || el !== document.activeElement || !document.hasFocus())
    return fail('Original field did not receive focus')
  if (op === 'verifyPrefix') {
    if (!edit.characters || valueOf(el) !== text ||
        (el.selectionStart != null && (el.selectionStart !== text.length || el.selectionEnd !== text.length)))
      return fail('Field or caret changed during typing. Check the partial value.')
    return {readyForInput:true}
  }
  if (edit.characters !== (request.mode === 'characters')) return fail('Edit mode changed')
  const previous = valueOf(el)
  if (previous === text) return {updated:true}
  if (previous.length) {
    if (isInput(el)) {
      el.select()
      if (el.selectionStart !== 0 || el.selectionEnd !== previous.length)
        return fail('Cannot verify full selection in this control')
    } else {
      const selection = getSelection()
      selection.selectAllChildren(el)
      if (selection.toString() !== previous) return fail('Cannot verify editable selection')
    }
  }
  if (document.activeElement !== el || valueOf(el) !== previous)
    return fail('Field changed during selection')
  return {readyForInput:true}
}
let matches
if (target?.local) {
  const scale = visualViewport.width / target.viewport
  const [x,y,w,h] = target.local.map(n => n * scale)
  const cx = x + w/2 + visualViewport.offsetLeft
  const cy = y + h/2 + visualViewport.offsetTop
  const el = document.elementFromPoint(cx,cy)
  const r = el?.getBoundingClientRect()
  if (!r || Math.abs(r.width-w) > 4 || Math.abs(r.height-h) > 4 ||
      Math.abs(r.x+r.width/2-cx) > 4 || Math.abs(r.y+r.height/2-cy) > 4)
    return fail('AX and DOM rectangles differ. Use a DOM locator.')
  if (target.label && ![label(el),el.value,el.placeholder,el.innerText].includes(target.label))
    return fail('AX and DOM labels differ. Use a DOM locator.')
  matches = [el]
} else if (target?.id) {
  const row = state.nodes.get(target.id)
  if (!row?.el.isConnected || row.name !== label(row.el)) return fail('Stale element. Refresh the DOM snapshot.')
  matches = [row.el]
} else if (typeof target?.css === 'string' && target.css) {
  matches = document.querySelectorAll(target.css)
} else return fail('Expected a CSS selector or snapshot ID')
if (op === 'count') return { count:matches.length }
if (matches.length !== 1) return fail('Expected one element, found ' + matches.length)
const el = matches[0]
if (op === 'text') return { text:(el.innerText ?? el.textContent ?? '').slice(0,32000) }
if (!visible(el) || el.matches(':disabled,[aria-disabled="true"]')) return fail('Element hidden or disabled')
const input = isInput(el)
if (op === 'tapTarget' || op === 'editTarget') {
  if (op === 'editTarget') {
    if (!editable(el) || typeof text !== 'string') return fail('Expected an editable text control')
    if (el.localName === 'input' && /[\r\n]/.test(text)) return fail('Single-line input cannot accept newlines')
    const characters = request.mode === 'characters'
    if (characters && (!isInput(el) || el.type === 'number'))
      return fail('Character entry requires a text input or textarea')
    state.edit = {id:request.editID, el, characters}
    if (document.activeElement === el && document.hasFocus()) return {focused:true}
  }
  // Coordinates are in layout CSS pixels until converted to viewport fractions.
  const vp = visualViewport
  const bounds = () => {
    const r = el.getBoundingClientRect()
    const x = r.x + r.width / 2 - vp.offsetLeft
    const y = r.y + r.height / 2 - vp.offsetTop
    return {x,y,width:r.width,height:r.height}
  }
  const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
  const initial = bounds()
  if (initial.x < 1 || initial.x >= vp.width-1 || initial.y < 1 || initial.y >= vp.height-1)
    el.scrollIntoView({block:'center', inline:'nearest', behavior:'instant'})
  await frame()
  const before = bounds()
  await frame()
  const after = bounds()
  if (!el.isConnected || !visible(el) || el.matches(':disabled,[aria-disabled="true"]') ||
      Object.keys(after).some(k => Math.abs(after[k] - before[k]) > 0.5))
    return fail('Target moved or disappeared')
  const {x,y} = after
  if (x < 0 || x >= vp.width || y < 0 || y >= vp.height) return fail('Target outside visible viewport')
  const hit = document.elementFromPoint(x + vp.offsetLeft,y + vp.offsetTop)
  if (!hit || !el.contains(hit)) return fail('Target covered by another element')
  const child = hit.closest('a,button,input,textarea,select,[role=button]')
  if (child && child !== el && el.contains(child))
    return fail('A different control would receive this tap')
  return {horizontal:x/vp.width, vertical:y/vp.width}
}
if (typeof text !== 'string') return fail('Expected text')
if (op !== 'selectText' || !text || el.matches('input[type=password]')) return fail('Invalid text selection')
const value = input ? el.value : el.textContent
const start = value.indexOf(text)
if (start < 0 || value.lastIndexOf(text) !== start) return fail('Select a unique, existing substring')
const end = start + text.length
el.focus()
if (input) {
  if (el.selectionStart === null) return fail('This input does not support text selection')
  el.setSelectionRange(start,end)
  if (el.selectionStart !== start || el.selectionEnd !== end) return fail('Selection failed')
} else {
  const walker = document.createTreeWalker(el,NodeFilter.SHOW_TEXT)
  const range = new Range()
  let offset = 0
  for (let n; (n = walker.nextNode());) {
    const next = offset + n.length
    if (start >= offset && start < next) range.setStart(n,start-offset)
    if (end > offset && end <= next) { range.setEnd(n,end-offset); break }
    offset = next
  }
  const selection = getSelection()
  selection.removeAllRanges()
  selection.addRange(range)
  if (selection.toString() !== text) return fail('Selection failed')
}
return { start,end }
