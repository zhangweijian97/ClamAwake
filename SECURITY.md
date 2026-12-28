# 安全边界与漏洞报告

## 权限模型

- **无 root 助手、无后台守护进程**；ClamAwake 以当前登录用户身份运行，登录项用 `SMAppService.mainApp`。
- 管理员授权只出现在一处：`osascript … with administrator privileges` 执行 `pmset -a disablesleep 1/0`（系统级禁睡闸的写入/撤除）。读取 `pmset -g` 不需要授权；电量/热压力读数不需要额外权限。
- **两拍预告**：CLI `start`/`stop`/`toggle` 会弹管理员授权窗时，首跑只输出预告与退出码 5、不执行；5 分钟内重跑同一命令才真正弹窗。`mode` 切换与 `quit` 的弹窗不在两拍内。预检拒开的 `start` 不弹窗、不进两拍，并会清掉旧预告标记——条件恢复后的下一次 `start` 必须重新从预告（exit 5）开始。
- **无数据收集、无遥测、无上传**：应用不包含网络请求代码，不读取用户文档；日志只在本机 `~/Library/Logs/ClamAwake/`。唯一网络动作是 `install.sh` 从 GitHub Releases 下载 DMG。

## 自动停止与电池档残留闸

- 自动停止触发后**立即停引擎**：虚拟屏消失、`caffeinate` 退出、`protecting=no`；插电档无闸，到此完整停止。
- **电池档不会自动弹撤闸授权窗**（无人值守时无人应答），`pmset -a disablesleep 1` 可能保留为残留（`sleep_guard=on`）：机器仍被系统级闸保持唤醒，电池会继续下降。低电量阈值在电池档**不构成防过放保护**；热压力停止只卸载虚拟屏负载。
- 恢复出口：菜单栏左键 →「恢复系统睡眠默认」→ 输入管理员密码（或下次手动 `stop`/`quit` 时撤闸；`quit` 同样弹授权且取消也照退）。菜单在保活已停而闸仍开时给出「⚠ 系统级禁睡仍开着」警告。残留态（`protecting=no` 且 `sleep_guard=on`）再手动 `stop` 只撤闸：点不允许=闸仍在、保活仍是停的（不是「保活还在跑」）。
- 已知极端窗口：电池档补闸提示在途时触发自动停止、用户随后允许 → 引擎已停、闸残留（`protecting=no` + `sleep_guard=on`），同样按不自动撤闸边界由菜单出口收。

## 崩溃、断电与硬杀

- `SIGKILL`、崩溃、断电、强制关机可能留下残留闸或孤儿显示（虚拟屏随引擎进程消失，`caffeinate` 随进程退出）；ClamAwake 当前**不做崩溃自愈**，残留由菜单出口/用户手动 `sudo pmset -a disablesleep 0` 收。
- 自动恢复残留的后续能力归 `goal-18b9e3`（可能引入 root 恢复服务与 Developer ID/公证）；落地前不要声称「崩了也会自己恢复」。
- SIGINT/SIGTERM 有完整收尾与 10s 兜底（0.3.10），但无权处理 SIGKILL/断电。

## 给用户与智能体的安全约束

- **不要用 `xattr -d com.apple.quarantine` 清隔离标记**：首次打不开时让用户右键 ClamAwake → 打开（或在系统设置里允许）。
- **不要 `kill` 别人的 `vd-engine` 进程**：可能是菜单栏应用、DSH 插件或另一工具持有的虚拟屏；先 `vd-engine list` 与 `pgrep` 核对归属。
- **不要在生产环境设置 `CLAMAWAKE_TEST_*`**（仅测试注入；其中 `CLAMAWAKE_TEST_SLEEP_GUARD` 是假闸、`CLAMAWAKE_TEST_PORT` 是测试端口，仅集成测试使用，生产设置会绕过真实 pmset/隔离生产端口）；不要自行 `sudo pmset`，除非用户明确要求并按菜单/文档指引操作。

## 漏洞报告

- 发现安全问题请**优先通过仓库私密渠道联系维护者**（例如 GitHub 仓库的 Security Advisories 私密报告；若该入口不可用，用维护者公开资料里的私下联系方式），不要在公开 issue 中贴敏感复现细节或凭据。
- 报告请附：ClamAwake 版本（`vd-engine version`）、macOS 版本、机型、影响面、复现步骤、已尝试的缓解。**不要附带管理员密码、钥匙串内容或完整个人日志**。
