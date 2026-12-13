# 风扇控制前置调研

核实日期：2026-12-12。**当前 PulseBar 仍为只读风扇监控，没有写入风扇模式/转速，没有安装或注册 helper，没有调用 iStat helper。** 本文是已取证的实现前置与候选方案，用户已确认首版为系统自动 / 手动目标转速，并接受自己的辅助服务，真实批准和调速由用户完成。本文的调研快照早于最终集成，当前实现见 FAN-HELPER.md。新增 `FanControlModels.swift` 只包含纯数据与转速范围校验，不执行任何硬件操作。

## 本地 iStat Menus 6.73 的证据

只读检查 `/Applications/iStat Menus.app`：

| 证据 | 可支持的结论 / 不能据此推断的内容 |
| --- | --- |
| 主 Info.plist 的 `SMPrivilegedExecutables` 指向 `com.bjango.istatmenus.installerhelper`，包含 Bjango Team ID 的签名 requirement | 原版有受签名约束的特权安装链路；不是普通 UI 直接随意执行 root 命令 |
| `InstallerBundle.../com.bjango.istatmenus.installerhelper.plist` 的 Program 为 `/Library/PrivilegedHelperTools/com.bjango.istatmenus.installerhelper`，有同名 MachServices | 安装助手有独立服务入口；不代表 PulseBar 获准访问该服务 |
| `com.bjango.istatmenus.daemon.plist` 的 Program 为 `/Library/Application Support/iStat Menus 6/iStatMenusDaemon`，有 `RunAtLoad`、`KeepAlive` 与 `com.bjango.istatmenusdaemon` Mach service | 数据/操作 daemon 与前台 App 分离 |
| `com.bjango.istatmenus.fans.plist` 的 Program 为 `/Library/Application Support/iStat Menus 6/iStatMenusFans`，MachServices 为 `com.bjango.istatmenus.fans`，有 RunAtLoad 与崩溃/异常退出 KeepAlive | 还有独立风扇服务，并由 launchd 管理生命周期 |
| `iStatMenusFans` 的 `FanDaemon.start/enable/disable/check`、`lastTime`、`SensorSMCController.writeValue:forKey:` / `writeRawValue:forKey:` | 有检查/监护结构和 SMC 写路径；具体 watchdog 间隔、热安全阈值不能仅凭符号推断 |
| 主 daemon 的 `iStatMenusDaemon.setFanSet:` / `resetFans` 与 `ISMXPCServerConnection.setFanSet:` | 有 XPC 设定与恢复路径；不能证明它的完整授权和恢复策略已被我们复现 |
| prefs 中 `FAN SETS`、`Default Fan Set:`、`Edit Fan Rules`、`AUTOMATIC FAN SET SWITCHING` | 原版具备预设与自动切换配置 |
| `FanRuleRow.minimumSpeed/maximumSpeed/setSpeed:`、`FanSwitchingRow.selectBatteryType:`、`SensorsController(FanControl).addAutomaticSwitchingRule/loadDefaultSets/saveFanRules` | 规则、速度范围和供电条件等适配不是只有一个固定滑块；“自动切换预设”也不能直接等同于连续温控曲线 |

原版闭源程序仅作能力和架构证据；不复用原版服务名、签名身份、安装助手、配置文件或 UI 资产。

## 本机只读硬件元数据

M1 Pro、本机 macOS 27.2.1；使用现有只读 AppleSMC bridge，命令仍只有元数据/读值，未发送 SMC write command。12:38 前后的瞬时采样：

| key | 返回类型 | 实际值 |
| --- | --- | --- |
| `FNum` | `ui8 ` | 2 |
| `F0Ac` / `F1Ac` | `flt ` | 1508.45 / 1648.03 rpm |
| `F0Mn` / `F1Mn` | `flt ` | 1499 / 1499 rpm |
| `F0Mx` / `F1Mx` | `flt ` | 4296 / 4744 rpm |
| `F0Tg` / `F1Tg` | `flt ` | 1522 / 1643 rpm |
| `F0Md` / `F1Md` | `ui8 ` | 0 / 0（映射为自动模式，结合上游约定） |
| `F0md` / `F1md` | 不存在 | IOReturn key-not-found |
| `Ftst` | 不存在 | IOReturn key-not-found |
| `FS! ` | 不存在 | IOReturn key-not-found |

