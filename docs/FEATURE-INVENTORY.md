# iStat Menus 6.73 功能盘点与 PulseBar 差异

核实日期：2026-12-12。对比对象为本地 `/Applications/iStat Menus.app`，Info.plist 版本 6.73（1238），不是对其他版本的推测。只读检查本地资源、翻译字符串与可见符号，不复制其代码或素材。二进制包含某功能不等于该功能在本机/当前许可证下全部可用；需要真实运行或服务授权才能确认的地方单独标记。

状态含义：**已接入**表示当前 PulseBar 有实际采集与界面源码，整 App 的真机交互结果仍以 [ACCEPTANCE.md](ACCEPTANCE.md) 为准；**部分**表示只完成所列子集；**待做**不表示实现承诺或已授权安装服务。用户已确认本轮优先性能监控、GPU、传感器及风扇控制；风扇范围是系统自动 + 手动 RPM，自有 helper 可接受，注册和实际调整由用户执行。尚未做物理风扇写入测试。

| 功能 | 本地 iStat 6.73 证据与边界 | PulseBar 当前 | 剩余范围 / 依赖 |
| --- | --- | --- | --- |
| CPU 总负载、用户/系统分量 | `CPUStatCollector`、`CPUHistoryGraph`、`CPULoadAverageText` 与 CPU.nib；产品内具备 CPU 核心显示选项 | **已接入**：Mach ticks 差分、整机归一化、负载均值、运行时间、60 秒曲线 | 已加入 1 小时、24 小时、7 天及 30 天历史，异常峰值标记未接入 |
| 每个逻辑核心使用率 | prefs 中 `CPU CORES`、`Combine cores`；CPU 核心图表相关代码 | **已接入**：每核当前值、趋势、选核后均值/峰值 | P/E 总数真实，逻辑索引到 P/E 的映射未可靠验证，保持 unknown，不按温度列表猜测 |
| CPU / 每核频率 | prefs 明文 `Intel CPU frequency monitoring requires installing an additional component.`、`FREQUENCY SENSORS` | **已接入** M1 Pro 的 IOReport 活跃均频，按每个硬件通道驻留时间加权 | 硬件通道与逻辑核编号分开展示，其他芯片未经核实不套用本机频表 |
| GPU 使用率与频率 | `GPUStatCollectorItem.percentageProcessor`、`hasProcessorUsage`、`coreClock`、`memoryClock`、`hasCoreClock` 等 | **已接入** 利用率、渲染器、平铺器、共享内存、驱动分配量、活跃均频、温度和能耗差分 | 没有独立显存时钟，频率仅验证 M1 Pro |
| 内存构成与压力 | Memory.nib；prefs `MEMORY PRESSURE`、空闲内存与压力阈值规则 | **已接入** 应用、活跃、非活跃、空闲、预读、可清除、压缩、有线、缓存、交换、压力、分页和压缩累计 | 不同内存口径有重叠，不做加总 |
| 磁盘容量/卷 | Disks.nib、`DisksStatCollectorMac.processPartition:`、单磁盘/所有磁盘设置 | **已接入** 主卷及可见本地与网络挂载卷容量 | 读取系统挂载缓存，APFS 共享空间不可累加 |
| 磁盘读写活动 | prefs `DISK ACTIVITY`、`Show activity for unmounted disks`、多个磁盘图表模式 | **已接入** 逐物理盘读写速率、IOPS 和驱动累计读写 | 不会把物理盘读写分摊给逻辑卷 |
| S.M.A.R.T. | prefs `Monitor S.M.A.R.T. Disks` | **部分** 内置盘状态、温度、寿命消耗、备用空间、通电次数与时长、异常关机、介质错误 | 每五分钟后台调用 diskutil info -plist，外置桥接器未接入 |
| 网络速率/累计/接口 | Network.nib、`NetworkStatCollectorMac.SCInterfaces`、`primaryInterfaceItem`、`updateInterfaces`，网络接口切换通知项 | **已接入** 主接口趋势、今日/本周/本月流量、网关、DNS、系统代理、可选公网归属地和 HTTPS 质量检测、逐接口速率、累计、数据包、错误、MTU、Wi-Fi 信号、噪声、信噪比、频段、信道、频宽及发送链路速率 | SSID 仅用户授权后在详情读取，不进诊断。接口切换仅影响独立接口区域 |
| 每应用网络流量 | `NetworkController.processCount` / `setProcessCount:`、网络设置中的进程展示配置，说明具备相关 UI；具体归因精度与权限未实测 | **部分** 网络的流量页可见时按 nettop TCP/UDP 读数展示活跃进程前六名 | 含回环流量，不合并同一应用的辅助进程，不归属不可见进程 |
| 进程资源列表 | prefs `PROCESSES`、`Sort processes by:`、`Combine Processes`；`CPUStatCollectorMac.updateProcessInfo` | **已接入**：真实 PID/启动时间、CPU/内存、搜索、自己进程筛选、排序、真实 App 图标、所选趋势/路径 | 多进程合并、父子进程树、持久监控待确认 |
| 进程结束操作 | 本次静态证据未确认原版具体提供哪些终止入口，不能仅凭进程列表推断 | **已接入**：正常退出、SIGTERM、SIGKILL 分离；动作前重新核对身份/权限，结束操作确认 | 当前用户范围；不提供 root 进程提权。只有可丢弃测试子进程用于执行验证 |
| 温度/转速传感器 | `SensorSMCController`、IOHID 温度导入、Sensors.nib 和机型适配方法；详见 SENSOR-RESEARCH | **已接入**：本机 CPU 10 项、GPU 2 项、内存/电池/掌托温度，左右风扇；0 rpm 有效 | 其他机型按实测扩展；温度测点不是逻辑核利用率索引 |
| 手动风扇控制/自动模式 | `SensorsController(FanControl)`、`FanRuleRow.minimumSpeed/maximumSpeed`、daemon `setFanSet:` / `resetFans`；独立 fans plist 与 iStatMenusFans | **待验收**：当前已验证采集为只读；目标范围模型可用，自有 helper 控制链路由主流程实现 | 用户已确认自动 + 手动 RPM 与 helper；注册和实际调速由用户执行。稳定签名/认证、硬件回读、自动恢复与监护完成前不能宣称物理控制已验证 |
| 风扇预设、自动切换规则 | prefs `FAN SETS`、`Default Fan Set:`、`AUTOMATIC FAN SET SWITCHING`；`FanSwitchingRow.selectBatteryType:`、`addAutomaticSwitchingRule` | **待做** | 本轮用户选择自动 + 手动 RPM；自定义温控曲线/电源自动切预设暂不纳入；不把“按规则切预设”等同于“连续温控曲线” |
| 日历与事件 | Time.nib、`CalendarStatCollector.eventsForDate:`、`fetchEventsBetweenDates:end:`、EventKit；Info.plist 日历授权用途 | **待做** | 如纳入范围，使用 EventKit 并请求用户授权；不用监控权限换取日历访问 |
| 世界时钟/日期格式 | prefs `WORLD CLOCKS`、`Edit World Clocks`；`TimeController.editWorldClockFormat` | **待做** | 可用 Foundation 时区/日期实现，但不是 CPU 监控已完成项 |
| 天气/预报 | Weather.nib、大量 weather 图标、`WeatherUtilities`、prefs 天气数据购买/刷新包文案 | **待做** | 原版存在独立天气数据服务/购买文案；PulseBar 没有复用其服务、账号或资源。需先选数据源与授权/费用方案 |
| 电池/供电/健康 | Battery.nib、`BatteryStatCollectorItem._cycles/_health/_voltage/_amperage`，蓝牙设备相关采集符号 | **已接入** 充放电时间、容量、循环次数、容量比例、适配器额定、输入与电池电气数据、系统功率、HID 电量 | 估计时长和外设仅在系统上报时显示，未实测有电量读数的外设 |
| 外观、模块、快捷键设置 | General.nib、Combined.nib、Order.nib、DropdownHotkey.nib、DropdownOrder.nib | **部分**：菜单栏入口、总览/详情固定、深浅/跟随系统、详情快捷入口 | 独立设置页、模块排序/显隐、菜单栏定制、全局快捷键、开机启动待确认 |
| 通知/阈值 | Notifications.nib；prefs `CPU Usage Above`、`Memory Pressure Above`、`Free Memory Below`、温度/磁盘/接口变化规则 | **待做** | 需要通知授权、去抖/冷却、阈值持续时间与可解释记录；没有未经授权发通知 |

