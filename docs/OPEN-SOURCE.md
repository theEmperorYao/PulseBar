# 现有能力与开源方案评估

评估日期：2026-12-12。目标是原生菜单栏监控、精简总览与悬停详情、逐核 CPU 数据、同用户进程管理。先核对系统现成功能与成熟方案，再确定需要的定制边界。

| 方案 | 匹配程度 | 维护与许可证 | 集成判断 |
| --- | --- | --- | --- |
| macOS 原生 SwiftUI、AppKit、Mach、libproc、IOKit | 覆盖窗口、图表、CPU/内存/进程采样；无需在 App 内嵌浏览器 | 随系统 SDK 提供，无第三方源代码依赖 | 直接复用系统能力；自定义代码限制在采样封装、面板协调与所需交互 |
| [macmon v0.12.2](https://github.com/vladkens/macmon/tree/v0.12.2) | Apple Silicon 核心组频率、活跃占比、CLPC 功率、GPU 客户端时间 | MIT，固定版本和 Cargo.lock，系统私有接口可能随系统更新失效 | Vendor/macmon-0.12.2 保留上游源码及许可。MacmonBridge 静态链接采样库，关闭默认功能，适配 src/app/procs.rs 的 GPU 差分算法。上游 src/metrics.rs 提取 get_chip_metrics_now，跳过与本地采样重复的内存、网卡、磁盘、温度、风扇和电池查询。无需外部命令或提权。依赖声明见 Resources/ThirdPartyNotices.txt |
| [Stats](https://github.com/exelban/stats) | 成熟的 macOS 监控 App，功能匹配较高 | 当前主分支 LICENSE 为 MIT；仓库更新至 2026-12-11 | 固定参考 commit `d3677f1abfeaf809d52c70f31d337f8161b9eaa1`。CPU/内存/进程直接封装原生接口；温度与风扇采纳小型 MIT AppleSMC ABI/读协议及机型 key 表适配，保留完整声明。完整 App、helper、风扇写入控制和 UI 模块均不引入。详见 [传感器调研](SENSOR-RESEARCH.md) |
| [Ice](https://github.com/jordanbaird/Ice) | 主要是菜单栏项目管理，窗口交互有参考价值，数据采集不是核心能力 | GPL-3.0；仓库更新至 2026-10-06 | 功能边界不匹配；引入源码还需遵守 GPL 分发义务。本次仅评估公开的产品方向，不复制源码或添加依赖 |

## 定制代码的必要范围

AppKit 已提供菜单栏项目、浮动窗口、鼠标事件与焦点控制，但不会自动完成“主总览 + 随悬停变化的单一详情面板”协调。Mach 和 libproc 提供原始系统数据，但不会处理前后采样差值、进程身份复核、历史窗口与产品中的统一统计口径。这些轻量封装与交互是本项目的主要定制部分。

第一版优先复用系统框架。温度与风扇没有等价稳定公共 API，因此先核实本地 iStat 符号、评估成熟 MIT 实现并完成本机只读验证，再采用小型 AppleSMC 适配。此部分的版本、参考文件 blob SHA、实际读数与机型限制记录在 [SENSOR-RESEARCH.md](SENSOR-RESEARCH.md)，完整许可保留于 [ThirdPartyNotices.txt](../Resources/ThirdPartyNotices.txt)。

## 许可证核实记录

通过 GitHub 仓库 API 与实际 LICENSE 文件核对，不根据历史印象判断：

- Stats：[固定版本 LICENSE](https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/LICENSE)，MIT，文件 SHA `8d52fad8031dcc174be72b302f6e3bebf74eb58b`。参考的 SMC 协议/传感器文件也已逐个核对 blob SHA，详见 [固定来源清单](SENSOR-SOURCE-PROVENANCE.json)。
- Ice：[LICENSE](https://github.com/jordanbaird/Ice/blob/main/LICENSE)，GPL-3.0，文件 SHA `da2a18cf77281fdf2f2f4bba6386f61b85645b1b`。

本次没有引入 Stats 或 Ice 的完整应用、UI 资产或特权 helper。AppleSMC 只读桥接及机型 sensor key 表明确参考/适配上述固定 MIT 来源，源码和 App 分发资源保留授权声明；无需额外三方运行时库。今后新增依赖或扩展硬件适配时，继续针对具体版本核对维护状态、许可证、依赖与安全问题。

## 开发者面板

- 现有 libproc 桥接增加同用户监听端口和工作目录读取，复用现有 PID、UID、启动时间校验与退出控制。历史复用 SQLite 及进程采样器。
- 本机 OrbStack 提供 Docker CLI 29.8.2 和 kubectl 1.33.9，采用已有客户端并限制命令参数，避免额外引入 Bollard、异步运行时及集群认证栈。Docker 高频读取使用 macOS SDK 的 libcurl（curl 许可，动态链接）和 Engine API v1.44。一个页面会话复用一个本地 Unix socket HTTP 客户端，禁用代理和重定向，限定 GET 路径与响应大小。资源查询使用单次快照并在客户端计算 CPU 差分，避免按容器保持常驻流。只解码展示必要字段。低频操作和兼容回退保留 CLI。未复制或打包客户端代码。
- HotSpot 直接读取与 jstat 同源的 PerfData v2，避免常驻诊断子进程。不引入 VisualVM、JMX 代理或 Actuator，也不复制其他项目 UI。PerfData 是实现相关接口，JDK 升级需回归验证。
