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
  仅申请 INTERNET 和 GET_NETWORK_INFO，显示系统默认网络。05 起增加系统 VPN 入口，见下文。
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

## 系统 VPN 与 Direct（05）

使用 Debug HAP 和已授权的测试手机。当前扩展需要 API 22 起提供的进程保护能力。
复测 05 时使用仅含 Direct Line、无规则集的验收 Profile。Profile 由验收环境提供，
首次安装不会自动写入配置。安装后可从设置选择「使用直连配置」或导入本地 JSON。

```sh
bash harmony/scripts/build-hap.sh
hdc -t "$target" install -r harmony/app/entry/build/default/outputs/default/entry-default-signed.hap
hdc -t "$target" shell aa start -b com.xd.xdial.debug -a EntryAbility
```

1. 在右上角设置点「导入配置」。记录默认网络和已有 VPN。轻触拨盘后取消授权，检查没有新增 vpn-tun。再次连接并允许。
2. 用 `hdc -t "$target" shell hilog -T XDialVPN -z 20` 核对启动结果。主应用只显示请求结果。
   用 `hdc -t "$target" shell ifconfig vpn-tun` 核对地址、MTU 1500 和收发计数。
3. 在其他应用打开新网址，对照收发计数。断开，检查核心流量增量、接口消失和另一个新网址可用。
   复测重复连接与断开。扩展进程可能在 destroy 的异步回调之前退出，应以系统接口和实际联网为准。
4. 仅在独立验收副本中把准备参数 netId 改成与实际网络不同的正数。
   核对绑定报错、未创建隧道，再覆盖安装原始 Debug 包。不要在业务设备上注入故障。

扩展先保护进程并采集默认网络，再经共享核心准备配置和验证绑定。系统保留原始 FD，
适配器为 sing-tun 复制 FD。仅来自系统 VPN 的设备允许 TUNGETIFF 返回 EACCES。
在独立临时工作区内，sing-tun 将设备标识传给 gVisor，后者只对标识明确且 Fstat 返回
EACCES 的设备按非套接字处理。其他描述符与其他错误按原路径处理。鸿蒙以外的构建
不应用 `patches/harmony`。系统开放这两项查询或依赖提供等效能力后，分别撤去对应适配并复测。

## Direct 与 Shadowsocks 双出口（06）

沿用 05 的安装与授权步骤。在设置点「导入配置」加载配置。
验收只使用临时配置，支持 Direct、Shadowsocks 和手动规则。配置文件包含明文测试密钥，
请使用独立测试设备，不要导入业务账号。域名和 CIDR 的绑定、DNS 和转发均由共享核心编译和执行。

在同一 Wi-Fi 下设置 `lan` 为 Mac 的局域网 IPv4 地址，`target` 为手机的 hdc 目标。
在仓库根目录构建普通包后，启动只允许测试目的地的服务。服务运行 15 分钟，退出时移除临时配置。

```sh
GOWORK="$PWD/build/patched-go/xdial.work" GOTOOLCHAIN=go1.26.5 go build -tags harmony -o build/harmony/egress ./harmony/tests/egress
build/harmony/egress "$lan" build/harmony/split.json
```

将 `build/harmony/split.json` 临时传到测试手机，按 05 的步骤导入，删除手机上的源文件后连接 VPN。

- 用系统浏览器依次打开 `http://<Mac 的局域网 IP>:18086/probe` 和 `http://192.0.2.6:18086/probe`。
  后者是文档保留地址，只有测试代理把它转到同一个接收端。核对 HTTP Host 和 TCP 对端，
  分别为手机和 Mac。每页还会用两个 WebRTC 连接发送 STUN 探测，核对 UDP 对端、
  事务编号和页面上的两条成功提示。代理端同时应记录解密后的 TCP 和 UDP 目标。
- DNS 核验使用 `bash harmony/scripts/build-hap.sh egress`，签名产物在
  `build/harmony/egress-test/app/entry/build/default/outputs/default/`。断开后覆盖安装并重连。
  独立 Go overlay 观察 sing-box 同步和异步 DNS 交换，只记录测试后缀代号、时间、类型、
  传输和返回码。普通包和 04 验收包均检查不含该追踪入口。