## 原版证据位置

- `/Applications/iStat Menus.app/Contents/Info.plist`：版本、日历/蓝牙用途、`SMPrivilegedExecutables`。
- `/Applications/iStat Menus.app/Contents/MacOS/iStat Menus`：只读 `nm -arch arm64` / `strings`。
- `/Applications/iStat Menus.app/Contents/Resources/zh-CN.lproj/prefs.strings`：通过 `plutil -convert json -o -` 读取选项名称，不复制其 UI 文案到产品。
- `/Applications/iStat Menus.app/Contents/Resources/InstallerBundle.bundle/Contents/Resources/`：`iStatMenusDaemon`、`iStatMenusFans`、`com.bjango.istatmenus.fans.plist`、`com.bjango.istatmenus.daemon.plist`、`com.bjango.istatmenus.installerhelper.plist`。未调用原版 helper 或 daemon。

## 本机系统指标补齐

新增数据集中在各模块详情。CPU 概览展示运行时间、可见进程和可读线程数，进程详情展示父进程、线程、物理内存和进程累计磁盘读写。传感器页增加 AppleSMC 整机、直流输入、电池和显示供电读数及输入电压、电流。

当前版本优先通过 macmon 0.12.2 读取核心组与 GPU 活跃数据及 CLPC 功率。本机 M1 Pro 在 macOS 27 已实测 CPU、GPU、内存、控制器、ANE、芯片和整机读数。整机和芯片采用上游估算口径，整机不低于芯片，芯片不低于已知分项之和。功耗页和 GPU 页分别提供高耗能与 GPU 活跃进程，分摊值仅供定位。进程页支持应用汇总、父子跳转和本用户端口查询。