实际转速与目标值存在采样时差/硬件响应过程，不能要求立即数值完全相等。先前低负载时 `F0Ac=F1Ac=0 rpm` 也是成功读到的有效系统停转状态；系统自动允许停转，不代表手动 RPM 可以绕过硬件最小转速。

**结论：左右风扇最大值不同，必须按风扇单独使用真实 min/max。`Ftst` 在本机不存在，因此不能根据“M1-M4 通常如此”的旧假设直接写该 key。** 读到 mode/target 不等于已验证拥有写权限或正确的恢复流程。

## 固定 MIT 参考与复用边界

来源：Stats，固定 commit [`d3677f1abfeaf809d52c70f31d337f8161b9eaa1`](https://github.com/exelban/stats/tree/d3677f1abfeaf809d52c70f31d337f8161b9eaa1)，MIT。完整许可已在 `Resources/ThirdPartyNotices.txt`。本轮仅阅读以下文件，没有引入 helper 代码或写路径：

| 文件 | Git blob SHA | 观察 |
| --- | --- | --- |
| `SMC/smc.swift` | `dc9b81b836ea80c0a59afc0f013a6d49e90a39e9` | selector 2 / command 6 写值；探测大小写 mode key；目标类型 flt / fpe2；先 direct mode，再按能力尝试 Ftst；有恢复逻辑 |
| `SMC/Helper/main.swift` | `dc90bc4cd696f4587818fe96c2cb2f5b4202225b` | XPC 客户端签名校验、单 SMC 队列、校验外部 SMC 工具签名及路径、空连接退出 |
| `SMC/Helper/protocol.swift` | `52ab2e5bd74b77a30349b5e487e318f6762d738e` | version、setFanMode、setFanSpeed、resetFanControl、setSMCPath、uninstall |
| `SMC/Helper/Info.plist` | `8d0d52139f3dcc4cfbb52005849e5b339fb1e928` | helper 标识与 `SMAuthorizedClients` 约束 |
| `SMC/Helper/Launchd.plist` | `64d8a7b4ba918e4aefd1e739e1b38921fbdfcbdf` | Mach service 定义 |
| `SMC/Helper/eu.exelban.Stats.SMC.Helper.plist` | `1f6b39df0a24f150ad02ee1fa21c9c64eb8e0e87` | BundleProgram 指向 App 内 helper，AssociatedBundleIdentifiers |

上游值得复用的是已验证的机型/协议知识和明确的分权结构。完整照搬会带入外部 SMC executable 路径设置、旧安装/卸载路径和基于 KVC auditToken 的实现。PulseBar 最小接入可直接在自己的 helper 中封装所需 SMC 操作，缩小 IPC 表面，复用系统公共签名认证 API，而非增加通用 root 运行器。不能仅因为上游有写函数，就把“本机风扇控制已实现”标为完成。

## 现代 macOS helper 部署与认证

核对本机 SDK：

- `ServiceManagement.framework/Headers/SMAppService.h`：`SMAppService.daemon(plistName:)` 自 macOS 13 可用；plist 位于 App 的 `Contents/Library/LaunchDaemons`，`BundleProgram` 是包内相对路径；注册 subject to user consent，daemon 需管理员在系统设置批准后才启动。头文件要求使用服务的 App 正确代码签名，包含 daemon 的发布 App 需公证，建议放在 `/Applications`。
- `Foundation.framework/Headers/NSXPCConnection.h`：`NSXPCListener.setConnectionCodeSigningRequirement(_:)` 和 `NSXPCConnection.setCodeSigningRequirement(_:)` 自 macOS 13 可用，项目最低 macOS 14 满足。前者在 delegate 之前拒绝不匹配客户端，后者验证对端；无需通过 KVC 获取私有 auditToken。
- `xpc/connection.h`：`xpc_connection_set_peer_code_signing_requirement` 自 macOS 12 可用，要求每个收到的消息满足 peer requirement；仅凭 PID 或客户端传来的路径不足以认证。

官方 API 入口：[SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)、[NSXPCConnection](https://developer.apple.com/documentation/foundation/nsxpcconnection)。以上具体版本/行为以本机 SDK 头文件的实际注释为证据。

最小候选：一个有明确身份的 PulseBar helper + 一份包内 daemon plist + 一个窄 XPC 协议。注册入口在用户明确选择启用后调用 `register()`，准确展示 notRegistered / requiresApproval / enabled / notFound；不能把“已注册”当作“已获准可运行”。当前 App 只有 ad-hoc 临时签名，不能默认视为已具备发布级别稳定信任链。开发测试与正式发布的签名/公证方式须先确认并实际验证；不以静默 sudo、绕过系统批准或使用 iStat 服务作为替代方案。

双向认证的预期约束为：可信签名 anchor、预期 Team ID、精确 bundle identifier，并校验 helper/client 协议版本；不能只比较同一 Team ID（同团队其他 App 不应获准控制风扇），也不只信任 PID、文件名或用户传入 path。一次只允许一个有效控制会话；多用户争用应拒绝后来的会话并清楚报告占用。

## 后续实现的最小 IPC 与硬件边界（未实施）

建议 IPC 只提供：`status/capabilities`、`beginControlSession`、`setManualTargets`、`restoreAutomatic`、`heartbeat`、`endControlSession`。请求包含协议版本、随机会话标识与单调递增序号；不提供 arbitrary SMC key/value 写入、不接受可执行路径/脚本/命令行、不暴露文件系统安装指令。

helper 在串行队列执行前重新读取风扇数量、mode/target key 类型与每个风扇的 min/max；拒绝不存在/未知类型/未认证/过期会话。只允许经过本机验证的风扇 key 集合，检查有限数值并按每风扇范围 clamp，回传 requested 与 effective，让界面展示调整，helper 再次独立校验。当前 `FanHardwareLimits` / `ValidatedFanTarget` 仅实现这一纯模型逻辑。

候选 SMC 范围为实际存在的 `F<n>Md` 或 `F<n>md` 模式与 `F<n>Tg` 目标，读 `F<n>Mn/Mx/Ac` 验证。`Ftst`、Intel `FS! ` 等不能作为跨机型通用必写项；若未来机型证明需要，则作为单独适配、保存原状态并拥有已验证恢复步骤后才允许。所有写入都需同时检查 IOKit 与固件 result，并回读模式与目标；发送成功不等于物理风扇已达到目标。

## 自动恢复与监护设计（未实施）

- 默认保持系统自动；首次手动前核实没有其他控制器的手动占用。不能悄悄抢占 iStat/其他软件；若检测到外部状态变化则结束自己的会话，报告冲突。
- 恢复系统自动是独立入口，不能依赖 UI 正常退出。UI 退出/崩溃、XPC invalidation、心跳超时、睡眠、退出登录、停用 helper、升级、温度采样失败或超时、控制命令失败，都要触发 helper 恢复路径。
- 心跳租约可先拟定 UI 每 2 秒、helper 超过 6 秒失联恢复；这是待验证默认值，不是已存在的性能承诺。必须使用单调时钟，睡眠恢复后重新发现并默认自动，不重放旧手动请求。
- helper 自身崩溃时不能指望它执行退出处理。需要 launchd 恢复后优先恢复上次自己的控制状态，或一个最小独立监护进程；该策略需通过可丢弃测试环境与受控真机验证。单纯 `deinit` / signal handler 不足以覆盖 SIGKILL。
- 避免恢复其他控制器拥有的状态：持久化的仅是自己的有效会话与触及风扇，启动先核实身份/状态。若硬件模式是全局 unlock，必须明确其影响并先验证复原，不能假设按风扇回写即可。
- “温度太高”需要清楚定义具体传感器、阈值、滞回和持续时间，不能发明一个对所有机型安全的温度常数。失去可靠温度/权限时优先释放控制给系统。用户决定固定预设或曲线后，再评估曲线单调性和防抖。

## 尚未完成 / 需要确认

- 用户接受的 helper 安装/授权方式与稳定代码签名条件。
- 首版仅自动/固定 RPM 预设，还是还需要自定义温度曲线/电源自动切换。
- 本机模式写入、目标写入、系统自动恢复、风扇收敛行为的受控验证；**本轮没有做这些物理试验**。
- 异常进程/XPC/睡眠/helper 崩溃恢复测试，以及卸载前恢复自动的验收。

在这些前置完成以前，产品应明确显示“只读监控 / 风扇控制待启用”，不能用可点击但无效的滑块假装功能已完成。
