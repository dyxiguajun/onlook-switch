<p align="center">
  <img src="Artwork/AppIcon.png" width="84" alt="Onlook 账号切换图标">
</p>

<h1 align="center">Onlook 账号切换</h1>

<p align="center">在 Mac 上为 Onlook 单独选择 Codex 实例、本机 API 池或 Responses 供应商。</p>

<p align="center">
  <a href="Package.swift"><img src="https://img.shields.io/badge/Swift%206-BC4021?style=flat&amp;logo=swift&amp;logoColor=white" alt="Swift 6"></a>
  <a href="Sources/OnlookSwitchApp/OnlookSwitchApp.swift"><img src="https://img.shields.io/badge/SwiftUI-265C97?style=flat&amp;logo=swift&amp;logoColor=white" alt="SwiftUI"></a>
  <a href="Sources/OnlookSwitchCore/WorkspaceOnlook.swift"><img src="https://img.shields.io/badge/AppKit-34475D?style=flat&amp;logo=apple&amp;logoColor=white" alt="AppKit"></a>
  <a href="Sources/OnlookSwitchApp/Info.plist"><img src="https://img.shields.io/badge/macOS-262B34?style=flat&amp;logo=apple&amp;logoColor=white" alt="macOS"></a>
</p>

<p align="center">
  <a href="#下载">下载安装</a> ·
  <a href="#api-供应商">配置供应商</a> ·
  <a href="#使用">使用方法</a> ·
  <a href="#构建和验证">构建和验证</a> ·
  <a href="#技术栈与源码">技术栈与源码</a>
</p>

切换时，工具先请求 Onlook 正常退出，重开时才为 Onlook 指定所选实例的 `CODEX_HOME`。默认 Codex 账号和其他应用保持原样。

## 下载

