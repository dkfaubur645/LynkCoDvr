/**
 * WifiHelper —— 读取"当前连接的 Wi-Fi"并判断是不是记录仪热点。
 *
 * 为什么不在这里扫描/连接 Wi-Fi：
 *   三方应用读不到系统已保存的 Wi-Fi（getDeviceConfigs 需要 GET_WIFI_CONFIG，system_basic），
 *   也只能连接"本应用自己创建"的配置，代连系统网络做不到。
 *   所以连热点的动作交给系统「WLAN 设置」，应用只负责判断与引导。
 *
 * 权限：ohos.permission.GET_WIFI_INFO（normal，安装即授予，无弹窗）
 */
import { wifiManager } from '@kit.ConnectivityKit';

const DVR_PATTERN: RegExp = /(LYNC|LINKCO|DVR|HIK|CARCAM|行车记录仪|记录仪)/i;

export class WifiHelper {
  /** 热点名是否像领克记录仪（LYNCCO_* / LINKCO_* / DVR / HIK ...） */
  isDvrSsid(ssid: string): boolean {
    return ssid.length > 0 && DVR_PATTERN.test(ssid);
  }

  /** 当前已连接热点的 SSID，未连接返回空串 */
  async linkedSsid(): Promise<string> {
    try {
      const info: wifiManager.WifiLinkedInfo = await wifiManager.getLinkedInfo();
      return info.ssid;
    } catch (err) {
      return '';
    }
  }
}
