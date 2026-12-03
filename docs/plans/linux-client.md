# Linux 桌面客户端交付

2026-12-03；基线 `origin/main` `ac5bee8`。这是交付顺序，不是已完成声明。
PR 1 已合入 #84。新的桌面表面和原生解析入口都需要维护者审查后才能当作产品行为已经确定。

目标是可安装、能连接、能切换场景、版本可核验的 Linux 桌面客户端。
平台只上报网络事实、执行已有服务事务并展示状态。sing-box 仍独占 DNS、路由和转发。
Scenario 仍是用户流量的唯一绑定点。安装、连接、场景切换保持各自的事务。
不复制第二套路由或自动场景决策，不改写 `/etc/nsswitch.conf`，也不在共享宿主上安装会接管路由或 DNS 的服务。

## 已有基线

- `cmd/xdial-service` 与 `core/linuxservice` 已提供 root 服务、Unix seqpacket（`SCM_CREDENTIALS` / `SO_PEERCRED`）和 instance/revision。
- IPv4 TCP/UDP TProxy、捕获 journal、受保护的 systemd-resolved stub、安装/升级/移除事务已有来宾证据。
- 服务不保存 Profile 明文。普通用户通过控制接口提交运行时 Profile，不提交路径、shell 或裸 sing-box 配置。
- `hosts: files dns`（以及允许的 mdns 模块）加标准 resolved stub 时，服务可以连接。
- `nss-resolve`、未知 NSS hosts 模块和 nscd 仍返回 `unsupported_native_resolver_ingress`。这是调用者身份边界，不是可跳过的配置项。PR 2 只增加私有入口协议；生产连接仍把 `frontReady` 固定为 false。
- 本机 Ubuntu 24.04 的 hosts 行是 `files mdns4_minimal [NOTFOUND=return] dns`，`resolv.conf` 指向 resolved stub，当前准入允许这条路径。不能据此声称所有 Ubuntu 24.04 或 Fedora/Arch 的默认 NSS 已适配。Fedora/Arch 的既有验收明确使用 `hosts: files dns`，没有覆盖默认 `nss-resolve`。

## 为什么第一批不是解析器或安装包

默认发行版解析器是 Fedora/Arch 以及任何启用 `nss-resolve` 的系统上的连接拦路虎。正确做法是带内核调用者身份的原生入口，而不是改系统 NSS，也不是把共享进程的查询当成原应用。
改变已写明的拒绝行为需要隔离来宾证据。当前工作机没有 QEMU，也不能在宿主上安装捕获服务，所以 PR 2 只交付协议和准入契约，不改生产拒绝，也不能诚实地把默认 NSS 写成已可连接。

安装包要包的是用户能打开的客户端加上已有服务。先打一个仍没有桌面控制面的包，不能形成可用闭环。
解析器、安装包和界面没有类型依赖，但可用闭环的顺序是：先有不越权的用户控制面，再让默认 NSS 能连接，再把两者打成可升级的包，最后在隔离来宾里做安装/连接/切换/升级/卸载。

## 拆分

| 顺序 | 内容 | 独立验收 | 明确不做 |
|---|---|---|---|
| PR 1 | 非特权桌面控制面：共享配置库、服务 IPC、托盘和主窗口 | 已合入 #84。单测；不安装服务、不改宿主网络 | 不改 NSS 准入，不打安装包，不自动连接 |
| PR 2 | 调用者可归因的原生解析入口 | 协议单测；隔离来宾才声称发行版默认 NSS 可用 | 不改 `/etc/nsswitch.conf`；nscd 继续拒绝；不因私有套接字放行生产连接 |
| PR 3 | `.deb` / `.rpm` / Arch 包与构建 | 包内容、脚本和 CI 构建；安装/升级/卸载只在隔离来宾 | 不在 CI 或共享宿主上启动捕获 |
| PR 4 | 离线规则缓存导入与在线资源事务 | 现有编译器拒绝路径加事务测试 | 不把用户路径交给 root |
| PR 5 | AnyConnect / Tailscale 套接字与冷资源租约 | 沿用现有协议边界的契约测试 | 不用普通代理冒充企业 VPN |
| PR 6 | IPv6 透明捕获 | 与 IPv4 相同的捕获事务证据 | 不在宿主启用 |

