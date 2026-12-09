# HarmonyOS 验证包真机回归，2026-12-08

从提交 `863956e` 的独立干净检出运行 `bash harmony/spike/build-hap.sh`。工具链为 Go 1.27.1、DevEco SDK 26.0.1。首次 assembleHap 的 34 个任务全部执行，产物包含 arm64 Go 核心、日志库、Node-API 桥和 C++ 运行库。使用本地调试签名重新打包，安装到 ALN-AL00（OpenHarmony-7.0.0.111）。本次签名包 SHA-256 为 `795e8a6d7fb8fb4699fc24e0445e60a113255e54243c80bd6083fa81169abdb7`。

界面核心自检加载共享库、创建核心、提交网络事实、准备内置远程规则 Profile 并停止，结果 PASSED。Direct VPN 的第一个会话贯穿前三段网络。每段发起带新查询参数的 HTTPS 请求，并经 198.18.0.2 查询一个全新的域名。

| 网络 | 百度 HTTPS | example.com HTTPS | 隧道 DNS |
|---|---|---|---|
| 蜂窝 | 200，368 ms | 200，1385 ms | A，237 ms |
| 切至 Wi-Fi | 200，117 ms | 200，529 ms | A，284 ms |
| 切回蜂窝 | 200，276 ms | 200，1508 ms | A，202 ms |
| 断开 VPN 后 | 200，74 ms | 200，1097 ms | — |

第二次建立 Direct VPN 后，新域名查询返回 A 记录（295 ms），随后成功断开。设备最终恢复蜂窝联网、Wi-Fi 关闭。两站请求均来自验证应用的界面进程。本轮覆盖 Direct 与切网恢复，其他应用经 Direct 和代理双出口分流仍待独立验收。

## 华为浏览器双出口，2026-12-08

ALN-AL00 的系统浏览器（com.huawei.hmos.browser）发起 IPv4 HTTP 请求。使用同一验证包核心及临时 Profile：活动 Scenario 为 dual，默认 Line 为 Direct，手动 CIDR 规则把 192.0.2.42/32 绑定到 Shadowsocks。手机与测试 Mac 使用同一 Wi-Fi。代理仅允许访问本次回显端点，将该文档地址映射到 Mac 的第二个 HTTP 监听端口。

| 浏览器请求标记 | 接收端与代理侧记录 |
|---|---|
| /xdial-lan-direct-1 | 端口 28441 返回 200，TCP 来源为手机 Wi-Fi 地址 |
| /xdial-lan-proxy-1 | 代理收到去往 192.0.2.42:28442 的加密连接，转发至回显端口 28442。该端口返回 200，TCP 来源为 Mac 的代理出口地址 |
| 停止代理后的新请求 | Direct 新标记仍返回 200。代理目标的新标记未到达回显端点 |

证据为同一 VPN 会话中的局域网出口观测。Direct 目标与手机在同一网段，本轮未记录该请求在核心内部的逐流 Line 标签。临时端口规则曾在配置准备阶段被拒，以上结果均来自改用手动 IP 规则后的会话。设备已覆盖安装回原基线签名包，测试端点已关闭。

## 双线路核心出站日志复测

ALN-AL00 使用同一 dual Scenario。验证包仅在测试期间开启 sing-box 的 info 文件日志。原局域网回显目标在 14:54:36（北京时间）收到带唯一标记的浏览器 GET 并返回 200，日志中没有该目标端口的 Direct 记录。临时增加该目标的 /32 VPN 路由后重测仍得到 200，仍缺少 Direct 标签。局域网结果只证明可达。

恢复原 VPN 路由后，在同一个 VPN 会话中使用华为浏览器分别访问公网 HTTPS 和代理回显目标。核心日志时间为 UTC：

    06:57:33 INFO outbound/direct[direct]: outbound connection to 223.5.5.5:443
    06:57:37 INFO outbound/shadowsocks[proxy-proxy]: outbound connection to 192.0.2.42:28442

前一请求访问 /resolve?name=example.com，浏览器显示 Status 0 和两个 A 记录。后一请求的唯一标记 /xdial-final-control 在同秒由接收端记录，来源为代理出口且返回 200。测试后断开 VPN、恢复基线验证包并停止临时服务。

## 出站绑定失败与恢复（ALN-AL00）

临时验证包使用应用实际 filesDir 中的标记控制原生绑定回调。在调用 OH_NetConn_BindSocket 前注入 ENETUNREACH。同一 Wi-Fi、同一 VPN 会话、同一 Shadowsocks 目标，华为浏览器每轮发起带不同路径的新请求。以下为北京时间。

| 时间 | 标记 | 观测 |
|---|---|---|
| 15:10:37 | xdial-bind-base-11 | 接收端返回 HTTP 200 |
| 15:10:40 | xdial-bind-fail-12 | sing-box 对 proxy-proxy 的拨号记录两次 ohos: socket protection denied。浏览器显示网站暂时无法打开，接收端没有该标记 |
| 15:11:06 | xdial-bind-recover-13 | 移除故障标记后，接收端返回 HTTP 200 |

