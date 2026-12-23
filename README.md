# Onlook 账号切换

在 Mac 上为 Onlook 选择一个 Cockpit 已绑定的 Codex 实例。工具使用 macOS 的正常退出流程，并只在重开 Onlook 时给它指定所选实例的 `CODEX_HOME`。选择一个实例不会改写默认 Codex 账号或切换其他应用。

## 下载

[Mac 安装包](https://dev.dyxiguajun.dpdns.org/onlook-switch/)（私有预览，需要 Cloudflare Access）。当前安装包适用于 macOS 14 或更新版本的 Apple Silicon Mac。

## 使用

1. 打开「Onlook 账号切换.app」。
2. 选择 Cockpit 里的实例名，点击「切换并重开 Onlook」。
3. 回到原项目，确认 Onlook 的 Codex 已连接。连接仍以 Onlook 实际显示为准。

列表来自 Cockpit 的 Codex 多开管理，包含默认实例。行内的额度条和时间来自本机最后一次保存的缓存。刷新列表或切回窗口会重读缓存和 Onlook 后端状态。要增加实例，先在 Cockpit 中创建独立目录、直接绑定账号并启动一次，之后可以退出 Cockpit。

**查询实时额度。** 选中可用实例，点击「查询登录与实时额度」。查询使用所选目录的 `CODEX_HOME`，由本机签名的官方 Codex 客户端读取自己的认证状态并查询额度；Cockpit 和 Onlook 均可关闭。查询结果在单独的窗口中显示，列表仍保留原缓存和记录时间。只有点查询或重新查询才发起请求。未登录、认证方式不适用、上游缺少窗口或查询失败时，窗口显示可用信息和原因。需安装带受支持 Codex CLI 的 ChatGPT 桌面版（已验证 `/Applications/ChatGPT.app` 中的 0.177.1）。客户端按所选目录的认证、提供方及代理配置工作，可能正常联网或更新自己的缓存。短周期和长周期分别取客户端报告的 5 小时与 7 天窗口，各自显示剩余百分比。

**查看 Onlook 后端。** 打开工具或点刷新，标题下会显示本机此刻可观测到的 Codex、Claude 或多个后端。若单个 Codex 后端持有可唯一匹配的实例状态数据库，列表会在对应行显示「Codex 后端目录」。多个项目、权限不足、进程退出或缺少文件证据时，目录可能显示未确认。后端进程也可能正在登录、验证或空闲。要看该目录当前的登录，请选中它并点查询；正在交互的项目及 Claude 登录仍以 Onlook 内显示为准。「上次启动」仅记录工具最近一次成功打开的实例。

Onlook 仍打开同一个应用数据目录，因此会重新载入已有项目和画布。先等当前 Agent 停下来，再执行切换。Onlook 管理的开发服务器会随 Onlook 退出，独立终端运行的进程可继续服务。旧聊天记录保存在 Onlook 中，跨不同 Codex 实例时模型可能会开始一个新会话。

## 构建和验证

```sh
swift run OnlookSwitchChecks
./scripts/check-launch.sh
swift run -c release OnlookSwitchChecks --benchmark
./scripts/package.sh
```

安装了上述官方 CLI 的 Mac 还可单独运行 `swift run -c release OnlookSwitchChecks --check-bundled-codex`。该检查创建临时空目录并配置文件凭据存储，验证签名、目录握手和未登录响应。性能基线、测试口径与瓶颈见 [性能记录](PERFORMANCE.md)。

验证使用隔离的 Cockpit 实例清单及 macOS 替身应用，覆盖选中目录、正常退出、退出超时、重复运行及启动期间的状态变化。发布包在 `dist`，仅含 Mac 应用。当前包针对 Apple Silicon 构建，使用本地临时签名。

## 许可

本工具的自有源码采用 [MIT + NO CLAUDE (MITNC-1.0)](LICENSE)。Onlook、Cockpit 和 Codex 等外部软件不在本许可范围内。