- 用浏览器访问 `http://xdial06-<新编号>.example.org/` 和 `http://xdial06-<新编号>.example.net/`。
  用下方命令取回追加日志，按本轮时间核对 org 经 UDP、net 经 HTTPS 且代理端出现
  1.1.1.1:443。仅核对查询和应答，不要求这些合成域名有网页。返回码 -1 表示交换失败。

```sh
hdc -t "$target" file recv -b com.xd.xdial.debug /data/storage/el2/base/haps/entry/files/xdial06-dns.log build/harmony/dns.log
```

断开后把临时副本中的 ss_port 改为未监听端口，重新导入并重连。更换测试编号，
确认 net 失败且未改走 UDP，org 仍可解析。最后断开、停止服务、覆盖安装普通包，
并以无密钥的 Direct Profile 覆盖设备上的配置。接收端证据区分局域网内的两条路径，
不能据此推断两个不同的公网 NAT 地址。

## 系统网络恢复（07）

扩展收到默认网络事件后重读系统快照，每 30 秒核对一次以补漏。网络标识包含系统网络 ID、
接口、地址、MTU 和有序 DNS。仅可达性变化时，通知共享控制器，健康连接保持原状。
切网时保留系统 TUN，停止旧读端并从新的网络事实准备会话。完全离线时等待可用网络。
系统启动授权、进程保护和首次创建 TUN 前的配置检查失败仍直接结束本次请求。

`core/recovery.ConnectionController` 管理连接意图、尝试代次和重试预算。
ArkTS 只按返回的剩余时间调度。手动断开清除监听和定时器，释放句柄时取消连接意图。
延迟到达的系统通知只触发新快照读取，不把通知携带的旧网络当成当前网络。

### 真机复测

1. 使用本地 Debug 签名执行 `bash harmony/scripts/build-hap.sh recovery`。
   安装 `build/harmony/recovery/app/entry/build/default/outputs/default/entry-default-signed.hap`，
   按 05 的步骤导入 Direct 配置，连接 VPN。
2. 在外部浏览器打开新网址，分别验证 Wi-Fi → 蜂窝 → Wi-Fi。关闭两种网络至少 10 秒，
   只开启移动数据，再尝试加载新网页。恢复原网络后手动断开。
3. 无线调试恢复后，使用手机当前显示的地址和端口重连。验收记录只包含时间、事件、
   网络类型、状态、代次和流量总量。按本次启动时间截取，逐段核对流量和浏览器结果。

```sh
hdc tconn "$target"
hdc -t "$target" file recv -b com.xd.xdial.debug /data/storage/el2/base/haps/entry/files/recovery07.log build/harmony/recovery07.log
hdc -t "$target" shell 'ifconfig | grep vpn-tun; pidof com.xd.xdial.debug:vpn'
```

4. 覆盖安装普通 Debug 包。普通包不写验收文件。执行 `bash harmony/scripts/check-host.sh`，
   核对相同事实去重、DNS 变化、重试期限、手动断开后迟到的事件与失效句柄。
   扩展退出后的跨进程恢复由 08 验证。

## 后台与跨进程会话（08）

系统 VPN 扩展独占连接句柄。主应用通过系统 VPN 接口启动和停止扩展，通过限定发送包名和接收包名的
动态公共事件查询状态。快照包含请求标识、会话代次、核心状态、网络类型、流量总量、采样时间和场景状态。
变更通知只触发新查询。退到后台立即取消查询，回前台先核对，丢弃上一轮请求、旧会话和较早的核心代次。
前台已连接时约每秒核对一次，等待网络和退避时每 10 秒核对。扩展异常退出且没有通知时，界面可能保留旧状态至下次查询超时。

应用私有目录的 vpn-intent 保存用户启动代次，vpn-active-<代次> 记录该代次曾经成功连接。
两者均不能证明当前在线。手动断开先清除意图，正常销毁撤销该代次的成功记录。查询超时 2 秒后，
只有能枚举本应用进程、确认扩展消失且意图和成功记录仍匹配，才通过原入口尝试一次重建。
进程枚举另设 2 秒期限。进程仍在、枚举失败或超时时显示待确认，5 秒后重查。
超时、退到后台或手动断开后，迟到的枚举结果不能触发重建。后台不拉起扩展，正常关闭后由用户重新连接。
扩展存活期间仍由 07 的共享控制器处理网络恢复。

