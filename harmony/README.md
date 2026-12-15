# HarmonyOS ARM64 核心构建验收（03）

复用仓库依赖准备流程，用鸿蒙编译器和临时 Go 工作区构建无 Runtime 补丁的测试动态库。测试入口不进入产品包。

macOS 环境：Go 1.27.1、Go 1.26.5（依赖准备与对照）、OpenHarmony SDK 26.0.1、Android NDK 27.1.12297006。可设置 OHOS_SDK 和 ANDROID_NDK_HOME。

- [ ] 干净检出执行 `bash harmony/scripts/build-core.sh`，生成 `build/harmony/libcheck.so`。Go 或 SDK 版本不符应在编译前失败。
- [ ] 用 hdc 确认目标，在 arm64 模拟器执行 `bash harmony/scripts/check-compat.sh <目标ID>`。
- [ ] 宿主核心筛选测试通过；设备报告 4 个线程各 20 次创建、状态检查和停止，出现 XDIAL_CHECK_OK。
- [ ] 构建前后 Android arm64 的 libbox 测试程序逐字节相同，记录设备类型、版本、哈希和结果。

不验证 Android 运行行为或 VPN 会话。正式 HAP 权限、Node-API 和联网在阶段 04 用真机验收。见[验收记录](../docs/verification/harmony-checkpoint.md)。
