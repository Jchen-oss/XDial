# Windows 服务控制面

本入口把 SCM 生命周期、命名管道准入和共享连接事务放在同一个进程里。它不是 Windows 图形客户端，也没有系统流量接管。

## 当前边界

- 服务只接受 status、connect、switch、disconnect。Profile 由已准入的客户端经有界管道传入，服务不接受文件路径、shell、裸 sing-box 配置、WFP 规则或路由命令。
- 连接意图、epoch、有界重试和迟到回调使用 core/recovery.ConnectionController，与 Linux 服务同源。服务不选择场景、不排序接口、不解析名字。
- 系统入口是 WFP 事务适配器。签名 callout 不在本仓库，所以生产端口固定返回 ingress_unavailable，不创建 WFP 筛选、路由、DNS 设置或 TUN。ingressScope 为 wfp-absent。不能把 status 里的阶段读成系统流量已被接管。见 [系统入口](windows-ingress.md)。
- Underlay 身份只来自接口名、索引、MTU、标志和地址的稳定摘要，范围是 interfaces-only。这里没有默认网关、DNS 服务器或路由度量，也不能据此做转发决定。DNS 接管属于后续入口事务。
- 进程重启生成新的 instance，不恢复连接意图，也不把 Profile 写到磁盘。
- 安装、升级和卸载不是本入口。maintenance.lock 被其他进程独占时，连接和切换返回 maintenance_required；查询和断开不受影响。安装器尚未实现。

## 运行（不注册、不改网络）

策略文件由将来的安装事务写入，本命令不会创建它，也不会向 SCM 注册服务。目录和 policy.json 必须是受保护的普通文件。写权限只允许本服务账号、LocalSystem 和 Administrators；INTERACTIVE、Users 等普通组的写权限会被拒绝。只读权限不会被当成写权限。

policy.json 只有版本、管道名、用户 SID 和登录 SID。未知字段、路由和 DNS 都会被拒绝。

控制台运行：

    xdial-service serve --state STATE_DIR

SCM 启动时使用镜像路径里的同一 --state。服务名是 XDialService。本仓库不注册、不启动、不安装该服务。

## 客户端

管道名和服务账号 SID 必须来自安装事务，不能从管道响应或扫描结果接受。

    xdial-service status --pipe NAME --server-sid SID
    xdial-service connect --pipe NAME --server-sid SID --instance INSTANCE --revision REVISION < profile.json
    xdial-service switch --pipe NAME --server-sid SID --instance INSTANCE --revision REVISION < profile.json
    xdial-service disconnect --pipe NAME --server-sid SID --instance INSTANCE --revision REVISION

Windows 管道的传输码仍是既有的 ok / request_failed。业务码在 payload 的 code 字段，包括 revision_conflict、waiting_network、ingress_unavailable 和 cleanup_required。客户端在发送 Profile 前核对服务进程令牌里的账号 SID。

## 验证

共享事务在非 Windows 主机的 go test ./core/windowsservice 中覆盖：无效 Profile 不触达入口、无签名 callout 时不保留连接意图、切换准备期间不撤回旧租约、瞬时失败走共享重试预算、观察器失败后拒绝连接。WFP 事务另用假端口覆盖提交顺序、DNS 失败回滚、事实变化退出旧快照和停止顺序。

windows-latest 编译服务并运行该包及既有管道测试。交叉编译和 CI 编译都不是 Windows 真机上的安装、连接、切换、透明接入或卸载验收。
