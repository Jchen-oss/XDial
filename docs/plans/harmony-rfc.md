# [RFC] 为 XDial 增加 HarmonyOS 原生支持

> 本文收录 [xindong/XDial#154](https://github.com/xindong/XDial/issues/154) 提交时的提案，验证进度对应 [PR08](https://github.com/Jchen-oss/XDial/tree/de2df4af19284b6758c3482b97cf45af83a1999e)。讨论与决定以原 Issue 为准，后续验证见[验收记录](../verification/harmony-checkpoint.md)。

## 背景

希望为 XDial 增加 HarmonyOS 原生支持。目前已在个人 Fork 中完成核心功能的真机验证，希望与维护者讨论技术方案及后续合入的可行性。

## 技术方案

遵循现有项目架构，最大程度复用共享 Go 核心，保持各平台网络行为一致。

| 模块 | 实现方式 |
|---|---|
| 原生界面 | ArkTS / ArkUI |
| 系统 VPN | VPN Extension Ability |
| Native 桥接 | Node-API / C ABI |
| 配置与连接管理 | 复用 XDial Go 核心 |
| DNS、路由及转发 | 复用 sing-box |
| 编译工具链 | OHOS Clang + Go ARM64 |

使用 OHOS 原生工具链，复用 Go 的 `android/arm64` 编译目标，通过独立的 `harmony` Build Tag、Go Workspace 和构建目录实现隔离，无需修改 Go Runtime。

## 对现有平台的影响

以不影响现有平台为前提，鸿蒙实现主要集中在独立的 `harmony/` 目录。

- 现有各平台业务源码及共享 Go 核心运行代码未修改。
- `go.mod`、`go.sum` 保持不变。
- 公共构建脚本仅增加显式的 `--harmony` 入口。
- 现有平台无需引入鸿蒙 SDK 或调整构建参数。

由于 HarmonyOS 对系统 TUN 文件描述符存在访问限制，目前需要对 `gVisor` 和 `sing-tun` 增加少量兼容补丁，仅在鸿蒙独立构建工作区生效。

已验证鸿蒙核心构建前后的 Android ARM64 libbox 测试程序逐字节一致，完整跨平台回归将在正式合入前补充。

## 当前进度

已在 HarmonyOS 真机（ALN-AL00，API 26）完成以下阶段性验证：

- [x] Go 核心动态库及原生应用桥接
- [x] 系统 VPN 授权及 TUN 接入
- [x] Direct / Shadowsocks 双出口分流
- [x] TCP、UDP 及 DNS 分流
- [x] Wi-Fi 与蜂窝网络切换、断网恢复
- [x] 跨进程会话同步及前台异常恢复

后续将继续完善后台稳定性、Profile 管理、场景切换、原生界面及跨平台兼容性验证。

## 参考实现

- [HarmonyOS 开发分支](https://github.com/Jchen-oss/XDial/tree/cindy/HarmonyOS)
- [技术架构方案](https://github.com/Jchen-oss/XDial/blob/cindy/HarmonyOS/docs/plans/harmony-client.md)
- [分阶段交付计划](https://github.com/Jchen-oss/XDial/blob/cindy/HarmonyOS/docs/plans/harmony-roadmap.md)
- [真机及兼容性验收记录](https://github.com/Jchen-oss/XDial/blob/cindy/HarmonyOS/docs/verification/harmony-checkpoint.md)

## 希望讨论的问题

@dashhuang 想请你评估以下两个问题：

1. 项目是否愿意接受 HarmonyOS 原生客户端支持？
2. 在不影响现有平台的前提下，当前技术方案及分阶段提交 PR 的方式是否可行？

本次 RFC 主要征求技术方向及架构方面的意见，后续实现可根据维护者的建议进行调整。

欢迎讨论，感谢！
