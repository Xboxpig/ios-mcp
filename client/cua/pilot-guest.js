// Executed in the same QuickJS context as cua.
{
  const send = (...args) => request('pilot', null, args)
  const browser = name => {
    if (name && name !== 'pilot') throw new Error('Use browser "pilot"')
  }
  function bind(info) {
    const id = info.id
    const call = (op, ...args) => send(op, id, ...args)
    const locator = target => ({
      count: () => call('count', target),
      click: () => call('click', target),
      innerText: () => call('text', target),
      fill: (text, {mode='bulk'} = {}) => call('setValue', target, text, mode),
      selectText: text => call('selectText', target, text)
    })
    return {
      id,
      info: () => call('info'),
      goto: url => call('goto', url),
      back: () => call('back'),
      forward: () => call('forward'),
      reload: ({scroll='top'} = {}) => call('reload', scroll),
      close: () => call('close'),
      getScreenshot: () => call('screenshot'),
      getDOMSnapshot: () => call('snapshot'),
      getAXState: () => call('snapshot'),
      getAXStateAndScreenshot: () => call('combined'),
      locator: css => locator({css}),
      click: id => locator({id}).click(),
      setValue: (id, value, options) => locator({id}).fill(value, options),
      selectText: (id, text) => locator({id}).selectText(text),
    }
  }
  cua.listBrowsers = () => send('browsers')
  cua.listTabs = (options = {}) => {
    browser(typeof options === 'string' ? options : options.browser)
    return send('tabs')
  }
  cua.createBrowserTab = async (name, url = 'about:blank', options = {}) => {
    browser(name)
    if (options.visible === false) throw new Error('Pilot tabs require foreground access')
    return bind(await send('new', null, url))
  }
  cua.getTab = async (id, options = {}) => {
    browser(options.browser)
    return bind(await send('activate', id))
  }
}
