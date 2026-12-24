# iOS MCP 1.2.8+local1

本地版基于 62c4464f，已安装的二进制面向本次测试的 arm64e、iOS 16.6、Dopamine rootless 设备。不要把这个 DEB 当作通用发行包。原有命令行辅助程序和 Paddle 模型沿用同版上游 DEB。

## 连接

Codex 可通过 [Computer Use 风格的 JS 客户端](client/cua/README.md) 使用持久化会话、AX 编号、增量更新和截图，也可以直接以 stdio 启动 client/ssh_stdio.py。两种方式都由此 Python 脚本转发 JSON-RPC。Objective-C 服务保留 HTTP 消息格式，只监听设备内的 Unix 域套接字。端口配置现在用作套接字名后缀，默认 8090。设置页更改编号后客户端 --port 也要更新。

```sh
python3 client/ssh_stdio.py --host PHONE_IP --identity KEY_FILE --known-hosts HOSTS_FILE
python3 tests/ssh_native_smoke.py --host PHONE_IP --identity KEY_FILE --known-hosts HOSTS_FILE
```

客户端用预先核对的 SSH 主机密钥，只尝试公钥认证。设备 sshd 复用已有 root authorized_keys，工具数据走标准输入。手机服务用 getpeereid 检查对端 uid 为 0，拒绝普通用户。任何已有手机 root 权限的进程也能访问。未修改 sshd 全局登录策略，不提供每把密钥的独立权限。仅在信任本机用户时配置 root 私钥。旧的 LAN HTTP 地址和直接通过浏览器上传的方式不再可用。

## 锁屏

get_unlock_state 只读取状态。unlock_iphone 接受 timeout_seconds（1 至 50，默认 35），已解锁时不触发按键。需要认证时唤醒一次并等待机主在手机上操作。仅 ready=true 表示可以继续。超时后重新读取状态，不自动反复唤醒。不接受锁屏密码，不取消锁屏触控保护。

## OCR

默认 PaddleOCR 保持中英文识别。Vision 通过独立的 mcp-vision-worker 处理，输入图像通过有大小限制的 socketpair 传输，不写入磁盘。两种引擎分别串行执行，子进程退出后下一次重新启动。Vision 英文快速模式可传 {"engine":"vision","languages":["en-US"],"fast":true}。本机 Vision 精确模型报 CRImageReaderErrorDomain -5，中文请使用默认引擎。显式调用某个引擎失败时不会自动换引擎。

## 回退

通过独立 SSH 连接安装先前保存的上游 1.2.8 DEB 并重载 SpringBoard。回退会恢复原版的局域网 HTTP 监听，还需把客户端配置改回旧地址。请评估网络环境后再决定是否回退。
