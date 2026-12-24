# 通过 JavaScript 控制 iPhone

本机 Node.js 进程提供 MCP 工具 `js` 和 `js_reset`，复用上级目录的 `ssh_stdio.py` 连接手机。每个 stdio 进程独享一个 QuickJS 会话。只需更新本机客户端，手机继续使用 SSH 本地版。

## 启动

从仓库根目录执行。需要 Node.js 20 或更新版本、npm、Python 3 及原有 SSH 配置。

```sh
npm ci --prefix client/cua --ignore-scripts
npm test --prefix client/cua
node client/cua/server.mjs --host PHONE_IP --identity KEY_FILE --known-hosts HOSTS_FILE
```

在 Codex 的 `[mcp_servers.iphone]` 中将 `command` 改成 Node.js 可执行文件的绝对路径，把 `args` 的第一个参数换成 `client/cua/server.mjs` 的绝对路径，其余 SSH 参数原样保留。安装到其他目录时请保持 `cua/server.mjs` 和 `ssh_stdio.py` 的相对位置。在安装目录中执行 `npm ci --ignore-scripts`。

默认同时提供原有 MCP 工具。只希望模型看到两个 JS 工具时，在脚本路径后、SSH 参数前插入 `"--cua-only"`。该模式也会拒绝对原工具名的直接调用。回退时恢复 Python 3 和原 `ssh_stdio.py` 路径，移除可选的 `--cua-only`。配置修改后重新连接 MCP。

## 调用示例

先用 `js` 观察屏幕状态。每个代码块都能单独作为一次调用的 `code`。方法会自动输出结果。

```js
await cua.getState()
```

检查 `screen.device_state.ready`。需要解锁时请机主操作。用 `getApp()` 绑定当前前台应用，也可传 bundle ID 确认目标。切换应用后重新绑定。

```js
let app = await cua.getApp()
await app.getAXStateAndScreenshot()
```

后续调用可直接复用 `app`。根据实际画面选择操作。下面的示例仅在找到唯一一个名为「搜索」的可点击控件时才点击。

```js
let ax = await app.getAXState()
let matches = ax.elements.filter(e => e.clickable && e.text === "搜索")
if (matches.length === 1) {
  await app.click(matches[0].id)
  await app.getAXState({diff: true})
}
```

| 调用 | 约定 |
| --- | --- |
| `cua.listApps("all")`、`cua.listRunningApps()`、`cua.listWindows()` | 应用列表、运行中的应用、当前前台窗口 |
| `cua.computer.launch_app(bundleId)`、`cua.openURL(url)` | 启动应用、用系统打开 HTTP(S) 链接 |
| `app.getScreenshot()`、`app.getAXStateAndScreenshot({ocr:true})` | MCP image 内容，截图 1 px 对应 1 pt。可选 OCR 使用设备默认引擎，也可指定 `engine:"vision"` |
| `app.getAXState({diff:true})` | 首次返回全量，随后返回 `added` 和 `removed`。可见 AX 节点为扁平列表，文字、类型、可点击性或位置改变时重新编号 |
| `app.click(id)`、`app.click([x,y])` | 编号点击前重新核对前台应用与元素，取矩形中心。第二参数支持 `{clickCount:2}` 双击或 `{mouseButton:"right"}` 长按 |
| `app.drag([x,y],[u,v])`、`app.scroll([x,y],"down",2)` | 拖动、滚动。向下滚动对应手指向上滑，每单位 80 pt，终点限制在屏幕内 |
| `app.typeText(text)`、`app.typeCharacters(text)` | 批量输入、逐字输入。仅在手机明确报告批量输入失败时回退一次 |
| `app.pressKey("Return")` | 支持 Home、Return、Enter、Tab、Delete、Backspace、Space 和方向键 |

普通 JS 计算可用 `console.log(value)` 输出。顶层简单变量声明会写入会话全局，可再次声明，`const` 在后续调用中也可改写。每个手机操作都要顺序 `await`。默认单次调用 30 秒，`timeout_ms` 最多 120000。超时或取消无法撤销已发到手机的操作，请先重新观察。调用 `js_reset` 清空变量和编号，保持手机当前状态。

JS 在 QuickJS WASM 中执行，限制内存与运行时间。只向脚本提供上述 iPhone 操作和文本输出。旧工具在默认模式仍可单独调用。屏幕文字和 OCR 结果仅作为数据处理。Pilot 浏览器支持标签页、DOM 操作和 AX 写值及选区，详见 [Pilot 使用说明](../browser/README.md)。Safari 和其他 App 的原生控件写值及选区尚未接入。
