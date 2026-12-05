# Windows 桌面界面

非特权进程。它保存用户侧共享配置库，并只调用已安装服务的四个操作：status、connect、switch、disconnect。

## 边界

- 管道名和服务账号 SID 必须来自安装事务，不能扫描发现，也不能从管道响应接受。
- 配置库是 `profiles.enc`，信封与 macOS / Linux 相同：`XDial Profile Library v1` 的 AES-GCM。密钥用当前用户的 DPAPI 保护，不传给服务。
- 导入只在本地读用户选择的文件内容。文件路径、PID、路径字符串不会作为控制载荷交给服务。发送前解析配置，在键名和字符串值的任意位置查找盘符路径、UNC 路径和 `file:` 地址，并拒绝 `pid` 键；命中时报 `profile_contains_local_path`。
- 配置库和密钥都先写临时文件再替换；读写都持有 `profiles.lock`。替换被其他程序占用时报 `configuration_busy`，原文件不变，可以重试。
- 界面不保存第二套连接状态机，不选择出口或 DNS。场景切换把新的 Profile 交给服务；旧连接在服务提交前继续承载。
- 当前服务入口是 `ingress_unavailable` / `wfp-absent`。窗口和状态输出必须把“流量没有被接管”写清楚，不能显示成透明接入已完成。
- 托盘和窗口不注册服务、不安装驱动、不改路由。设置和诊断不触发探测。
- 托盘左键打开窗口，右键菜单提供打开、连接、断开、刷新状态和退出，与窗口按钮走同一条控制路径。
- 连接或断开的结果保留到下一次显式操作。后台定时刷新不会吞掉点击，也不会清掉失败原因；失败时状态行写“连接失败”并带上错误码。

## 运行

    xdial-desktop --pipe NAME --server-sid SID ui
    xdial-desktop --pipe NAME --server-sid SID status

没有安装事务给出的管道名和 SID 时，命令拒绝启动。

## 验证

`go test ./core/windowsdesktop` 覆盖配置库防篡改、断开时切换不拨号、连接载荷不含路径，`ingress_unavailable` 的可见说明，以及连接失败与空闲状态在窗口上可以区分。

windows-latest 编译桌面程序和服务。交叉编译和 CI 都不是 Windows 真机上的安装、连接、托盘交互或透明接入验收。
