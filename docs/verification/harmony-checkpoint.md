# HarmonyOS 验收记录

对应[交付计划](../plans/harmony-roadmap.md)。PR 01 只交付技术审查与计划，不认定后续阶段已通过。

## 分阶段验收边界

- 03 模拟器：从干净检出复现动态库构建、加载、并发调用和 Android 对照。单列实验 HAP 的网络结果，注明哪些代码未入仓、哪些事件为注入，不代替真机验收。
- 04 真机：用正式最小 HAP 复测网络权限、默认接口与 DNS、无网络启动、网络恢复及 Wi-Fi 和蜂窝下的真实流量。记录系统回调，重新订阅不等于真实断网。
- 05 起：04 通过后再接入系统 VPN。用其他应用的流量验收 Direct 和代理出口，不能用 HAP 自身联网代替。

## 兼容性验收矩阵

先在未引入鸿蒙改动的主线上记录基线，再以相同工具版本、脱敏 Profile 和网络条件复测候选提交。
同步主线后更新对照版本。以下是验收要求，不是已通过的测试结果。

| 变更范围 | 对照检查 | 通过条件 |
|---|---|---|
| 鸿蒙工具链 | 对比构建前后的 Android 原生构建、模块解析和共享源码 | Android 不加载鸿蒙专属链接参数或补丁，共享模块缓存未被改写，原入口仍可用 |
| 共享 Go 接口或依赖 | 核心单测、架构不变量、受影响端构建；分别记录 macOS、iOS、tvOS、Android 及其他调用端 | 原调用无需调整，未启用新能力的配置、返回值和错误路径与基线一致 |
| 外部 TUN | 在普通设备与受限设备上分别验证接口名、MTU、FD 移交、失败清理和重复关闭 | 只有显式声明的目标设备启用兼容路径；其他错误不被吞掉 |
| 网络行为 | 在受影响端复测 DNS、逐流出口、切网、候选失败和恢复中主动断开 | 既有流量路径和恢复语义不变；网络行为不能只靠构建验收 |

记录基线与候选 SHA、命令、环境、实际差异和独立回退步骤。不适用项写明依据，缺设备标为未验证。
必测项未通过时暂停合入；若发现回归，先撤回相关能力与依赖补丁，复跑同一组用例。

## 旧线证据与复测要求

