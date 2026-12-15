# HarmonyOS 接入前的共享核心基线（计划 02）

2026-12-15，基线 `0234bd8`，macOS arm64、Go 1.26.5、Android NDK 27.1.12297006。
只增加测试，不引入鸿蒙编译标签、SDK、运行时补丁或新的网络策略。

| 调用端与入口 | 要保留的行为 | 对照用例 |
|---|---|---|
| 桌面 TUN 配置 | MTU 9000、system 栈、自动路由且不强制严格路由 | TestTUNCompatibilityDefaults/desktop |
| iOS / tvOS 的 NetworkExtension 配置 | MTU 4064、gVisor，不生成桌面路由字段 | TestTUNCompatibilityDefaults/network-extension、TestGenerateNEMode |
| Unix 外部 TUN 打开 | 缺失 FD、普通管道不能作为 TUN；打开失败后原 FD 仍归调用方 | TestTUNCompatibilityRejectsMissingFD、TestTUNCompatibilityRejectsPipeAndPreservesOwner |
| Android 和移动端网络事实 | 保护回调随候选会话保留，受限查询沿用宿主事实 | TestSocketProtectionSurvivesPlatformOwnership、TestHostInterfaceFactsSurviveRestrictedGoInterfaceLookup |
| 共享 DNS 与路由 | 企业解析失败不能回退公网，规则随场景生效 | TestMobileDNS、TestEnterpriseDNSTimeout、TestINV 系列 |
| 场景与连接事务 | 手动操作优先，候选失败时原隧道仍可用 | TestManualOverride、TestTUNHandover 系列 |

## 复测

在干净基线和候选检出中分别执行以下命令。两次使用相同 SDK、Go 版本和构建参数。

```bash
export GOTOOLCHAIN=go1.26.5 GOFLAGS=
bash scripts/prepare-patched-go-mod.sh
export GOWORK="$PWD/build/patched-go/xdial.work"
go test -tags with_gvisor,with_utls,xdial_omit_tailssh -count=1 -v -run '^Test(INV|GenerateNEMode|SocketProtection|PlatformNetworkInterfaces|TUNHandover|Picker|ManualOverride|AutomaticBounce|HostInterfaceFacts|MobileDNS|EnterpriseDNSTimeout|AndroidPreparation|UnderlayInterfaceBinding|TUNCompatibility)' ./core/config ./core/mobile ./core/libbox
```

Android 在 macOS 上使用 NDK 的 ARM64 编译器。设置 `ANDROID_NDK_HOME` 指向上述 NDK 根目录。

```bash
export GOOS=android GOARCH=arm64 CGO_ENABLED=1
export CC="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android24-clang"
tags=with_gvisor,with_utls,mobile_no_tailscale,http2legacy,netgo,osusergo
go build -trimpath -buildvcs=false -tags "$tags" -o build/libbox.a ./core/libbox
shasum -a 256 build/libbox.a
go test -c -trimpath -buildvcs=false -tags "$tags" -o build/libbox.test ./core/libbox
```

## 实测结果与限制

- 宿主机筛选的顶层用例由 49 项增至 52 项，全部通过。新增三项分别覆盖配置、无效 FD 和调用方所有权。
- Android ARM64 的 libbox 非测试归档经 `cmp` 比较一致，SHA-256 为 `227f6870dbf38a363bab82a3a3ce56b385b3256fb89af95b8d9ee387c0312ec8`。候选测试程序交叉编译通过。
- 归档对照不等于 APK 或设备验收。未运行移动端真机、系统 VPN 或完整客户端；仅验证 macOS 宿主行为和 Android 编译，不能据此判定所有平台兼容。
- 后续引入鸿蒙工具链时，在同一检出内于鸿蒙构建前后重复 Android 对照。若默认配置、FD 所有权或产物出现未解释差异，先暂停合入，移除本次适配后重复验证。