### 真机复测

1. 执行 `bash harmony/scripts/check-host.sh`。用普通签名 Debug 包和 05 的 Direct 配置，
   双击连接，核对只有一个扩展和 TUN。打开外部网页，回桌面，锁屏，再解锁回到应用。
2. 分别记录主应用和扩展的 PID、冻结状态、流量与前台快照。设备的进程分组名称可能不同。

```sh
hdc -t "$target" shell 'for n in com.xd.xdial.debug com.xd.xdial.debug:vpn; do p=$(pidof "$n"); echo "$n $p"; if [ -n "$p" ]; then grep freezer /proc/$p/cgroup; fi; done'
hdc -t "$target" shell 'ifconfig vpn-tun; hilog -T XDialVPN -z 5'
```

3. 只在独立验收副本中，通过测试按钮让扩展延迟 12 秒在本进程执行 `_exit(0)`，立即回桌面。
   先确认主应用冻结，再确认扩展和 TUN 消失。回前台核对界面顺序、新 PID、TUN、外部网页与流量。
   另测主应用单独退出，记录系统是否联动销毁扩展。整包强停无法代替单进程退出测试。
4. 覆盖安装普通签名包，双击断开，确认重新打开后仍未连接、无扩展和 TUN。

## 本地 Profile 与 HUKS（09）

通过系统文件选择器导入 UTF-8 JSON，最大 64 KiB。线路和规则的编辑范围见下文「设置与基础诊断」，要求活动场景有效。
Go 校验通过后，应用使用 HUKS 的 AES-256-GCM 密钥、随机 12 字节 nonce 和 16 字节认证标签，
在模块私有目录原子替换 `profile.v1.gcm`。扩展在新连接时解密并复核，已运行的会话继续使用原配置。
导入不会删除用户选择的源文件。旧验收用的 `vpn-profile.json` 不再读取，请按测试环境要求单独清理旧明文。

1. 执行 `bash harmony/scripts/check-host.sh`，检查 Go 配置和 Node-API 的错误处理。
2. 执行 `bash harmony/scripts/build-hap.sh profile`，在测试手机覆盖安装
   `build/harmony/profile/app/entry/build/default/outputs/default/entry-default-signed.hap`。
   启动 EntryAbility，查看页面或 `hdc -t "$target" shell hilog -T XDialProfile -z 3` 的本次结果。
   `PROFILE_OK` 表示 64 KiB 往返、超限和无效替换保护、凭据密文检查与三处篡改拒绝通过。
   验收包在独立缓存目录使用合成配置，结束时删除该目录，不操作 VPN。
3. 覆盖安装普通 Debug 包。取消选择应保留原配置，导入后重开并按 05 连接，
   连接时核对导入不可用，断开后替换，重连使用新配置。源文件、密钥和明文不得出现在消息或日志中。

## 手动场景与连接事务（10）

连接后显示扩展当前使用的场景。切换只改变运行配置的活动场景，系统 TUN 和 VPN 授权保持不变。
扩展用 HUKS 加密场景序号和导入版本，独立保存为 `scenario.v1.gcm`。版本取自已认证的 Profile nonce。
旧会话的保存结果不应用到新 Profile。保存失败时页面提示并每 5 秒重试，
断开后只恢复最后成功保存且版本匹配的选择。

1. 执行 `bash harmony/scripts/check-host.sh`。使用有 IPv4 地址的宿主网卡，测试数据发往本机 UDP 服务。
   检查候选失败、单 TUN 切换、重复命令、保存失败重试及切网后的场景。
2. 按 09 运行 profile 验收包，核对本次 `PROFILE_OK`。验收包含选择往返、失效写入及替换后旧版本隔离。
3. 覆盖安装普通签名包，按 06 导入包含 Direct 和分流场景的测试配置。连接后切换，核对
   扩展 PID、隧道、其他应用发起的新流量及实际出口；切回，再断开重连核对上次保存结果。
4. 仅在隔离验收副本中注入候选失败和选择文件重命名失败。前者应保留原场景及流量；
   后者应显示保存失败，切换 Wi-Fi 和蜂窝仍使用已提交场景。解除故障，确认只重试保存。
   替换 Profile 后断开重连，应使用新文档的默认场景。最后恢复普通包和原测试配置。

