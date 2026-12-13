# 温度与风扇实现调研

核实日期：2026-12-12（Asia/Shanghai）。目标机器是本机 Apple M1 Pro、10 个逻辑核、32 GiB 内存。本文记录读到的证据与结果；瞬时数值用于证明采集路径，不能作为固定预期值。

## 本地 iStat Menus 的只读证据

检查对象：`/Applications/iStat Menus.app`，Info.plist 标记版本 6.73。

使用 `nm -arch arm64` 和 `strings` 检查主程序及包内附带 daemon，仅查看符号和字符串，没有修改文件、注入、启动或调用 iStat 私有进程。

主程序路径：`/Applications/iStat Menus.app/Contents/MacOS/iStat Menus`。

附带 daemon 路径：`/Applications/iStat Menus.app/Contents/Resources/InstallerBundle.bundle/Contents/Resources/iStatMenusDaemon`。

主程序存在 `SensorSMCController` 类及 `open`、`readKey:val:`、`processInput:output:`、`dataForKey:returnData:` 方法；存在 `SensorStatCollectorItemMac valueForSMCKey:data:`；存在按 Mac 机型划分的 `cpuTemperatureSensors` 方法。主程序和 daemon 均导入 `IOServiceOpen`、`IOConnectCallStructMethod` 以及 `IOHIDEventSystemClientCreate`、`IOHIDServiceClientCopyEvent`、`IOHIDEventGetFloatValue` 等符号。可见 `F0Ac`、`F1Ac`、`Tp01`、`Tp05` 等 SMC key 字符串。

这些证据支持“iStat 使用 AppleSMC、并具备 HID 温度采集路径”的判断；单凭符号不能证明某个实时界面的具体读数来自哪条路径，更不能证明所有 sensor 都必须由特权 daemon 读取。因此另行实现最小只读探针验证可访问性。

## 开源实现评估与固定版本