来源：`harmony@36d72ce` 的[设备记录](https://github.com/Jchen-oss/XDial/blob/36d72ce/docs/verification/harmony-checkpoint.md)
及[后台任务记录](https://github.com/Jchen-oss/XDial/blob/36d72ce/harmony/CHANGELOG.md)。下表不计作新线通过。

| 环境 | 已观察到 | 新线必须复测 |
|---|---|---|
| arm64 模拟器 7.0.0.130 | 缺少 VPN 授权组件；取消或约 45 秒超时后退出连接中状态 | 核心网络访问、取消、超时、迟到回调；正常授权与拒绝改用真机 |
| ALN-AL00 双出口 | 浏览器和普通 UDP 有分线路记录 | 来自其他应用的 DNS、TCP、UDP、HTTPS，逐流核对 Direct 与 Shadowsocks；绑定失败不误报成功 |
| 真机断网与场景 | 有断网恢复、扩展退出重建和手动切换记录 | 候选准备期间持续访问；注入提交后保存失败并切网，确认旧回调不能覆盖新会话 |
| ALN-AL00 7.0.0.111 后台 | 空闲约 45–47 分钟后任务暂停，主进程冻结；最长约 80 分钟观察未掉线 | 至少一小时空闲并记录是否实际暂停，另测持续流量、暂停前后回收扩展和回前台恢复 |
| 企业网络 | 有离线规则、握手、蜂窝恢复后企业解析及业务 TLS 记录 | 区分握手成功与业务可达，验证真实出口、超时和取消 |

未观察到掉线不能证明扩展被回收后可自动重建。若无法触发暂停或回收，标为未验证，记录原因。
页面显示、系统 VPN 图标或接口总流量均不能代替逐流出口证据。

## 新线记录格式

每轮在此追加，失败和未验证项也要保留。仅记录脱敏结果，不上传原始 Profile、凭据或内部地址。

- 日期、计划编号、实际 PR、被测提交及同步的主线版本。
- Go、DevEco Studio、SDK、设备型号、系统版本、构建类型和网络条件。
- 构建与安装步骤、操作顺序、预期结果、实际结果及可复查的证据。
- 结论（通过、失败、未验证）、受影响的平台、限制与复测条件。

## 鸿蒙集成分支的 CI 范围

仅对目标为 `cindy/HarmonyOS` 的 PR 判断范围。若合并结果相对目标提交只改动 `harmony/`、
[技术路线](../plans/harmony-client.md)、[交付计划](../plans/harmony-roadmap.md) 或本记录，
CI 保留范围检查和公开内容检查，跳过跨端构建与 Go 全量测试。各阶段的鸿蒙 SDK、设备验收和 03 的
Android 构建对照仍按计划执行。共享代码、依赖、公共脚本、工作流或其他目录有变化时保留全量 CI。

在基线 `bcbcdc3` 上本地执行工作流的路径判断。03（`e6dab53`）、04（`9f77e6d`）分别及叠加时均命中轻量检查。
混入核心、go.mod、其他端、公共脚本、工作流或无关文档，跨目录重命名，或目标提交不符时均保留全量检查。

## 03 · 工具链与模拟器（2026-12-16）

基线 `bcbcdc3`，macOS arm64，DevEco Studio / SDK 26.0.1，OpenHarmony 7.0.0.130 arm64 模拟器。
按[构建清单](../../harmony/README.md)在干净基线副本加入本次源码，执行 `bash harmony/scripts/check-compat.sh 127.0.0.1:5555`。

- Go 1.27.1 生成 AArch64 ELF 共享库，未改 Runtime。改用 Go 1.26.5 构建鸿蒙库或传入错误 SDK 版本时均在编译前拒绝。
- 宿主 config、mobile、libbox 筛选测试通过。模拟器动态加载后 4 个原生线程各创建、检查并停止 20 个未连接实例，返回 XDIAL_CHECK_OK。
- Go 1.26.5、NDK 27.1.12297006：鸿蒙构建前后 Android arm64 libbox 测试程序逐字节一致，本轮 SHA-256 为
  `7036daa4f66cb79668bb829048f0c08d378ef2d02cf46cd0a448b25af04ce717`。未运行 Android 设备测试。

### 实验 HAP（2026-12-15，非本次构建产物）

独立实验基于 `0234bd8`，探针未入仓。Shell 中部分 Socket 操作被拒；带网络权限的模拟器 HAP 中，
Go 原生 DNS、TCP 和 HTTPS 成功。系统提供默认网络与 DNS，ioctl 在查询 DNS 前取得接口索引。
经本地 SOCKS5 入站和 Direct 出站完成 HTTPS 200、UDP 回环与 DNS 转发。停止核心后代理端口拒绝连接。
网络订阅收到系统回调；断网为注入，重新订阅后手动断开意愿阻止了重连。真实切网、真机和系统 VPN 均未验收。

## 04 最小 HAP 与真机（2026-12-16，设备本地时间）

基于集成线 `bcbcdc3` 和待合入的 03 `e6dab53`。Go 1.27.1、DevEco SDK 26.0.1，
ALN-AL00、OpenHarmony 7.0.0.111（API 26），开发者模式无线调试。构建与复测见[操作清单](../../harmony/README.md)。

- `bash harmony/scripts/check-host.sh` 通过。Go 1.26.5 的本地 DNS 和 HTTPS 服务验证 SOCKS5 → Direct。
  DevEco Node 在 Apple Silicon 上执行 80 轮桥接，覆盖非法 JSON、嵌入 NUL、非整数句柄、离线清空、重复释放和已释放句柄。
- SDK 测试签名安装返回 9568257，改用 DevEco 自动调试签名。默认产品改名后重新生成匹配
  `com.xd.xdial.debug` 和手机的描述文件。签名材料在仓库之外或忽略目录内。
- 两个签名 HAP 均只申请 INTERNET、GET_NETWORK_INFO。解包验证 ARM64 核心和桥接库，
  最小包的 XDial 导出仅 Create、Network、Release，验收包额外导出 Verify。
  最小包 SHA-256 为 `df9ca9638552de0089e02c54b5f1e1606f8006838b08b5c935fe708e7ef40906`，
  验收包为 `4c05f843db873a37a0f5a42b9159c7ad90fa0011c5093fd4911b056d928227af`。
- 00:39:36 验收包在手机上经 ArkTS → Node-API → C ABI 完成 80 轮创建、非法 JSON、释放与重复释放检查。
  00:39:37 收到 initial、available、capabilities、properties，Wi-Fi 为 wlan0、索引 43、MTU 1500、两个 DNS，
  地址和 MTU 与 ifconfig 一致。00:39:44 经 Direct 完成 UDP DNS 查询和 TCP/TLS 校验，HTTPS 200。
- 00:40:17 Wi-Fi 断开收到 lost，00:40:18 收到蜂窝 available（rmnet0、索引 10）。
  00:40:29 蜂窝 Direct 的 UDP DNS 和 TCP/HTTPS 通过，HTTP 200。
- 00:40:38 关闭移动数据收到 lost 并显示离线。00:40:50 蜂窝 available，
  00:40:59 恢复 Wi-Fi 收到 available，00:41:01 收到地址变更 properties。
  00:41:22 重新验证 Wi-Fi Direct，DNS/UDP 和 TCP/HTTPS 200。切换前后进程号一致，
  无线调试断开期间由手机端保留记录，未注入事件。
- 00:42:11 至 00:42:45 第二次离线后，系统保留了原进程和历史记录。此段只计断网恢复，
  不计冷启动。随后通过 `aa force-stop com.xd.xdial.debug` 确认进程已退出。

- 00:43:37 新进程在无网络时完成 80 轮生命周期检查，记录 initial 离线。
  00:43:51 收到蜂窝 available，00:43:52 收到 Wi-Fi available，00:44:18 Direct 再次返回 HTTPS 200。
- 覆盖安装最小 Debug 包并启动，页面显示系统默认网络 wifi、wlan0 (#43)、MTU 1500、DNS 2，
  无验收按钮。复跑 03 默认构建入口，libcheck.so 仍只导出 XDialCheckCore 这一项 XDial 接口。
  `make public-content-gate` 与 `git diff --check` 通过。

本轮仅涉及鸿蒙客户端和独立测试。共享核心与其他平台未变。回退可移除本阶段改动并恢复 03 构建入口，
手机上只涉及新 Debug 包，不改旧实验包。应用内验证不涵盖系统 VPN。

## PR05 · 系统 VPN 与 Direct（2026-12-16，设备本地时间）

基线为 PR04 合入提交 `ad19985`。ALN-AL00，OpenHarmony 7.0.0.111，API 26，
Wi-Fi wlan0，ARM64 Debug 包 `com.xd.xdial.debug`。验收配置在设备沙箱单独提供，
仅一个启用的 Direct Line，活动场景默认选择该 Line。操作见[鸿蒙验收说明](../../harmony/README.md)。

- 首次系统授权选择取消，应用收到失败，未出现 VPN 接口。再次请求选择允许。
  缺少 Profile 时启动失败并清理。按 entry 模块的 filesDir 放入配置后继续。
- 01:09:50 真机返回 `ioctl TUNGETIFF: permission denied`。改用现有 SetTunOpener
  复制系统 FD，仅容忍读取名称时的 EACCES。01:11:11 gVisor 在建立端点时又返回
  `unix.Fstat(35,...) failed: permission denied`。两次失败后均观察到 destroyed。
  第二处探测位于依赖内部，外层无法传入设备类型，因此增加仅鸿蒙工作区生效的两个补丁。
- 01:13:16 首次启动成功。华为浏览器显示 example.com 页面，01:13:40 断开，
  核心上行 301953 B、下行 1875719 B。vpn-tun 和扩展进程消失，浏览器可加载 example.org。
- 独立故障副本将 netId 改为 2147483647。首次绑定调用未报错，但无转发。
  加入默认网络一致性检查后，01:16:30 返回 underlay bind failed (101)，
  上下行均为 0，扩展清理完成，未出现 vpn-tun。这验证的是失效网络拒绝路径，
  不代表系统 BindSocket 自身返回了 101。
- 恢复正常签名包，SHA-256 为 `0aaf633497543e1a8c924d382a44fbdbbf6138efbc440e80420b475365000a77`。
  01:16:53 启动，vpn-tun 地址 198.18.0.1/15、MTU 1500。华为浏览器加载 example.net，
  接口 RX/TX 从 7/7 增至 97/98 包，错误和丢包均为 0。01:17:01 断开，核心上行
  24083 B、下行 51064 B。计数含系统后台流量，不作单流归因。
  01:17:11 再次连接后立即断开，启动与停止日志相隔 121 ms，未残留接口或扩展进程。
- 01:18:36 独立副本在系统返回 FD 后将核心移交延迟 5 秒。298 ms 后断开，
  上下行均为 0。超过延迟窗口后未见核心启动、残留接口或扩展进程。
  已恢复上述正常签名包，保留 Debug 验收 Profile，VPN 处于断开状态。
- 宿主 Direct 回环、80 轮桥接生命周期、非法 FD、释放后访问、MTU 覆盖、错误路径
  副本关闭和原 FD 保留测试通过。未应用鸿蒙补丁的 core/config 与 core/libbox
  筛选回归通过。未改共享 Go 源码、Go Runtime 和模块缓存中的依赖源码。

此轮覆盖单台设备上的 Wi-Fi Direct。快速断开时核心已经启动，尚未单独命中
vpn.create 等待期间的取消。API 21、独立 IPv6 可达性、蜂窝、逐流出口、切网恢复、
锁屏和进程回收均未由本轮证明。当前页面只报告系统请求结果，活动会话状态由扩展持有。

## PR06 · Direct 与 Shadowsocks 双出口（2026-12-16，设备本地时间）

基于 PR05 的 `7aac9d1`。设备为 ALN-AL00、API 26、Wi-Fi，流量源为华为浏览器。
同一活动场景默认 Direct，把 192.0.2.6/32 和 example.net 后缀绑定到 Shadowsocks。
临时 AES-128-GCM 服务与 HTTP/STUN 接收端运行在同一台 Mac。
[复测步骤](../../harmony/README.md)使用临时密钥，配置不随包或验收记录分发。

| 时间 | 真机流量 | 接收端观察 |
|---|---|---|
| 01:23:53 | Direct HTTP | Mac 的 18086 端口收到手机源端口 54866 的请求 |
| 01:23:59 | 代理 HTTP | Shadowsocks 收到目标 192.0.2.6:18086，HTTP 接收端看到 Mac 源端口 58695 |
| 01:23:59 | Direct STUN | 手机源端口 34738，事务 544d34614e76744570735245 |
| 01:23:59 | 代理 STUN | 代理收到 192.0.2.6:18086 数据报，接收端看到 Mac 源端口 63302，事务 765372544f54653959354539 |
| 01:26:30–33 | DNS 正常组 | org 的 A、AAAA 经 UDP，net 的 A、AAAA 经 HTTPS，均收到 RCODE 0。代理记录到 1.1.1.1:443 |
| 01:26:56–01:27:01 | 代理端口不可用 | net 的 A、AAAA 均出现 HTTPS 交换失败，未见 UDP 回退。org 的 A、AAAA 仍收到 UDP 应答 |

两张测试页均显示两条 UDP 成功提示。普通包完成 TCP 与 UDP 验收，独立追踪包补充 DNS 证据。
DNS 记录针对合成域名，RCODE 0 不代表存在地址记录。01:27:20 恢复普通 Debug 包和 Direct 配置，
再次连接成功后断开。未残留 vpn-tun，测试代理已停止。

- 普通签名包 SHA-256 为 `3c6e312b76446ac532ebd398805c037bd04f2094a6ae70d027a9b0711bbedee1`。
- DNS 验收签名包 SHA-256 为 `86b853facb317b5ad6677b1657fc4a01c6417cee0cd85fabae6892778861f580`。
- 宿主验证覆盖 Direct 回归、非法配置、同一 Profile 切换活动场景后的 DNS 与路由编译、
  MTU 和描述符边界、80 轮桥接生命周期。未修改共享核心、Go Runtime 或正式依赖补丁。
- 本轮只证明受测设备上的两条实际转发路径，未验证不同公网出口 IP、蜂窝切换或后台恢复。