[GitHub Releases](https://github.com/dyxiguajun/onlook-switch/releases/latest) · [旧版预览站](https://dev.dyxiguajun.dpdns.org/onlook-switch/)（私有预览，需要 Cloudflare Access）。当前安装包适用于 macOS 14 或更新版本的 Apple Silicon Mac。

安装任选一种：打开 DMG，把左侧应用拖到右侧 Applications；或双击 PKG，按提示安装到 `/Applications`（需要管理员权限）；也可使用 ZIP。应用采用临时签名，安装包未使用 Developer ID 签名、未公证，系统可能阻止打开。请先核对发布页 SHA256SUMS.txt。升级前请退出切换工具。

## API 供应商

1. 点右上角「API 供应商」。使用 Cockpit 时先启用本机原生服务，填入面板显示的真实根地址和池密钥；`http://127.0.0.1:55546/v1` 仅是示例。账户池、路由和限额由 Cockpit 负责，服务必须运行。选择「自定义供应商」则不需要 Cockpit，远端仅允许 HTTPS。
2. 确认地址后再输入 API Key。「获取模型」调用根地址下的 `GET /models`，显示服务声明的能力；也可以直接填写模型 ID。不探测计费能力。需要 OpenAI Responses 的 `POST /responses`、SSE 和工具调用。仅 Chat Completions 或 Anthropic Messages 的服务要先通过兼容网关转换。没有协议伪装或自动降级。
3. 点「保存连接」，在上方选「使用」并确认重开。回到 Onlook 的 ChatGPT/Codex 项目，新建对话，检查模型后发送简短测试。旧项目可能记住旧模型，登录 shell 也可能覆盖 CODEX_HOME。一次保存对应一个独立目录和一个模型。返回普通账号时从主列表切换。不要在 API 专用目录中另行登录个人 ChatGPT 账号。
4. 密钥按 Codex 文件认证格式**明文**保存于 `~/Library/Application Support/OnlookSwitch/Providers/<UUID>/auth.json`，目录 0700、文件 0600，未使用钥匙串。仅使用可信供应商和范围受限的 Key；同一用户下的程序可读取文件。模型、项目上下文和工具输出可能发送到该地址并计费。自定义服务没有通用订阅额度查询。停用请退出 Onlook，移除对应连接并清空废纸篓；需要时在服务端吊销密钥。

验证：`swift build -c release && python3 scripts/check-provider.py` 使用 Onlook 2.2.5 在 Apple Silicon 上下载的签名 Codex 0.171.0、临时目录、模拟 Key 与本机测试端点。覆盖生成配置、API Key 识别、模型列表、含动态工具的线程及 SSE 回包。未在实际 Onlook 项目内操作，也未执行真实工具。Windows 暂无构建。

## 使用

1. 确认 Onlook 已安装。如果正在运行，请先等当前 Agent 完成任务，只保留一个 Onlook 应用实例。打开「Onlook 账号切换.app」。
2. 选择 Cockpit 里的实例名，点击「切换并重开 Onlook」。
3. 回到原项目，确认 Onlook 的 Codex 已连接。连接仍以 Onlook 实际显示为准。

列表来自 Cockpit 的 Codex 多开管理，包含默认实例。行内的额度条和时间来自本机最后一次保存的缓存。刷新列表或切回窗口会重读缓存和 Onlook 后端状态。要增加实例，先在 Cockpit 中创建独立目录、直接绑定账号并启动一次，之后可以退出 Cockpit。

**查询实时额度。** 选中可用实例，点击「查询登录与实时额度」。结果显示在单独的面板中，列表仍保留原缓存和记录时间。只有点查询或重新查询才发起请求；Cockpit 和 Onlook 均可关闭。短周期和长周期分别显示客户端报告的 5 小时与 7 天剩余百分比。未登录、认证方式不适用、缺少窗口或查询失败时，面板显示可用信息和提示。

实时查询只使用 `/Applications/ChatGPT.app` 内通过签名验证的官方 Codex CLI，不会改用 `PATH` 中的 `codex`。客户端使用所选实例的 `CODEX_HOME`，按该目录的认证、提供方及代理配置工作，可能联网或更新自己的缓存。[0.177.1 的验证记录](PERFORMANCE.md)仅覆盖隔离目录中的未登录响应，不代表真实账号的联网查询已通过验收。

**查看 Onlook 后端。** 打开工具或点刷新，标题下会显示本机此刻可观测到的 Codex、Claude 或多个后端。若单个 Codex 后端持有可唯一匹配的实例状态数据库，列表会在对应行显示「Codex 后端目录」。多个项目、权限不足、进程退出或缺少文件证据时，目录可能显示未确认。后端进程也可能正在登录、验证或空闲。要看该目录当前的登录，请选中它并点查询；正在交互的项目及 Claude 登录仍以 Onlook 内显示为准。「上次启动」仅记录工具最近一次成功打开的实例。

Onlook 仍打开同一个应用数据目录，因此会重新载入已有项目和画布。Onlook 管理的开发服务器会随 Onlook 退出，独立终端运行的进程可继续服务。旧聊天记录保存在 Onlook 中，跨不同 Codex 实例时模型可能会开始一个新会话。

## 技术栈与源码

| 功能 | 实现 |
| --- | --- |
| 窗口与选项 | [SwiftUI 窗口](Sources/OnlookSwitchApp/OnlookSwitchApp.swift) 展示实例，[供应商面板](Sources/OnlookSwitchApp/ProviderView.swift) 管理 API 选项。 |
| 实例来源 | [实例目录](Sources/OnlookSwitchCore/InstanceCatalog.swift) 读取本机配置，[Cockpit 存储模块](Sources/OnlookSwitchCore/CockpitStore.swift) 读取额度缓存。 |
| 退出与重开 | [重启流程](Sources/OnlookSwitchCore/OnlookRestart.swift) 协调应用退出与再次启动。 |

## 构建和验证

源码版本为 [0.5.1](Sources/OnlookSwitchApp/Info.plist)。在 macOS 14 或更新版本上使用 [Swift 6.0 或更新版本](Package.swift)，从仓库根目录运行：

```sh
swift run OnlookSwitchChecks
./scripts/check-launch.sh
swift run -c release OnlookSwitchChecks --benchmark
./scripts/package.sh
# 同时制作并验证 DMG、PKG 与 ZIP（Python 依赖仅用于 Finder 布局）
python3 -m venv .build/dmg-env
.build/dmg-env/bin/pip install ds-store==1.3.2
.build/dmg-env/bin/python scripts/installers.py
```

安装了上述官方 CLI 的 Mac 还可单独运行 `swift run -c release OnlookSwitchChecks --check-bundled-codex`。该检查创建临时空目录并配置文件凭据存储，验证签名、目录握手和未登录响应。性能基线、测试口径与瓶颈见 [性能记录](PERFORMANCE.md)。

验证使用隔离的 Cockpit 实例清单及 macOS 替身应用，覆盖选中目录、正常退出、退出超时、重复运行及启动期间的状态变化。`./scripts/package.sh` 默认在 `dist/` 生成 `.app` 和 ZIP。运行 `scripts/installers.py` 后，DMG、PKG、ZIP 与 `SHA256SUMS.txt` 会放在 `dist/<版本号>/`，当前源码对应 `dist/0.5.1/`。发布页的应用面向 Apple Silicon，使用本地临时签名。

## 许可

本工具的自有源码采用 [MIT + NO CLAUDE (MITNC-1.0)](LICENSE)。Onlook、Cockpit 和 Codex 等外部软件不在本许可范围内。