PR 1 之后可以并行准备 PR 2 的设计和 PR 3 的打包脚手架，但不能把未经验收的 NSS 准入放进安装包并称为可连接。

## PR 2 行为

`core/linuxingress` 提供两件还没有接到生产连接上的东西。

- `Admit` 只根据调用者给出的 hosts 文本、front 是否已是应用实际入口、以及 nscd 是否存在做判断。它不读也不写 `/etc/nsswitch.conf`。nscd 永远拒绝。`resolve` 只有在调用者明确给出已安装的 front 时才允许；未知模块仍然拒绝。`files` 加 `dns` 不需要这个 front。
- `Listen` 只在调用者给出的私有目录里绑定固定名 `xdial-nss.sock`。`/run/systemd`、`/etc`、`/usr`、`/proc`、`/sys`、`/run/nscd`、`/dev`、`/boot`、符号链接、其他用户可写的目录和已有套接字都拒绝，并且不删除已有套接字。每条查询同时核对 `SO_PEERCRED` 与 `SCM_CREDENTIALS`，两者不一致就关闭连接。载荷使用 `DisallowUnknownFields`，客户端不能自报 UID/PID。应答只有 `attributed`、`resolution_not_delegated` 或 `rejected`，不返回地址。

`xdial-service` 的 `apply` 仍调用 `resolverIngressReady`，后者固定以 `frontReady=false` 调用 `Admit`。私有目录里能绑定套接字，不能当成发行版默认 NSS 已经可用，也不能把未经验收的放行写进安装包。没有隔离来宾证据时，不写 Ubuntu/Fedora/Arch 已连接通过，也不在共享宿主上安装会接管路由或 DNS 的服务。

下一步仍是多发行版打包。打包不能把这个协议描述成默认 `nss-resolve` 已可连接。

## PR 1 行为

用户进程拥有 `~/.xdial/configuration/profiles.enc`。信封与 macOS 相同：AES-256-GCM，12 字节 nonce、密文、16 字节 tag，附加数据 `XDial Profile Library v1`。32 字节密钥放在该用户的 Secret Service（schema `com.xd.xdial.configuration`，account `profile-library-key-v1`），对应钥匙串 service/account，不写在密文旁边。内核 keyring 只缓存本次启动读到的密钥，不是唯一副本。Android 的密钥库和附加数据不同，不能互解。密钥不能跨机器复制时，只保证同一 Linux 用户上的各个版本共用这一份库。

文件锁、读入时的密文摘要和损坏拒绝与现有共享库规则一致。读不懂的库不会被空库替换。服务重启后的新 instance 不自动重连。

客户端只调用已有的 `status` / `connect` / `switch` / `disconnect`，固定核对服务 UID 0，并带上 status 返回的 instance 与 revision。冲突时重新读取并再试一次。断开不提交 Profile。选择场景时，未连接只保存选择；已连接走 `switch`；服务仍在等待网络、核心尚未起来时，用新的运行时 Profile 再次 `connect`，以替换已保留的连接意图。`invalid_state` 时改用另一种已有操作再试一次，不增加服务端操作。

界面是托盘加主窗口：状态、场景列表、连接/断开、导入用户选中的 Profile 文件。导入只在用户进程读文件，不把路径交给服务。启动不连接。退出界面不断开服务。没有速率采样接口时不显示伪造速率。自动场景仍不在这一批复制。

构建只链接 `libdl`，运行时再加载系统已安装的 GTK 3 和 Ayatana AppIndicator。这样默认 `go build` 不需要 GTK 头文件，也不会在没有这些库的机器上假装界面可用。`xdial-desktop probe` 只创建控件并退出，不连接服务，也不调用 `gtk_main`。

## 验证边界

- 单测覆盖配置库往返、篡改拒绝、摘要冲突、场景选择不误连、IPC 的 instance/revision、过大 Profile 在拨号前拒绝。
- `xdial-desktop probe` 只证明本机能加载界面库。它不是连接、切换或安装验收。
- 不在本机安装 `xdial-service`，不修改宿主 nftables、路由或 DNS。
- 隔离来宾验收留到对应 PR，并继续复用 `scripts/linux-vm/`。没有来宾证据时不写“已在 Ubuntu/Fedora/Arch 连接通过”。
