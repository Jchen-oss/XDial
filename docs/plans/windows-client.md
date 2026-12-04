# Windows 客户端交付拆分

2026-12-01。基线是已合入命名管道与 Job 托管的 main。每一段都单独审查，不把交叉编译写成真机验收。

## PR 1：SCM 控制面

已在本变更中实现。

- core/windowsservice 复用 recovery.ConnectionController 的连接、断开、场景切换、状态和有界恢复。场景仍只来自提交的 Profile，不复制自动场景选择。
- cmd/xdial-service 的 Windows 入口区分 SCM 进程和显式 serve。两者都不注册服务、不改系统网络。
- 系统入口适配器当前固定不可用。后续入口必须实现同一 SystemIngress：准备候选时旧租约继续有效，提交后才替换，失败只放弃候选。
- CI 增加 windows-latest 的 vet、测试和服务二进制编译。cmd/xdial 仍含 Unix flock，不能在本 PR 里假装它已是 Windows 客户端。

## PR 2a：WFP 入口事务

只替换入口适配器，不另写路由或 DNS 策略。选型是 WFP ALE callout，不是 Wintun：按应用归属要内核分类，把流量送进 Wintun 会变成平台自己的路由。未签名驱动不进本仓库，也不能用用户态假路由代替。

- 生产端口在签名 callout 缺席时拒绝，不安装筛选、路由或 DNS。ingressScope 为 wfp-absent。
- 进程归属接口不接受管道客户端自报的 PID、路径或 SID。代际规格里没有进程身份。
- DNS 接管和回滚是独立于连接准备的提交步骤。事实变化必须退出旧快照，不能沿用过期解析器。
- 新流在提交点换代；旧流有界排空。停止先拒绝新流，再关闭代际和入口。sing-box 继续独占逐流 DNS、路由和转发。
- 驱动签名、INF 和安装事务仍未实现。验收必须在隔离 Windows 机器上证明 TCP/UDP/DNS、防环路和回滚。没有这组证据就不能称为透明接入完成。

## PR 2b：签名 callout 安装

在 PR 2a 的事务上接入已签名的 callout。证书和未签名驱动都不进本仓库。安装失败只回滚本事务，不启动连接。真机证据齐了才能把 ingressScope 从 wfp-absent 改成可用。

## PR 3：桌面界面

非特权托盘和窗口只调用本服务的四个操作和状态。界面不保存第二套连接状态机，不在本地决定出口或 DNS。场景切换提交新的 Profile，旧连接在服务提交前继续承载。设置和诊断不触发探测。

用户配置库与 macOS / Linux 共用 `XDial Profile Library v1` 信封，密钥留在用户侧。管道名和服务 SID 来自安装事务。当前必须明确展示 `ingress_unavailable`，不能把 CI 或交叉编译写成真机验收。

## PR 4：安装、升级、卸载

独立事务，使用与连接分开的 maintenance.lock。

- 安装写入受保护的 policy.json 和 SCM 注册，失败回滚本事务文件，不启动连接。
- 升级保留用户 Profile 库和准入策略，不恢复连接意图。
- 卸载在勾选删除数据时清理新旧配置；无论是否删除数据，都必须撤销已安装的系统入口。当前没有入口可撤销，卸载事务仍不能跳过这个步骤的记录。
- 安装包形式在该 PR 选定。证书、私钥和描述文件不进本仓库。
