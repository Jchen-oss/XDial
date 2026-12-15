# HarmonyOS ARM64 核心构建验收（03）

复用仓库依赖准备流程，用鸿蒙编译器和临时 Go 工作区构建无 Runtime 补丁的测试动态库。测试入口不进入产品包。

macOS 环境：Go 1.27.1、Go 1.26.5（依赖准备与对照）、OpenHarmony SDK 26.0.1、Android NDK 27.1.12297006。可设置 OHOS_SDK 和 ANDROID_NDK_HOME。

- [ ] 干净检出执行 `bash harmony/scripts/build-core.sh`，生成 `build/harmony/libcheck.so`。Go 或 SDK 版本不符应在编译前失败。
- [ ] 用 hdc 确认目标，在 arm64 模拟器执行 `bash harmony/scripts/check-compat.sh <目标ID>`。
- [ ] 宿主核心筛选测试通过；设备报告 4 个线程各 20 次创建、状态检查和停止，出现 XDIAL_CHECK_OK。
- [ ] 构建前后 Android arm64 的 libbox 测试程序逐字节相同，记录设备类型、版本、哈希和结果。

不验证 Android 运行行为或 VPN 会话。正式 HAP 权限、Node-API 和联网在阶段 04 用真机验收。见[验收记录](../docs/verification/harmony-checkpoint.md)。

## 最小 HAP 与真机验收（04）

使用上面的工具链和 DevEco Studio（可设置 DEVECO 指向 Contents）。默认调试产品包名为 `com.xd.xdial.debug`，production 沿用 `com.xd.xdial`。
本地调试签名需匹配包名和目标手机，在 DevEco 中为 `harmony/app` 配置，签名文件留在忽略的
`.sign/` 下。不要提交 DevEco 写入的个人 signingConfigs。没有签名时可构建 unsigned HAP。

- `bash harmony/scripts/build-hap.sh` 构建最小应用，产物在 `harmony/app/entry/build/default/outputs/default/`。
  仅申请 INTERNET 和 GET_NETWORK_INFO，显示系统默认网络。未接入系统 VPN。
- `bash harmony/scripts/build-hap.sh device` 在 `build/harmony/device/app/` 独立组装验收包，输出相对目录同上。
  复用正式桥和网络监听，另加验收页及专用导出。两包使用同一个包名，会相互覆盖。
- 先用 `hdc list targets -v` 确认设备。无线调试可用 `hdc tconn <手机显示的地址和端口>`。
  用 `hdc -t <目标> install -r <已签名的验收包>` 安装，再执行
  `hdc -t <目标> shell aa start -b com.xd.xdial.debug -a EntryAbility`。

在手机上核对启动时的 80 次创建、错误返回和释放。分别在 Wi-Fi 和蜂窝点「验证 Direct」，
对照系统默认接口、索引、地址、MTU 和 DNS。验收流量经临时本机 SOCKS5 入站到 sing-box Direct，
通过系统提供的 DNS 服务器发 UDP 查询，再对返回地址建立 TCP 连接，验证 example.com 的 TLS 证书和 HTTP 200。
验收只测 IPv4 目标。切网期间的结果作废。页面记录仅存于进程内，切到蜂窝后可直接在手机查看。
关闭两种网络，核对 lost 事件和离线状态。离线冷启动后恢复网络，核对 available 和实际网络事实，
再次验证转发。恢复原网络，重连无线调试，覆盖安装不含验收入口的最小包，确认正常启动。

Apple Silicon 上执行 `bash harmony/scripts/check-host.sh`，使用 DevEco 自带 Node 测试桥接和句柄，另以本地 DNS 与 HTTPS 服务验证 Direct 回环。