## 首页及连接交互（11）

首页宽度达到 900 vp，或达到 700 vp 且宽高比至少为 0.9 时左右分栏，其余窗口单栏。断开时展示本机保存的场景，连接后以扩展回包为准。
切换中保留原场景标记，收到扩展结果后再更新。首次导入和替换配置仍通过系统文件选择器完成。

会话时长从扩展首次确认连接算起，包含锁屏和同一会话内的网络恢复时间。下载和上传使用核心累计字节差
除以扩展两次采样的实际时间差。退到后台取消查询。首次采样、回前台、切换场景、切网、计数回退
或采样间隔异常时显示「—」，获得连续样本后再显示速率。有效样本没有流量时显示 0.0 B/s。

1. 执行 `bash harmony/scripts/check-host.sh` 和 `bash harmony/scripts/build-hap.sh`。
2. 手机和平板模拟器分别检查未导入、已连接和长场景名称，旋转或缩放窗口，确认拨盘、速率和列表可达。
3. 真机按 06 连接，打开外部网页或进行持续传输，核对下载和上传变化。锁屏再回前台、重开主应用，
   核对同一扩展的连接时长和场景，首个样本不应将后台流量计入当前速率。
4. 按 10 验证切换，连续轻触同一候选只提交一次。断开后核对场景和速率消失，重开仍为未连接。

## 设置与基础诊断（12）

首页右上角齿轮进入设置，700 vp 起提供侧栏。速率可选择按字节或比特显示，也可隐藏。
设置保存在应用私有目录，与配置分开。启动自动连接默认关闭，仅前台首次满足条件时尝试一次。
「掉线后自动重连」控制主应用确认扩展意外退出后的单次重启。「换网络后自动连回」默认开启，下次连接生效。关闭后底层网络变化时结束本次连接。
断线恢复和场景切换通知默认关闭，用户主动开启时申请系统权限，通知不含线路、场景名或凭据。

「线路与规则」沿用 Harmony 的底部面板，断开后可编辑 AnyConnect、Shadowsocks、手动规则、
HTTPS 规则集、场景和出口绑定。新增线路默认选 AnyConnect 且停用，保存配置不代表支持企业传输。
离线规则通过系统文件选择器导入，最大 1 MiB。由核心核对规则 ID、缓存键和文件内容后写入缓存。
修改企业服务器或用户名时需重新输入凭据。
修改线路时密码留空保留原值。未绑定的线路和规则不改变分流。导出使用核心的脱敏文档，
仍包含线路地址和规则。导回前需补齐缺失的密码。使用直连或恢复默认配置均需用户主动操作，
替换已有配置需确认。编辑、导入与恢复默认配置不发起连接。

「诊断信息」复用首页核对过的扩展回包。场景序号按首页顺序从 1 开始。普通包不保存诊断文件，
系统日志只记录固定事件、允许的状态和连接代次。07 的独立验收包保留流量记录。

1. 执行 `bash harmony/scripts/check-host.sh` 和 `bash harmony/scripts/build-hap.sh`。
   在手机检查拨盘与设置导航，宽窗口检查双栏和侧栏。首次安装可选择直连或本地导入。
2. 在独立测试配置创建线路、规则和场景，在场景中指定默认线路和规则出口。断开时选好场景，
   重开后核对选择。验证引用中的资源不可删除，密码留空仍能连接，导出文件不含密码。
3. 切换单位和隐藏速率，核对连接时长连续。开启启动自动连接后冷启动，手动断开并回前台，
   不应再次连接。关闭该选项。分别验证通知授权拒绝、开启和关闭。
4. 连接后打开「诊断信息」，间隔数秒核对时长递增。按 07 切网、按 10 切换场景，核对场景序号、
   网络及传输计数。断开后再次进入诊断，应无旧计数。
5. 用 `hdc -t "$target" shell hilog -T XDialVPN -z 30` 对照状态和代次，检查无地址、场景名、
   配置、凭据、会话标识或流量回包。

### 首页与设置布局复测

- 拨盘沿用 iOS HomeLayout 的窗口分档。普通单栏取可用窗口高度的 26%，限制在 160–216 vp。展开场景或增加账号时不缩小拨盘，超出的内容可滚动。
  连接时显示单行上下行胶囊，断开时不保留空位，账号不完整时显示登录入口。
