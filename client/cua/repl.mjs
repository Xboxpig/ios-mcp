import { readFileSync } from 'node:fs'
import { Pilot } from './pilot.mjs'
import { parse } from 'acorn'
import variant from '@jitl/quickjs-wasmfile-release-sync'
import { newQuickJSWASMModuleFromVariant } from 'quickjs-emscripten-core'
import { Device } from './device.mjs'

const pilotGuest = readFileSync(new URL('./pilot-guest.js', import.meta.url), 'utf8')
const engine = await newQuickJSWASMModuleFromVariant(variant)
const bootstrap = `
  const request = async (op, app, args) => {
    const reply = JSON.parse(await bridge(JSON.stringify([op, app, args])))
    if (reply.error) throw new Error(reply.error)
    return reply.value
  }
  const method = (name, app) => (...args) => request(name, app, args)
  const cua = {
    computer: { launch_app: method('launch_app') },
    async getApp(...args) {
      const front = await request('getApp', null, args)
      for (const op of ['click','drag','scroll','typeText','typeCharacters','pressKey',
                        'getAXState','getScreenshot','getAXStateAndScreenshot']) {
        front[op] = method(op, front.bundleId)
      }
      if (front.bundleId === 'com.local.PilotBrowser') {
        front.setValue = method('setValue', front.bundleId)
        front.selectText = method('selectText', front.bundleId)
      }
      return front
    }
  }
  for (const name of ['getState','listApps','listRunningApps','listWindows','openURL'])
    cua[name] = method(name)
  const nodeRepl = { write: method('write') }
  const console = { log: (...args) => nodeRepl.write(args.length === 1 ? args[0] : args) }
`

// Rebind simple top-level declarations to the session global. Parse the whole
// cell first, including top-level await, before allowing any phone operation.
function cell(code) {
  const tree = parse(code, { ecmaVersion: 2023, allowAwaitOutsideFunction: true })
  for (const s of tree.body.reverse()) {
    if (s.type !== 'VariableDeclaration') continue
    const declarations = s.declarations.map(({ id, init }) => {
      if (id.type !== 'Identifier') throw new Error('Use simple top-level variable names')
      const rhs = init ? code.slice(init.start, init.end) : 'undefined'
      return 'globalThis.' + id.name + ' = (' + rhs + ');'
    })
    code = code.slice(0, s.start) + declarations.join('\n') + code.slice(s.end)
  }
  return '(async () => { "use strict";\n' + code + '\n})()'
}

export class Repl {
  constructor(call) {
    this.call = call
    this.reset()
  }

  reset() {
    this.vm?.dispose()
    this.device = new Device()
    this.pilot = new Pilot()
    const vm = this.vm = engine.newContext()
    vm.runtime.setMemoryLimit(32 * 1024 * 1024)
    vm.runtime.setMaxStackSize(512 * 1024)
    vm.runtime.setInterruptHandler(() => Date.now() > this.deadline)
    const fn = vm.newFunction('bridge', raw => {
      if (!raw || vm.typeof(raw) !== 'string' || ++this.count > 64)
        throw new Error('Invalid or excessive iPhone requests')
      const data = vm.getString(raw)
      if (data.length > 65536) throw new Error('Request too large')
      const deferred = vm.newPromise()
      this.queue.push({ data, deferred })
      return deferred.handle
    })
    vm.setProp(vm.global, 'bridge', fn)
    fn.dispose()
    this.deadline = Date.now() + 2000
    vm.unwrapResult(vm.evalCode(bootstrap + '\n' + pilotGuest)).dispose()
  }

  async execute({ code, timeout_ms = 30000 }, signal) {
    const vm = this.vm
    const content = []
    let size = 0
    const emit = (value, trustedImage = false) => {
      const block = trustedImage && value?.type === 'image' ? value :
        { type: 'text', text: typeof value === 'string' ? value : JSON.stringify(value) ?? 'undefined' }
      size += (block.data ?? block.text).length
      if (size > 4_000_000) throw new Error('Cell output too large')
      content.push(block)
    }
    this.queue = []
    this.count = 0
    let task
    try {
      if (typeof code !== 'string' || code.length > 65536 ||
          !Number.isInteger(timeout_ms) || timeout_ms < 1 || timeout_ms > 120000)
        throw new Error('Expected code and timeout_ms between 1 and 120000')
      const end = Date.now() + timeout_ms
      this.device.call = (name, params) => {
        signal?.throwIfAborted()
        if (Date.now() >= end) throw new Error('Cell timed out')
        return this.call(name, params, end - Date.now(), signal)
      }
      this.deadline = Math.min(end, Date.now() + 2000)
      task = vm.unwrapResult(vm.evalCode(cell(code), 'iphone.js', { type: 'global' }))
      while (true) {
        signal?.throwIfAborted()
        if (Date.now() > end) throw new Error('Cell timed out')
        const jobs = vm.unwrapResult(vm.runtime.executePendingJobs(1024))
        if (jobs === 1024) throw new Error('Too many promise jobs')
        if (!this.queue.length) break
        const [op, app, args] = JSON.parse(this.queue[0].data)
        const state = vm.getPromiseState(task)
        if (state.type !== 'pending') {
          vm.unwrapResult(state).dispose()
          if (op !== 'write') throw new Error('Await every iPhone operation')
        }
        const { deferred } = this.queue.shift()
        try {
          let value
          if (op === 'pilot') {
            value = await this.pilot.run(this.device.call, args, v => emit(v, true))
          } else if (op === 'setValue' || op === 'selectText') {
            if (app !== 'com.local.PilotBrowser') throw new Error('Pilot only')
            await this.device.target(app, args[0])
            const { rect, text } = this.device.nodes.get(args[0])
            value = await this.pilot.run(this.device.call, [op, null, { rect, label:text }, args[1]], emit, true)
          } else {
            value = await this.device.run(op, app, args,
              v => emit(v, op === 'getScreenshot' || op === 'getAXStateAndScreenshot'))
          }
          vm.newString(JSON.stringify({ value })).consume(h => deferred.resolve(h))
        } catch (err) {
          vm.newString(JSON.stringify({ error: String(err.message || err) })).consume(h => deferred.resolve(h))
        } finally {
          deferred.dispose()
        }
        this.deadline = Math.min(end, Date.now() + 2000)
      }
      const state = vm.getPromiseState(task)
      if (state.type === 'pending') throw new Error('Unresolved promise')
      vm.unwrapResult(state).dispose()
      if (!content.length) emit('OK')
      return { content }
    } catch (err) {
      content.push({ type: 'text', text: String(err.message || err) })
      return { content, isError: true }
    } finally {
      task?.dispose()
      for (const item of this.queue) item.deferred.dispose()
      if (this.queue.length || vm.runtime.hasPendingJob() || Date.now() > this.deadline || signal?.aborted) this.reset()
    }
  }
}
