// The Harmony data-use notice. It follows the iOS structure but only states what
// this build does.
export class NoticeSection {
  title: string = '';
  points: string[] = [];
}

export function dataUseIntro(en: boolean): string {
  return en ?
    'XDial sets up a VPN on this device and sends each connection either directly or through a line you configure, according to your scenarios. Here is what it contacts and what stays on the device.' :
    'XDial 在这台设备上建立 VPN，按你的场景把每个连接送到直连，或者你配置的线路。下面说明它会访问哪些服务、哪些数据只留在设备上。';
}

export function dataUseSections(en: boolean): NoticeSection[] {
  const t = (zh: string, english: string): string => en ? english : zh;
  return [
    {
      title: t('XDial 客户端不收集你的数据', 'The XDial client does not collect your data'),
      points: [
        t('鸿蒙版 XDial 里没有广告、分析、崩溃收集或追踪 SDK，也不会把你的使用情况、浏览内容或访问记录发给 XDial 的开发者。',
          'The HarmonyOS version of XDial contains no advertising, analytics, crash-reporting or tracking SDK, and does not send your usage, browsing or visit history to XDial\'s developers.')
      ]
    },
    {
      title: t('流量去向', 'Where your traffic goes'),
      points: [
        t('网络流量按你的配置直接发往目标网站，或发往所选线路的服务器。',
          'Traffic goes straight to its destination or to the server of the line you use, according to your configuration.'),
        t('使用公司 VPN 线路时，需要你自己的公司账号，App 里不内置任何员工账号或密码。连接后，由公司的 VPN 网关负责认证，并转发经它的流量；网关会记录什么、保留多久、谁能查看，以公司的规定为准，不在本说明的范围内。',
          'A company VPN line needs your own company account; the app ships with no employee account or password. Once connected, the company\'s VPN gateway authenticates you and forwards the traffic sent through it; what the gateway records, for how long and who can see it are governed by your company\'s policies and are outside this notice.'),
        t('其他线路的服务器由你或你的服务提供方运营，如何处理数据以他们的政策为准。',
          'Servers of other lines are run by you or your provider, whose own policies govern how they handle data.')
      ]
    },
    {
      title: t('自动访问的服务', 'Services XDial contacts'),
      points: [
        t('域名解析：连接期间，域名查询按配置发往当前网络的 DNS、公共 DNS 或企业 VPN 提供的 DNS。',
          'Name resolution: while connected, DNS queries go to the current network\'s DNS, a public DNS or the DNS your company VPN provides, according to your configuration.'),
        t('规则文件：配置引用的规则文件在缺少缓存时下载；也可以在设置中导入离线规则文件。规则地址由你或你的服务提供方给出，地址里带的令牌会随请求发给该地址的服务方。',
          'Rule files: rule files your configuration refers to are downloaded when no cached copy exists; you can also import offline rule files in Settings. These addresses come from you or your provider; any token in an address is sent to the service at that address.'),
        t('出口检测：在诊断页主动检测时，XDial 通过当前场景的线路访问 Amazon Check IP 或 Cloudflare，读取线路的公网 IP。请求不含账号或配置。',
          'Egress checks: when you start a check in Diagnostics, XDial contacts Amazon Check IP or Cloudflare through the active lines to read their public IP addresses. Requests carry no account or configuration.'),
        t('网络出口地区：只有在没连接 VPN、已开启「自动」、并且某个场景设置了按地区选择时，才会向 Apple 或 Cloudflare 查询这个网络出口所在的国家或地区。请求只带固定地址，不含你的账号或配置。',
          'Exit region: only when no VPN is connected, Auto is on and a scenario is set to be chosen by region, XDial asks Apple or Cloudflare which country or region this network exits from. The request carries no account or configuration.'),
        t('Wi-Fi 名称：自动选择场景时，在设备上读取当前 Wi-Fi 名称并与你设置的场景条件比对，不会上传。',
          'Wi-Fi name: for automatic scenario selection, the current Wi-Fi name is read on the device and compared with the conditions you set. It is not uploaded.'),
        t('这些服务会看到你的 IP 地址。DNS 查询只含要访问的域名，不含你的账号、密码或配置内容。',
          'These services see your IP address. DNS queries carry only the names being looked up, not your account, password or configuration.')
      ]
    },
    {
      title: t('数据存储', 'Storage'),
      points: [
        t('配置保存在本机，并用系统密钥库加密；XDial 不会把配置、VPN 账号或密码同步到云端。',
          'Your configuration is stored on this device, encrypted with the system keystore. XDial does not sync your configuration, VPN accounts or passwords to the cloud.'),
        t('开启地点场景后，保存的位置仅在设备上比对，不上传或导出。授权后台定位后，连接 VPN 并开启自动场景时也可在后台比对。', 'Saved places are matched on this device and are never uploaded or exported. If background location is allowed, matching can continue in the background while the VPN and automatic scenarios are on.'),
        t('导出的配置不含账号、密码和服务器凭据。',
          'Exported configurations contain no accounts, passwords or server credentials.'),
        t('连接日志和诊断信息保存在本机，只有你主动分享时才会离开设备。',
          'Connection logs and diagnostics stay on the device and leave it only when you share them.')
      ]
    },
    {
      title: t('通知', 'Notifications'),
      points: [
        t('通知默认关闭，在本机产生，只显示连接状态和场景名。',
          'Notifications are off by default, created on the device, and show only the connection status and scenario name.')
      ]
    }
  ];
}
