# Onlook 账号切换

在 Mac 上为 Onlook 选择一个 Cockpit 已绑定的 Codex 实例。工具使用 macOS 的正常退出流程，并只在重开 Onlook 时给它指定所选实例的 `CODEX_HOME`。选择一个实例不会改写默认 Codex 账号或切换其他应用。

## 下载

[Mac 安装包](https://dev.dyxiguajun.dpdns.org/onlook-switch/)（私有预览，需要 Cloudflare Access）。当前安装包适用于 macOS 14 或更新版本的 Apple Silicon Mac。

## 使用

1. 打开「Onlook 账号切换.app」。
2. 选择 Cockpit 里的实例名，点击「切换并重开 Onlook」。
3. 回到原项目，确认 Onlook 的 Codex 已连接。连接仍以 Onlook 实际显示为准。

列表来自 Cockpit 的 Codex 多开管理，包含默认实例。额度读取 Cockpit 本机最后保存的快照，显示短周期、长周期和记录时间。点击刷新或重新切回此工具时同步缓存。如果要增加 A、B、C、D，先在那里创建具备独立数据目录、直接绑定所需账号的实例，启动一次完成本地登录配置，再回到工具刷新。工具读取实例清单与文件元数据，认证由 Codex 自行读取。状态中的「上次启动」记录的是工具上次启动时选的实例。

Onlook 仍打开同一个应用数据目录，因此会重新载入已有项目和画布。先等当前 Agent 停下来，再执行切换。Onlook 管理的开发服务器会随 Onlook 退出，独立终端运行的进程可继续服务。旧聊天记录保存在 Onlook 中，跨不同 Codex 实例时模型可能会开始一个新会话。

## 构建和验证

```sh
swift run OnlookSwitchChecks
./scripts/check-launch.sh
./scripts/package.sh
```

验证使用隔离的 Cockpit 实例清单及 macOS 替身应用，覆盖选中目录、正常退出、退出超时、重复运行及启动期间的状态变化。发布包在 `dist`，仅含 Mac 应用。当前包针对 Apple Silicon 构建，使用本地临时签名。
