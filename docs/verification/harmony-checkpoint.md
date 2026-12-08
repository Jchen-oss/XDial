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