首次尝试使用硬编码的标记目录，未触发故障。上表取自修正目录后的完整复测。覆盖已注册回调返回错误的 TCP 拨号；回调缺失是独立路径。测试后断开 VPN 并恢复基线包。

## 绑定回调注册失败（ALN-AL00）

鸿蒙原生桥在创建 Go 核心时提交本次会话的出站绑定回调。注册错误会通过配置准备结果上报，发生在系统 TUN 创建之前。

2026-12-08 使用临时 HAP 将原生桥传给 xd_create_bound 的参数改为 nullptr。15:20:17（北京时间）点击连接，VPN 状态记录 socket binding callback not registered，随后记录 onDestroy 和 vpn destroyed。该次启动没有 vpn.create fd 或会话启动记录。

覆盖安装同源正常包后，15:20:36 的连接获得 TUN fd 并启动成功。百度和 example.com 均返回 HTTP 200，断开后应用内核心自检通过。真机保留正常包。

## 普通 UDP 双出口（ALN-AL00，2026-12-08）

华为浏览器在同一 dual Scenario 和 Wi-Fi VPN 会话中顺序发起两个 WebRTC STUN Binding 请求。页面经 USB 加载，两个 STUN 请求均使用 IPv4 UDP。验证包基于 b647a6d，临时启用核心调试日志及双线路 Profile。

| Line | 手机核心日志（UTC） | 浏览器回包证据 |
|---|---|---|
| Direct | 07:29:01，连接 1892541910 先记录 sniffed packet protocol: stun，再记录 outbound/direct[direct]: outbound packet connection | 目标为公网 STUN 端点 111.206.174.2:3478。07:29:02 浏览器产生 UDP srflx 候选，映射端口 47504 |
| Shadowsocks | 07:29:02，连接 3900951488 记录 outbound/shadowsocks[proxy-proxy]: outbound packet connection to 192.0.2.42:28442 | 代理收到该目标的 UDP 会话。受控 STUN 端点记录事务 476259326755544b6372615a，回送按事务生成的映射端口 38274。浏览器报告同一端口 |

Direct 使用公共服务，核对依据为浏览器配置的目标、同一核心连接编号的协议与出站记录，以及浏览器收到有效响应后生成的 srflx 候选。Shadowsocks 另外核对了服务端事务和响应值。验收结束后断开 VPN、恢复正常签名包，关闭临时端点并移除页面加载用的 USB 转发。

### UDP 双出口后的自动化回归

在干净检出的 a211a53 上使用 Go 1.26.5 执行 `make test`，退出码为 0。gVisor TUN 多目标 UDP、Direct 端点无关映射、IPv4/IPv6、VPN bridge 多目标转发与 socket 保护用例全部通过。

本轮有三项条件跳过。真实订阅和 Surge 导入用例缺少本地样本，非 Darwin 的底层 DNS 回退用例在 macOS 上跳过。上述 UDP 关键用例均实际运行。

## 完全断网后的恢复与手动断开（ALN-AL00，2026-12-08）

使用手机已装的验证包，从界面启动 Direct VPN。通过 USB HDC 读取接口及 IPv4 路由，通过界面发起新域名的隧道 DNS 查询和带新参数的 HTTPS 请求。以下时间均为设备 UTC。

| 场景 | 操作与观测 | 结果 |
|---|---|---|
| 断网期间保留 TUN | 飞行模式下单独打开 Wi-Fi。08:14:14 会话启动，关闭 Wi-Fi 后，08:14:20 和 08:14:28 均只见 lo 与 vpn-tun。重新打开 Wi-Fi，08:14:34 已有 wlan0 和 vpn-tun，全程未再点击连接。新查询 xdprobe-1796717674969328731.badssl.com 经 198.18.0.2 在 101 ms 内返回 A 记录，百度与 example.com 分别在 95 ms、1337 ms 返回 200。 | 通过，原会话恢复收发。 |
| Wi-Fi 恢复途中手动断开 | 同一会话再次关闭 Wi-Fi，08:14:58 只有 lo 与 vpn-tun。08:14:59 开启 Wi-Fi，路由表尚只有 vpn-tun，此时点击「断开」。界面返回 stopVpnExtensionAbility: ok，扩展同秒记录 onDestroy。08:15:03 与 08:15:25 均已有 Wi-Fi 路由且无 vpn-tun。 | 通过，手动断开后观察 26 秒，VPN 未自行重连。 |
| 断网期间 TUN 消失 | 另一轮从普通 Wi-Fi 下已验证 DNS 与两站 HTTPS 的 Direct 会话开始。打开飞行模式并关闭 Wi-Fi，08:13:33 只见 lo。重新打开 Wi-Fi 后，两站 HTTPS 返回 200，但隧道 DNS 查询超时；截至 08:14:04 仍无 vpn-tun。08:14:13 才手动启动下一会话。 | 未通过，在观察窗口内未自动重建 VPN。该次采样无法区分哪个操作触发 TUN 消失。 |

测试结束后已退出飞行模式。08:15:46 控制中心恢复显示 Wi-Fi 和卡 1 数据，两张 SIM 均显示运营商，设备无活动 VPN。