以下为 macmon 不可用时的旧采集路径。芯片性能状态来自可选的系统 IOReport 接口。M1 Pro 从设备树 pmgr 的 voltage-states1/5/13/9-sram 读取频表，排除空闲、未知或超出频表的状态。活跃均频不等于瞬时频率。GPU Energy 在本机持续增长，CPU Energy、ANE0、DRAM0 在验证期间没有变化。只显示实际增长且单位可识别的能耗差分，避免把冻结的计数解释为零功耗。系统升级可能改变非公开接口。

天气、日历、时钟、通知和风扇自动控制规则不属于本轮系统指标迁移。

风扇控制的原版证据、现代 helper 接入方式和恢复要求见 [FAN-CONTROL-RESEARCH.md](FAN-CONTROL-RESEARCH.md)。


## GPU 原生采集核实

本轮新增 `Sources/SystemBridge/GPUBridge.c` 和 `Sources/MonitorCore/GPU.swift`，使用 `IOServiceGetMatchingServices(IOServiceMatching("IOAccelerator"))` 枚举设备，直接读取 registry 属性。实际采样路径没有 `ioreg` 子进程、`powermetrics`、管理员权限或私有频率猜测。

本机匹配到唯一 `AGXAcceleratorG13X`，`model="Apple M1 Pro"`，`gpu-core-count=16`；`GPUConfigurationVariable.num_cores` 也为 16。`PerformanceStatistics` 真实字段如下：

| 字段 | 产品含义 | 调研时的瞬时值 |
| --- | --- | --- |
| `Device Utilization %` | 整体 GPU 利用率 | 38% |
| `Renderer Utilization %` | 渲染器利用率 | 37% |
| `Tiler Utilization %` | 平铺器利用率 | 38% |
| `In use system memory` | 该 GPU 驱动正在使用的系统/共享内存，不是独立显存容量 | 1,174,323,200 bytes |
| `Alloc system memory` | 驱动已分配/预留量，单独展示，**未用作当前占用** | 6,908,362,752 bytes |

IORegistry 统计是驱动已有采样口径，PulseBar 不把它们当作 CPU ticks 再求差。实际读数随图形负载变化；调研数值不作为 UI 示例常量。

当前 API 表示**一个选定 GPU**：优先有真实可读利用率的内置 Apple GPU，再按明确评分/registry entry ID 稳定选择；不把多 GPU 百分比求和，也不把某个设备名称与另一个设备的内存/利用率拼接。多 GPU 同时展示/用户切换尚未实现。驱动没有公开的字段保持 nil，真实 0% 与不支持严格区分。所有利用率必须有限并限制在 0...100%；无效核数保持 nil。不同 macOS/驱动可能改变 registry 私有统计项，因此本机已验证不等于所有机器均保证支持。


## 历史图

本机 iStat Menus Status 的 common.strings 和只读数据库结构确认了四档历史。PulseBar 使用 macOS 自带的 SQLite，沿用现有单一采样队列，按同样的时间间隔聚合 CPU、负载、各逻辑核、GPU、内存、主接口、物理盘总读写和 IOPS、数据卷可用容量、电池、系统功率、温度、风扇与电气测点。设备和进程列表仍展示实时值，历史不按独立磁盘、网卡或进程归档。
