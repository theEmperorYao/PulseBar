# 风扇控制 helper

本组件为可构建、可审查的原生实现，使用 `SMAppService.daemon` 与受限 XPC 接口。开发过程中没有注册或安装 daemon，没有触发管理员授权，也没有执行真实 SMC 风扇写操作。当前测试仅覆盖纯策略与内存 mock；硬件控制和系统批准仍须用户在 App 中明确选择后验证。

## 组成与公开接口

- `FanControlIPC`：请求协议、可编码状态、客户端、签名策略与纯目标校验。
- `PulseBarFanHelper`：独立可执行程序；认证、串行租约管理、恢复日志与 SMC 后端。
- `FanControlBridge`：独立 C 桥接，只向 helper 暴露读取风扇、设置自动、设置目标的方法，不复用或改变只读 `SystemBridge`。
- `Resources/com.local.pulsebar.fanhelper.plist`：随 App 放在 `Contents/Library/LaunchDaemons`；helper 放在 `Contents/Library/HelperTools/PulseBarFanHelper`。

XPC 仅四个方法：`getStatus`、`setAutomatic(fanIndex:)`、`setTargetRPM(fanIndex:rpm:)`、`heartbeat`，统一返回 JSON 编码的 `FanControlResponse`。没有命令、路径、任意 SMC key、任意文件写入或直接改风扇电压的接口。

主 App 使用 `@MainActor FanControlClient`，可观察 `authorization`、`status`、`message`、`isBusy`，调用 `refreshAuthorization()`、`refreshStatus()`、`requestRegistration()`、`setAutomatic(fanIndex:)`、`setTargetRPM(fanIndex:rpm:)`、`disconnect()`。`openApprovalSettings()` 打开系统登录项设置。显式注册后如需批准，客户端自动跳转；不会因后台检查而自动注册服务。

## 认证与授权

1. helper 从 `_NSGetExecutablePath` 与 `realpath` 获取自己的真实可执行路径，要求位于规范的 App 内部，不能信任 `argv[0]` 或调用者给出的路径。
2. App 与 helper 互验实际签名、精确 identifier、同一开发团队，以及各自 code-directory hash。签名必须满足 `anchor apple generic`；无签名、ad-hoc、团队不一致或签名损坏均拒绝。
3. helper 通过 macOS 13+ 的 `setConnectionCodeSigningRequirement` / `setCodeSigningRequirement`，把接收到的每条消息绑定到其所在 App 的 identifier、Team ID 与精确 cdhash。同时校验连接的系统提供 UID 为当前 console 用户，并在每个请求中重新核验，切换用户后不继续接受旧用户控制。
4. 客户端也为远程 helper 设置精确签名要求。只做服务状态检查不会注册服务；只有 App 中显式启用动作才调用 `requestRegistration()`。
5. 授权状态分为未注册、等待系统批准、已启用、签名不满足与不可用。系统实际注册/后台项目批准失败直接显示，不以按钮点击或本地签名成功冒充注册成功。

本地 Apple Development 签名若具备有效证书和匹配 Team ID，可用于开发身份校验；它不等同于 Developer ID 分发、公证或系统已经允许该 daemon。面向其他机器分发需正确的 Developer ID Application 签名、嵌套组件签名与公证流程。SMAppService 的部署位置、系统后台项目批准及运行权限需在实际系统中验证；此文不声称这些步骤已通过。

## 硬件边界

只支持确认存在的 `FNum`、每个风扇的 `F<n>Ac`、`F<n>Mn`、`F<n>Mx`、`F<n>Md` 和 `F<n>Tg`。范围和类型每次应用前重新读取，目标必须为有限正数，再按硬件 min/max 裁剪。合法的自动停转 `0 rpm` 与手动目标 0 严格区分。

当前 M1 Pro 的只读证据为两风扇，最低均约 1499 rpm，最高约 4296 / 4744 rpm，`Md` 为 `ui8 `，目标为 `flt `。这些读数不是写权限保证，也不是可硬编码的控制范围。后端还支持经过长度验证的 `fpe2` 目标编码。

设置顺序参考固定 Stats MIT 版本：先设置该风扇 `Md=1` 并验证，再写目标并读回验证；失败由持久化租约管理器重新核实模式与预期目标后尝试恢复 `Md=0`，C 层不无条件恢复。恢复自动只改变模式并验证，不写手动目标 0。本机没有 `Ftst` 或 `FS!`，因此绝不尝试旧机型全局位控制或解锁旁路。未验证的模式、数据类型或范围返回不支持，SMC 返回错误与读回不符均不报告成功。

该协议不是 Apple 稳定的第三方公共风扇控制 API。具体手动设置序列的真实效果仍待批准后的受控硬件验收，开发阶段未做真实调整。

## 租约与恢复

- 每个连接只接管其明确请求的风扇；其他连接和已检测到的外部手动状态拒绝接管。SMC 没有排他锁，对其他工具的识别是尽力检测，不保证跨工具互斥。
- 手动写入前，先把本 helper 拥有的 fan index 与预期目标 / 两阶段写入过渡目标持久化到固定私有日志 `/var/db/com.local.pulsebar.fanhelper/owned-fans.json`。目录要求 root 所有、0700，文件要求 root 所有、0600、常规文件且非符号链接。请求不能选择日志路径。
- 客户端只在持有手动租约时每 2 秒发送心跳。8 秒过期、连接中断、用户切换或正常终止信号触发恢复自动；连续时间计时包含系统睡眠，醒来后过期租约会恢复。
- 失败恢复保留日志并重试，不显示已恢复成功。helper 崩溃后启动，仅对自己的有效私有租约日志记录执行恢复；没有日志时，启动和读取能力本身不会改变风扇模式。
- 没有任意其他风扇的全局 reset，恢复前核对模式和预期目标，确认外部变化后放弃租约；相同目标或核验与写入间竞争无法完全排除。无法安全核实日志时拒绝控制。

## 开发验证

独立编译已验证 `FanControlIPC`、C 桥接和 helper 可链接；`PulseBarFanHelper --self-test` 只使用内存 mock，26 项检查覆盖非法目标、硬件上下限、只读启动、持久化先于写入、其他连接拒绝、心跳续期与过期、断连恢复、外部手动模式拒绝、日志失败禁止写入、写入失败恢复及只恢复记录的旧租约。

该入口不创建真实 SMC 连接，不访问 root 日志，不调用 SMAppService 注册；不要以普通 helper 运行、sudo、launchctl 或真实硬件写入替代 mock 测试。完整工程构建、签名、UI 授权状态和用户批准后的控制验收由主集成流程分别记录。

协议布局与逐风扇模式/目标顺序参考 Stats 固定 commit `d3677f1abfeaf809d52c70f31d337f8161b9eaa1`，MIT 声明保留在 `FanControlBridge.c` 并应随 App 的第三方声明分发。更多只读证据见 [FAN-CONTROL-RESEARCH.md](FAN-CONTROL-RESEARCH.md)。