- 按原 Harmony 首页行为，单场景直接显示卡片，多场景才显示「自动」。
  在「设置 → 线路与规则」切换线路、规则和场景，右上角加号新建对应项目，返回保留原分组。
  「加入当前 Wi-Fi」仅填入草稿，点右上角「保存」后和名称、出口、规则一起生效。为两个场景分别设置名称。
  打开自动，展开只显示候选，手动选择后关闭自动。前台收到网络变化后等待 650 毫秒再由共享选择器匹配。
  匹配优先级依次为已保存地点、区分大小写的 Wi-Fi 名称、出口地区。均未命中则沿用原选择。
  仅在未连接、开启自动、有地区映射且未命中 Wi-Fi 时向 Apple 或 Cloudflare 查询地区。
  地区使用两位代码，`*` 表示其他地区。连接期间不查询地区，十分钟内避免自动切回刚离开的场景。
- 有启用的 VPN 线路时，首页上网方式下方和设置首组显示账号。断开后可保存或退出账号，
  表单不回填已存密码。企业传输尚未启用，依赖企业线路的场景不会建立或接管会话。
  用隔离样本核对布局，勿提交含实际账号、密码和 Wi-Fi 名称的截图或日志。
- 在「诊断信息」点分享，检查系统面板中的纯文本，仅含状态、网络类别、代次、场景序号、时长和累计流量。
  取消分享后回到诊断页。

### 原 Harmony 交互复测

- 在「帮助 → 语言」选择 English，核对设置标题、分组、开关、首页和表单，再重启确认选择保留。
  选择简体中文后重新检查分组。未选过语言时跟随系统，设置关闭使用系统返回手势。
- 「连接 → 地点场景」默认关闭。启用后由用户分别授予精确定位和可选的后台定位。
  每个场景可保存一个半径 300 米的地点。采样须在一分钟内，精度误差不超过 100 米。
  已有匹配在误差范围内保持，超过十分钟未更新就失效。地点只保存在应用私有目录，不导出。
  实地复测应覆盖权限拒绝、取消取点、移除地点、跨边界、切到后台以及断开后停止定位。
- 「帮助 → 诊断信息 → 检测出口」仅连接后可用。按当前场景生效线路去重，最多并行检查八条，
  单条超时六秒。探测通过核心现有出口访问 Amazon Check IP 或 Cloudflare。结果随场景或连接代次失效。
  分享内容排除出口地址、场景名、Wi-Fi 名称、地点和凭据。

### 企业预置和 PR12 验收

普通构建不读取企业预置。企业包需显式执行下列命令，私有目录内使用移动端
[Seed.json 格式](../ios/Examples/README.md)，仅注入该文件。可用
`XDIAL_HARMONY_SIGN_CONFIG` 为隔离构建指定含 `signingConfigs` 的本地 JSON 文件，
签名材料路径使用绝对路径。未提供时沿用应用的构建配置。

```sh
export XDIAL_PRIVATE_CONFIG_DIR="/path/to/authorized/private"
export XDIAL_HARMONY_SIGN_CONFIG="/path/to/local/sign-config.json5"
bash harmony/scripts/build-hap.sh enterprise
```

产物位于 `build/harmony/enterprise/app/entry/build/default/outputs/default/`。
脚本比对 HAP 中的预置与输入文件，清理暂存的预置源文件及签名配置。产物和构建缓存仍含私有数据，
只限授权设备使用，不上传到公开仓库。普通包和其他验收包在检测到 Seed.json 时拒绝通过。
企业包首次启动时校验并加密写入配置，后续覆盖安装保留本机编辑，不自动覆盖为新版本预置。
普通包和企业包的配置、场景选择与地点记录分别存储。企业线路实际传输由第 13 项交付。

执行 `bash harmony/scripts/build-hap.sh profile` 后，先断开连接，再覆盖安装 profile 验收包。
启动后通过 `hdc shell hilog -T XDialProfile -z 1` 核对本次的 `PROFILE_OK`。
用例在缓存目录内验证加密、拒绝损坏配置、线路与规则及场景的增改删、多账号回读，最后清理测试目录。
验收后覆盖安装原有种类的应用包并核对配置，不卸载应用。
