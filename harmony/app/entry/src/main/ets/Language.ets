import { fileIo } from '@kit.CoreFileKit';
import { i18n } from '@kit.LocalizationKit';
import { writeSetting } from './DisplaySettings';

const LANGUAGE: string = 'pref-language';

// 'zh' or 'en'. Until the user picks one, follow the system language as iOS does.
export function readLanguage(dir: string): string {
  try {
    const stored = fileIo.readTextSync(dir + '/' + LANGUAGE).trim();
    if (stored === 'zh' || stored === 'en') return stored;
  } catch (e) {
    // Not chosen yet.
  }
  return systemLanguage();
}

export function writeLanguage(dir: string, lang: string): void {
  writeSetting(dir + '/' + LANGUAGE, lang === 'en' ? 'en' : 'zh');
}

function systemLanguage(): string {
  try {
    return i18n.System.getSystemLanguage().startsWith('zh') ? 'zh' : 'en';
  } catch (e) {
    return 'zh';
  }
}

const ENGLISH: Record<string, string> = {
  '未连接': 'Not connected',
  '已连接': 'Connected',
  '正在连接': 'Connecting',
  '正在核对会话': 'Checking session',
  '正在切换场景': 'Switching scenario',
  '正在保存场景': 'Saving scenario',
  '正在断开': 'Disconnecting',
  '正在重试': 'Retrying',
  '正在恢复连接': 'Reconnecting',
  '连接失败': 'Connection failed',
  '等待网络': 'Waiting for network',
  '会话状态待确认': 'Session unconfirmed',
  '断开结果待确认': 'Disconnect pending',
  '断开请求失败': 'Disconnect failed',
  '无法核对会话': 'Could not verify the session',
  '未获得 VPN 授权或启动失败': 'VPN permission denied or connection failed',
  '暂无默认网络': 'No default network',
  '请先选择直连或导入配置': 'Choose Direct or import a configuration',
  '请先设置 VPN 账号': 'Set up your VPN account first',
  '此版本暂不支持企业 VPN 连接': 'Enterprise VPN connections are not available in this build',
  '轻点拨盘连接': 'Tap the dial to connect',
  '轻点拨盘取消': 'Tap the dial to cancel',
  '正在判断所在网络…': 'Checking network…',
  '已按保存的地点选择场景': 'Matched a saved place',
  '已按出口地区选择场景': 'Matched the exit region',
  '已按 Wi-Fi 选择场景': 'Matched the Wi-Fi name',
  '未获取到 Wi-Fi 名称，沿用所选场景': 'Wi-Fi name unavailable. Keeping your selection.',
  '无法读取 Wi-Fi 名称，沿用所选场景': 'Could not read Wi-Fi name. Keeping your selection.',
  '当前网络没有对应场景，沿用所选场景': 'No matching network. Keeping your selection.',
  '匹配到企业线路，暂时沿用所选场景': 'Enterprise line unavailable. Keeping your selection.',
  '暂不自动切回刚离开的场景，可手动选择': 'Select manually to return to the previous scenario.',
  '未能识别当前网络，沿用所选场景': 'Network unknown. Keeping your selection.',
  '暂无网络，沿用所选场景': 'Offline. Keeping your selection.',
  '无法读取网络状态': 'Could not check network',
  '当前版本暂不支持切换到企业 VPN': 'Enterprise VPN switching is unavailable',
  '场景保存失败，请重试': 'Could not save scenario. Try again.',
  '未能保存自动选场景偏好': 'Could not save automatic selection preference',
  '无法读取偏好，请在设置中重新选择': 'Preferences unavailable. Check Settings.',
  '无法读取配置，请重新导入': 'Configuration unavailable. Import it again.',
  '后台定位不可用，打开应用时仍可匹配地点': 'Background location unavailable. Open the app to match places.',
  '切换失败，已保留原场景': 'Switch failed. Previous scenario retained.',
  '场景已切换，保存失败，将自动重试': 'Switched. Saving failed and will retry.',
  '地点场景': 'Location Scenarios',
  '诊断信息': 'Diagnostics',
  '数据使用说明': 'How XDial Uses Data',
  '设置': 'Settings',
  '账号': 'Account',
  'VPN 账号': 'VPN Account',
  '线路': 'Lines',
  '规则': 'Rules',
  '场景': 'Scenes',
  '直连': 'Direct',
  '系统网络': 'System network',
  '扩展所见网络': 'VPN network',
  '会话状态': 'Session',
  '当前场景': 'Scenario',
  '连接代次': 'Generation',
  '连接时长': 'Duration',
  '核心下载计数': 'Downloaded',
  '核心上传计数': 'Uploaded',
  '蜂窝网络': 'Cellular',
  '以太网': 'Ethernet',
  '其他网络': 'Other',
  '已删除': 'Deleted',
  '已保存。请在场景中选择对应的规则和线路。': 'Saved. Assign rules and lines in a scenario.',
  '场景已保存': 'Scenario saved',
  '场景已删除': 'Scenario deleted',
  '当前没有连接 Wi-Fi，或无法读取名称': 'Not on Wi-Fi or the name is unavailable',
  '无法读取当前 Wi-Fi 名称，请手动输入': 'Enter the Wi-Fi name manually',
  '无法读取资源': 'Could not read resource',
  '无法删除，请先解除场景引用': 'Remove scenario references first',
  '无法保存，请核对输入和配置大小': 'Check inputs and configuration size',
  '无法读取场景': 'Could not load scenario',
  '无法删除该场景': 'Could not delete scenario',
  '未保存，请检查名称、线路、规则和 Wi-Fi 条件': 'Check the name, exits, rules and Wi-Fi conditions',
  '无法读取通知偏好': 'Notification preferences unavailable',
  '保存失败，已保留原设置': 'Save failed. Previous setting retained.',
  '通知设置未保存，请检查系统通知权限': 'Check notification permission',
  '保存失败，请重试': 'Could not save. Try again.',
  '已导出脱敏配置': 'Redacted configuration exported',
  '已导入并加密保存': 'Imported and encrypted',
  '已设置为直连': 'Direct configured',
  '导出失败，请检查保存位置': 'Check export location',
  '保存失败，请检查配置格式、凭据和文件大小（最多 64 KiB）': 'Check format, credentials and file size (64 KiB maximum)',
  '无法打开隐私政策': 'Unable to open the privacy policy',
  '无法打开分享面板': 'Unable to open the share sheet',
  '保存失败，请检查配置后重试': 'Check configuration and retry',
  'VPN 已重新连接': 'VPN reconnected',
  'VPN 意外断开': 'VPN disconnected unexpectedly',
  'VPN 意外断开，正在重连': 'VPN dropped. Reconnecting…',
  '场景已切换': 'Scenario changed',
};

export function localize(value: string, lang: string): string {
  if (lang !== 'en') return value;
  if (/^第 [0-9]+ 个$/.test(value)) return value.split(' ')[1];
  return value.split(' · ').map((part: string) => ENGLISH[part] || part).join(' · ');
}