## VPN 扩展退出后的隧道重建（ALN-AL00，2026-12-08）

前次失败时段的系统日志包含 VPN 扩展的 LowMemoryKill 记录。再次切换飞行模式并关闭 Wi-Fi 时，扩展和 TUN 仍可能保留。为稳定覆盖进程退出路径，以下两轮使用临时签名验证包：扩展在观测到断网后主动退出进程。故障注入只在本地构建副本中加入。主应用进程持续运行，两轮均在飞行模式下以 Wi-Fi 作为唯一外网。时间为设备 UTC。

| 场景 | 真机记录 | 结果 |
|---|---|---|
| 扩展退出后恢复 Wi-Fi | 08:49:15 扩展 PID 23339 退出。08:49:19 IPv4 路由表为空，无扩展 PID。开启 Wi-Fi 后未点击连接，08:49:23 主应用记录重启请求，扩展再次记录会话启动。08:49:30 出现 PID 24107 和 vpn-tun 路由。向隧道 DNS 查询新的 xdprobe-1796719775625582692.badssl.com，282 ms 返回 A 记录；百度和 example.com 分别在 131 ms 和 1068 ms 返回 HTTP 200。 | 通过，新扩展重建 TUN 并恢复收发。 |
| 恢复途中手动断开 | 08:49:51 第二个扩展退出。08:49:55 开启 Wi-Fi，路由表仍为空，立即点击「断开」，界面返回 stopVpnExtensionAbility: ok。08:50:01 和 08:50:23 均已恢复 Wi-Fi 路由，无 vpn-tun，末次采样无扩展 PID。 | 通过，观察 28 秒未发生重连。 |

故障注入包 SHA-256 为 753b2d6b556ae080ca1425259f1046151fc4e57b513413195e6ed78098acdeaf。复测结束后覆盖安装无注入的正常签名包（SHA-256 为 210338445866e4c68742975924f79e6780a58ae8e3e8060a8877c1903214c30a）。正常包建立 TUN 后，新域名查询 117 ms 返回 A 记录，百度和 example.com 分别在 139 ms 和 1625 ms 返回 HTTP 200，手动断开后系统移除 TUN。已退出飞行模式，恢复 Wi-Fi、蜂窝设置和原息屏超时。本次验收覆盖主应用进程可执行恢复检查、VPN 扩展被单独回收的场景。

## 阶段 4 · 本地导入和场景切换（2026-12-09）

arm64 鸿蒙模拟器上，通过系统文件选择器导入含两个 Direct 场景的本地 JSON，再导入 157671 字节的配置。两次均显示导入成功。通过场景菜单从 Stage Four A 切到 Stage Four B，强制结束应用后重新启动，界面仍显示 Stage Four B。上述操作覆盖 HUKS 密钥生成、分块加解密、覆盖保存和重新读取。

Debug HAP 在 Go 1.27.1 与 DevEco SDK 26.0.1 下构建。Go 1.26.5 的完整 make test 通过，包含候选准备期间保留原 TUN、提交后切换及取消候选保留原实例的用例。模拟器缺少系统 VPN 授权组件，未能建立 VPN。ALN-AL00 原本地签名配置链接已失效，本轮未覆盖安装真机。阶段 4 仍待真机验证旧场景在准备期间和失败后的新请求，以及成功提交后的目标出口。

### 阶段 4 真机验收补录（ALN-AL00，2026-12-09）

恢复 DevEco 本地调试签名后覆盖安装阶段 4 HAP，SHA-256 为 b72a371339146a1b934fe7ba99616e3fce18c4688183574f89eb665623b9d496。通过系统文件选择器导入包含 Direct、Shadowsocks 定向规则和失败候选的测试 Profile。手机经局域网直连测试服务的首次尝试没有接收记录，后续通过 USB 转发将手机上的代理端口接到 Mac 的受控 Shadowsocks 服务。华为浏览器仍向测试目标发起 HTTP 请求，由活动场景裁决线路。以下时间为北京时间。

| 验收项 | 观测 |
|---|---|
| 成功提交 | Direct 下百度和 example.com 均返回 200。12:28:32 切换成功，12:28:33 代理收到对测试目标的连接，接收端记录浏览器唯一标记 xdial-usb-success 并返回 200。 |
| 候选失败 | 12:28:46 扩展记录候选配置准备失败，界面仍为 S4 Proxy。12:29:12 浏览器重新请求，接收端记录 xdial-after-failure 并返回 200。 |
| 提交前仍可收发 | 仅在本地临时验收包内将准备就绪到提交之间延长 15 秒。由 Proxy 切回 Direct 时，12:30:16 扩展记录候选就绪，12:30:17 浏览器经旧代理访问 xdial-confirmed-in-window 返回 200，12:30:31 扩展记录提交成功。此轮直接覆盖候选已就绪、尚未提交的窗口。 |

覆盖装回无延迟的原阶段 4 签名包后，重启显示已选 S4 Direct，新建 VPN 后两站 HTTPS 均返回 200。结束时断开 VPN，核实系统已移除 TUN，清理临时代理、USB 转发及测试用活动 Profile，恢复原息屏设置。
