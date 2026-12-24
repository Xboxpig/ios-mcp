# Pilot · iPhone Web 自动化浏览器

Pilot 0.3 (6) 面向这里的 iPhone 12、iOS 16.6 和 SSH 版 ios-mcp。独立 App 的 bundle ID 为 `com.local.PilotBrowser`。浏览器控制器改自 [KINWebBrowser 89ff0fc](https://github.com/dfmuir/KINWebBrowser/tree/89ff0fc3e96828c0fe600372dbf0e88b82c008a7)，保留 MIT 许可文件 LICENSE.KIN。使用系统 WKWebView，App 内的标签共享自己的 WebKit 网站数据，与 Safari 分开。

## 点击与填写

0.3 需要同时更新手机 App 和本机的 `client/cua/`，然后重新连接 MCP。既有 `click`、`fill`、`setValue` 调用保持不变。

网页定位使用主文档中的元素。Pilot 会核对目标在页面和原生视图中的位置，再交给 iOS 触控。填写时会确认原控件已获得焦点，通过 WebKit 当前的 iOS 文本编辑器替换选区，再回读值。网页的 change 事件可能要等到控件失焦才出现。页面脚本仍可自行产生事件。

如果目标被遮挡、坐标过期、选区不可验证或页面替换了输入框，操作会停止。请先查看截图和当前值，再决定下一步。快速变化的页面仍可能在定位和实际触控之间发生变化。单行输入框不能接收换行符。

## 刷新和逐字输入

`tab.reload()` 和工具栏刷新默认从页首加载。用 `await tab.reload({scroll:"restore"})` 保留页面原有的滚动恢复行为。页面自己的定位脚本、锚点和滚动设置仍可能影响最终位置。

`fill(text)` 和 `setValue(id,text)` 默认整段替换。测试需要响应按键的普通文本框或 textarea 时，可使用以下调用。

```js
await tab.locator("#sample").fill("Pilot", {mode:"characters"})
```

也可使用 `await tab.setValue(id, "Pilot", {mode:"characters"})`。两种方式都替换原有内容。逐字模式按 Unicode 字素簇调用 iPhone MCP 的系统键盘，逐次确认原控件、焦点和已写入内容。在能读取选区的控件中还会检查光标。通过键盘写入时，MCP 返回 `inputMethod: "ios-mcp.type_text"`。值已相同就跳过，清空使用原生删除操作。数字框和富文本请用整段模式。

逐字输入需要多次往返，适用于短文本。默认 JS 超时为 30 秒，可根据长度设置 `timeout_ms`，最高 120000。运行期间请保持前台和焦点稳定。控件自动格式化、焦点跳转或超时均可能留下部分内容，请检查后再试。按键和写入结果由 WebKit 与输入法决定。

## 真机快速验证

将以下代码作为 `iphone.js` 的 `code`。创建标签时客户端会按需打开 Pilot。首次联网如出现系统确认框，先处理提示，再用 `cua.listTabs()` 重新观察。省略 URL 会打开内置测试页。

```js
let tab = await cua.createBrowserTab("pilot")
await tab.locator("#sample").fill("你好，Pilot 👋")
await tab.locator("#sample").selectText("Pilot")
await tab.locator("#apply").click()
await tab.locator("#result").innerText()
```

预期最后读回「你好，Pilot 👋」。每一步会自动输出结果。整个代码块可拆开运行。使用真实网站时先观察快照，再决定操作。

```js
let web = await cua.createBrowserTab("pilot", "https://example.com")
await web.getDOMSnapshot()
await web.getScreenshot()
```

```js
await cua.listTabs()
let current = await cua.getTab(web.id)
await current.reload()
await current.close()
```

## 控制方法

| 调用 | 作用 |
| --- | --- |
| `cua.listBrowsers()` | 列出已集成的浏览器适配器 |
| `cua.listTabs()`，`cua.getTab()`，`cua.getTab(id)` | 列出 Pilot 标签，绑定当前标签，切换并绑定指定标签 |
| `tab.info()`，`tab.goto(url)`，`tab.back()`，`tab.forward()`，`tab.reload()`，`tab.close()` | 读取标签信息，导航和关闭 |
| `tab.getDOMSnapshot()`，`tab.getAXState()` | 同一份 DOM 摘要，包括文本和最多 200 个可见控件与标题。元素矩形单位为 CSS 像素 |
| `tab.getAXStateAndScreenshot()` | DOM 摘要及整机截图，先后采集，动态页面可能变化 |
| `tab.locator(css)` | 支持 `count()`、`innerText()`、`click()`、`fill(text)`、`selectText(text)`，除计数外均需唯一匹配 |
| `tab.click(id)`，`tab.setValue(id,text)`，`tab.selectText(id,text)` | 使用 DOM 快照的字符串 ID。页面重载后重新读取 |
| `app.setValue(axId,text)`，`app.selectText(axId,text)` | 使用 Pilot 的原生数字 AX 编号。支持地址栏和位置、文字可核对的网页控件 |

用手机原生 AX 编号操作 Pilot 地址栏时，修改后需要重新读取状态。下例适用于新标签页，只填写网址和选择部分文字。

```js
let app = await cua.getApp("com.local.PilotBrowser")
let ax = await app.getAXState()
let bar = ax.elements.find(e => e.text === "输入网址")
if (bar) {
  await app.setValue(bar.id, "https://example.com")
  ax = await app.getAXState()
  let edited = ax.elements.find(e => e.text === "https://example.com")
  if (edited) await app.selectText(edited.id, "example")
}
```

## 运行边界

- 手机必须处于解锁状态。Pilot 仅处理前台活动标签，最多打开 12 个，关闭最后一页会建立新的起始页。App 进程退出后不恢复标签。
- 只支持主文档中的 CSS 查询。暂不进入 iframe 和 Shadow DOM。没有通用页面脚本执行接口。网页自定义事件、受信任点击要求和动态渲染可能影响操作结果。必要时用 `app.getScreenshot()` 和 `app.click([x,y])` 核对。
- 文本选择要求子串唯一，返回 UTF-16 起止偏移量。密码框不支持写值和选区。网页多行富文本的写值会替换原有子节点。地址栏写值不会自动导航。
- 应用通过自身 Library/Caches 中的两个 JSON 文件交换请求和结果。客户端经现有 SSH MCP 读写，App 在前台每 100 毫秒检查一次，退出前台时清空。请求 8 秒后过期，设备和本机时间需基本同步。请只连接一个控制客户端，多个客户端可能争用同一个请求文件。超时后先检查页面状态再重试。
- Pilot 独立于 Safari。其他 App 的原生 AX 直接写值和选区没有接入。

## 编译和部署

在本次真机的 iOS 编译环境中，从这个目录运行 `sh build.sh`。需要 clang、iPhoneOS SDK、ldid、zip。默认 SDK 在 `/var/jb/usr/share/SDKs/iPhoneOS.sdk`，可用 `SDKROOT` 指定。输出为 `build/Pilot.ipa`。该包用于现有本地签名安装环境，未做 App Store 发行签名。

主机按 `client/cua/README.md` 安装 JS 客户端。保留 `client/ssh_stdio.py`、`client/cua/` 的相对位置，包含 `pilot.mjs` 和 `pilot-guest.js`。客户端测试可从源码根目录运行 `npm test --prefix client/cua`。
