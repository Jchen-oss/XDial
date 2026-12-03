# Windows 系统入口

这一版只替换入口适配器。它不选择 DNS、路由或出口，也不把交叉编译或 CI 写成透明接入完成。

## 选型

系统入口用 WFP ALE callout，不用 Wintun。

- 按应用归属必须来自内核分类，不能来自管道客户端自报的 PID、路径或 SID。WFP 在连接分类时给出进程事实。Wintun 只看到数据包，要归属进程仍然得回到 WFP。
- 把流量送进 Wintun 需要平台安装路由和 DNS。那是用户态假路由，不能代替 callout。sing-box 在流进入后仍独占逐流 DNS、路由和转发。
- callout 把原始端点交给既有的 native flow 代际。平台不理解 Line、RuleSet 或 Scenario。

## 签名与安装边界

- callout 驱动、INF 和 catalog 需要 Microsoft 证明签名或 WHQL。证书、私钥和门户凭据不进本仓库。未签名驱动不进本仓库。
- 安装、升级和卸载是独立事务，使用与连接分开的 maintenance.lock。本入口不注册驱动、不添加 WFP 筛选、不改路由、不写 DNS。
- 安装需要管理员权限。服务进程不自行安装 callout。
- 生产端口是 AbsentCallout。签名 callout 不存在时，Probe 和 Install 返回 ingress_unavailable，且不会调用任何变更方法。ingressScope 为 wfp-absent，不能读成流量已被接管。

## 事务

准备候选时旧代际继续承载。提交点先证明防环路，再让新流进入新代际，然后才接管 DNS。DNS 接管失败会恢复旧快照并退回旧代际，不留下半提交。

Underlay 事实变化必须退出旧 DNS 快照，不能把过期快照当成解析器继续用。快照只是不透明事实，ID 不是解析器地址。

停止先拒绝新流，再按 1 秒上界排空，恢复 DNS 快照，最后关闭代际。第二次撤回是空操作。

## 还没有的证据

隔离 Windows 机器上的 TCP/UDP/DNS、防环路和回滚还没有记录。没有这组证据就不能称为透明接入完成。见 [验收缺口](../verification/windows-ingress.md)。