[Stats](https://github.com/exelban/stats) 是持续维护的原生 macOS 监控应用。使用 GitHub API 获取仓库 LICENSE、SMC 读协议与传感器映射，核对后确认当前参考版本为 MIT。

固定 commit：[`d3677f1abfeaf809d52c70f31d337f8161b9eaa1`](https://github.com/exelban/stats/tree/d3677f1abfeaf809d52c70f31d337f8161b9eaa1)，提交时间 `2026-12-11T19:22:48Z`。本地下载的每个参考文件按 `SHA1("blob " + byteLength + NUL + contents)` 计算 Git blob ID，均匹配该固定 commit 的 tree，没有把浮动 master 当作精确版本记录。

| 文件 | 已核对的 Git blob SHA |
| --- | --- |
| `LICENSE` | `8d52fad8031dcc174be72b302f6e3bebf74eb58b` |
| `SMC/smc.swift` | `dc9b81b836ea80c0a59afc0f013a6d49e90a39e9` |
| `Modules/Sensors/readers.swift` | `30510c7298019c966ce86150db4f5fa5a24e6a9f` |
| `Modules/Sensors/reader.m` | `7d72aaaf0662ad7897b9ae8d189e410e3bd42a8d` |
| `Modules/Sensors/values.swift` | `1ece9ac6f5925ddd48f3f09f3aa4762a0f519590` |

具体参考：

- [`SMC/smc.swift`](https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/SMC/smc.swift)：AppleSMC 消息 ABI、用户客户端 selector、读元数据/字节/索引命令和类型。
- [`Modules/Sensors/values.swift`](https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/Modules/Sensors/values.swift)：M1/M2/M3 等机型的 key 含义。PulseBar 只使用小型只读 key 适配表。
- [`Modules/Sensors/readers.swift`](https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/Modules/Sensors/readers.swift)：`FNum`、`F0Ac` / `F1Ac` 风扇惯例和温度平均值的处理思路。
- [`Modules/Sensors/reader.m`](https://github.com/exelban/stats/blob/d3677f1abfeaf809d52c70f31d337f8161b9eaa1/Modules/Sensors/reader.m)：HID 备选路径，仅评估；本机无需引入此代码或相应私有符号声明。

不整体接入 Stats App：它的 UI、设置、通知、helper 和风扇控制等模块不是本次要求，也不是可直接接入的最小 Swift Package。本机验证表明一个小型 read-only AppleSMC 封装即可提供所需温度和风扇，因此自定义代码只承担协议适配、数值解码与产品需要的数据模型。

MIT 完整声明保留于 `Sources/SystemBridge/SensorBridge.c` 和 [`Resources/ThirdPartyNotices.txt`](../Resources/ThirdPartyNotices.txt)。分发 `.app` 时应把后者带入 `Contents/Resources`。Stats 源文件另有 `Copyright © 2021 Serhiy Mytrovtsiy` 文件头；资源 notice 同时保留该出处说明。

## PulseBar 实际调用路径

1. `IOServiceMatching("AppleSMC")` 获取服务，`IOServiceOpen(..., type: 0)` 创建连接。
2. `IOConnectCallStructMethod(connection, selector: 2, ...)` 使用 80-byte 消息结构。编译期校验完整大小、result 与 bytes 字段偏移。
3. command **9** 读取 key 的数据类型/长度，command **5** 读取值；调研探针使用 command **8** 只读枚举索引。
4. 校验 IOKit 返回码、固件 `result`、数据长度不超过 32 byte；缓存成功的 key 元数据，只对确认不存在的 key 做负缓存，避免睡眠/忙碌的临时失败被永久当作“不支持”。
5. Swift 解析小端 `flt `、大端 `ui8/ui16/ui32`、有符号整数、`sp78` 等 16-bit signed fixed point 和 `fpe2` 等 unsigned fixed point。拒绝错误长度、不合法 fixed-point 位宽、NaN 和 infinity。0 rpm 是有效风扇停转读数。
6. 只读连接复用、单后台队列采样；周期性重试发现传感器，断连后释放旧连接并退避重试。不回显旧值冒充当前值。

项目未暴露 SMC 写命令，没有修改风扇模式/目标转速，没有安装特权 helper，也没有申请 sudo。直接使用本机当前用户权限已完成下列采样。

## 本机真实采样结果

2026-12-12 12:15:11 的 `SensorSampler().sample()` / XCTest 输出：

| 类别 | key / 结果 |
| --- | --- |
| CPU 性能核温度传感器 | `Tp01` 58.7357°C；`Tp05` 58.1336°C；`Tp0D` 59.3841°C；`Tp0H` 58.9382°C；`Tp0L` 58.7526°C；`Tp0P` 58.9909°C；`Tp0X` 57.9958°C；`Tp0b` 57.0761°C |
| CPU 能效核温度传感器 | `Tp09` 59.9384°C；`Tp0T` 58.2100°C |
| CPU 平均温度 | 以上 10 个成功读取的 CPU sensor 算术平均：**58.6155°C** |
| GPU 温度 | `Tg05` 60.0554°C；`Tg0D` 59.1773°C |
| 内存温度 | `Tm02` 48.6875°C；`Tm06` 51.5625°C |
| 电池温度 | `TB0T` 30.8000°C |
| 掌托温度 | `Ts0P` 30.9961°C |
| 风扇数量 | `FNum`：2，类型 `ui8 ` |
| 左风扇 | `F0Ac`：**0 rpm**，类型 `flt `，成功返回并解码为有效 0 |
| 右风扇 | `F1Ac`：**0 rpm**，类型 `flt `，成功返回并解码为有效 0 |

较早在编译负载下采样的 CPU 平均温度为 62.9950°C，之后回落至 58.6155°C，表明真实值随负载变化。只读枚举探针从 `#KEY` 获取到 2181 个 key；已知 Intel key `TC0P` / `TC0D` 在这台 M1 Pro 上返回 key 不存在，不能沿用 Intel 假设。

额外核实 SystemBridge：主物理网络接口 `en0` 可读到 64-bit RX/TX counter；内存总量为 34,359,738,368 byte；真实 OS pressure level=1；电池 80%，已接交流电但当时未充电。网络读一个主物理接口，避免把 `utun/awdl/bridge/lo` 重复求和。

## 统计含义与适用边界

- 显示的 CPU 总温度是 **可读取 CPU 温度传感器的平均值**，不是硬件提供的某个虚构 package key，也不是最高值。原始 sensor 值仍可供详情展示。
- key 名称与物理测点/机型有关。Stats 的温度 key 映射不能自动建立到 `host_processor_info` **逻辑核索引**的对应关系。PulseBar 的每核使用率保留真实逻辑核索引；在缺乏可靠映射时，kind 为 `unknown`。性能核/能效核总数另由 `hw.perflevel*.logicalcpu` 读取；不能根据温度列表顺序猜逻辑核类型。
- 温度测点数量也不应被当作 CPU 核数的唯一来源。机型支持表提供的传感器标签只描述这组已知 key 的测点含义。
- 该读取协议并非 Apple 对第三方 App 提供的稳定公共传感器 API；不同机型、macOS、签名、沙盒与分发渠道可能改变可访问性。当前只验证了本机 M1 Pro、macOS 27.2.1、非沙盒本地 App 的读权限，不承诺 Mac App Store 或所有 Intel/M 系列均可用。
- 部分 key 没有值、类型未知或返回错误时保持不可用，不补虚构温度/转速。0 rpm 与读取失败严格区分。
- HID 路径确实在 iStat 和 Stats 中存在，但这台机器的 SMC 已可满足需要，因此本次没有引入 HID 私有接口。未来机型适配应以实测决定是否增加 fallback。
- 该版本没有风扇控制；所有 SMC 调用只读。

## 验证记录

- `swift build --target MonitorCore`：通过。
- `swift build --target MonitorCoreTests`：通过。
- `xcrun xctest -XCTest MonitorCoreTests.SystemSamplerTests,MonitorCoreTests.SensorDecoderTests .build/out/Products/Debug/MonitorCoreTests.xctest`：本组件 15/15 测试通过（基础采样 10 项，传感器 5 项）。
- 后续复核补充了 malformed fixed-point 位宽断言、临时元数据读取错误负缓存修正与传感器重发现逻辑；`clang -fsyntax-only -Wall -Wextra` 检查 C 桥接通过；独立 Swift 解码检查通过。最终整 App 构建/全部测试由主流程统一执行，避免并行构建冲突。
