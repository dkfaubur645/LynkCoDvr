/**
 * AmbaClient —— 领克 S1 行车记录仪控制协议（HarmonyOS ArkTS）
 *
 * 协议依据：领克 App v4.2.9 完整脱壳代码（com.hikvision.automobile）。
 * 控制通道：TCP 192.168.42.1:7878
 * 帧格式："ABBC"(4B) + msg_id(4B BE) + body_len(4B BE) + UTF-8 JSON
 * 请求 JSON：{"token":<sessionToken>,"msg_id":<n>,"param":<str|null>,"type":<str|null>}
 *
 * 启动流程：257 握手（token=0, client_type=phone_app）→ 11 设备信息 → 1280 三类目录
 *          → 100 SD 卡 → 3 全部参数；心跳每 4s（msg_id=1, type=date_time）。
 */
import { socket, http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppLog } from './AppLog';

const MAGIC: number[] = [0x41, 0x42, 0x42, 0x43]; // "ABBC"
const DEFAULT_HOST: string = '192.168.42.1';
const DEFAULT_PORT: number = 7878;

export interface DeviceInfo {
  camera_type?: string;
  firm_ver?: string;
  firm_date?: string;
  hardware_ver?: string;
  language?: string;
  mcu_info?: string;
  param_version?: string;
  pre_serial_no?: string;
  serial_num?: string;
  verify_code?: string;
}

export interface SdInfo {
  free_space?: number;
  total_space?: number;
  health_status?: string;
  /** 设备返回可能是数字（如 94）或字符串（如 "94%"） */
  residual_life?: string | number;
  rval?: number;
}

export interface DirEntry {
  path: string;
  type: string;
}

export interface DvrFile {
  name: string;
  path: string;
  thumb: string;
}

/** 抓拍(769)响应 */
export interface TakePhotoResult {
  msg_id?: number;
  rval?: number;
  url?: string;
  thumbnailUrl?: string;
  fileType?: number;
  type?: string;
  param?: string;
}

/** 通用 {msg_id, rval} 响应（如紧急视频 517） */
export interface RvalResult {
  msg_id?: number;
  rval?: number;
}

interface HandshakeResp {
  param?: number;
  version?: string;
  dev_type?: number;
  rtspServer?: string[];
  httpFileServer?: number;
  rval?: number;
}

interface DirsResp {
  listing?: DirEntry[];
}

interface FileListResp {
  totalFileNum?: number;
  listing?: string[];
}

interface AllParamsResp {
  param?: Record<string, string>[];
}

interface PendingEntry {
  resolve: (body: string) => void;
  timer: number;
}

class SendParams {
  token: number = 0;
  msg_id: number = 0;
  param: string | null = null;
  type: string | null = null;
  client_type?: string;
}

/** 下载进度回调参数（total 为 -1 表示服务端没给 Content-Length） */
export interface DlProgress {
  received: number;
  total: number;
}

/** 下载取消令牌：置 cancelled 后 downloadToFd 会中断请求 */
export class DlControl {
  cancelled: boolean = false;
}

export class AmbaClient {
  private host: string = DEFAULT_HOST;
  private port: number = DEFAULT_PORT;
  private tcp: socket.TCPSocket | null = null;
  private rx: Uint8Array = new Uint8Array(0);
  private pending: Map<number, PendingEntry> = new Map<number, PendingEntry>();
  private hbTimer: number = -1;
  private lastMsg1: number = 0;
  /** 最近一次收到任意帧的时间（用于判断连接是否真的死了） */
  private lastFrameAt: number = 0;
  private reconnecting: boolean = false;

  /** 会话 token（257 响应 param） */
  token: number = 0;
  /** 实时流地址（257 响应 rtspServer[0]） */
  liveUrl: string = 'rtsp://192.168.42.1/ch1/sub/av_stream';
  /** 后路（双录车型） */
  liveUrlRear: string = 'rtsp://192.168.42.1/ch2/sub/av_stream';
  /** HTTP 文件服务端口（0 表示 80） */
  httpFilePort: number = 0;
  /** 三类目录：0 普通 / 1 事件 / 2 图片 */
  dirs: DirEntry[] = [];
  version: string = '';
  lastTotal: number = 0;
  onState: (s: string) => void = (s: string): void => {};
  /** 心跳超时自动重连成功后回调（页面用来重新拉数据） */
  onReconnected: () => void = (): void => {};

  // ---------------- 底层 ----------------

  private encodeUtf8(text: string): Uint8Array {
    const encoder = new util.TextEncoder();
    return encoder.encodeInto(text);
  }

  private decodeUtf8(data: Uint8Array): string {
    const decoder = util.TextDecoder.create('utf-8');
    return decoder.decodeWithStream(data);
  }

  private encodeFrame(msgId: number, body: string): ArrayBuffer {
    const payload: Uint8Array = this.encodeUtf8(body);
    const frame: Uint8Array = new Uint8Array(12 + payload.length);
    frame[0] = MAGIC[0];
    frame[1] = MAGIC[1];
    frame[2] = MAGIC[2];
    frame[3] = MAGIC[3];
    const dv = new DataView(frame.buffer);
    dv.setUint32(4, msgId, false);
    dv.setUint32(8, payload.length, false);
    frame.set(payload, 12);
    return frame.buffer as ArrayBuffer;
  }

  private feed(chunk: Uint8Array): void {
    const merged: Uint8Array = new Uint8Array(this.rx.length + chunk.length);
    merged.set(this.rx, 0);
    merged.set(chunk, this.rx.length);
    this.rx = merged;
    for (;;) {
      let start: number = -1;
      for (let i = 0; i + 3 < this.rx.length; i++) {
        if (this.rx[i] === 0x41 && this.rx[i + 1] === 0x42 && this.rx[i + 2] === 0x42 && this.rx[i + 3] === 0x43) {
          start = i;
          break;
        }
      }
      if (start < 0) {
        if (this.rx.length > 3) {
          this.rx = this.rx.slice(this.rx.length - 3);
        }
        return;
      }
      if (start > 0) {
        this.rx = this.rx.slice(start);
      }
      if (this.rx.length < 12) {
        return;
      }
      const dv = new DataView(this.rx.buffer, this.rx.byteOffset, this.rx.byteLength);
      const msgId: number = dv.getUint32(4, false);
      const len: number = dv.getUint32(8, false);
      if (this.rx.length < 12 + len) {
        return;
      }
      const body: string = this.decodeUtf8(this.rx.slice(12, 12 + len));
      this.rx = this.rx.slice(12 + len);
      this.onFrame(msgId, body);
    }
  }

  private onFrame(headerId: number, body: string): void {
    this.lastFrameAt = Date.now();
    // 设备推送（msg_id=7 等）帧头是 0xFFFFFFFF，真实 id 在 JSON 里
    let msgId: number = headerId;
    if (headerId > 0x7FFFFFFF) {
      msgId = this.bodyMsgId(body);
    }
    if (msgId === 1) {
      this.lastMsg1 = this.lastFrameAt;
    }
    AppLog.instance().proto('Amba', '<<< ' + msgId + ' ' + this.head(body));
    const p: PendingEntry | undefined = this.pending.get(msgId);
    if (p !== undefined) {
      this.pending.delete(msgId);
      clearTimeout(p.timer);
      p.resolve(body);
    }
  }

  /** 从响应体里读 msg_id（帧头无效时用） */
  private bodyMsgId(body: string): number {
    try {
      const o = JSON.parse(body) as RvalResult;
      return o.msg_id !== undefined ? o.msg_id : -1;
    } catch (err) {
      return -1;
    }
  }

  private head(text: string): string {
    return text.length > 240 ? text.substring(0, 240) + '…' : text;
  }

  private sendFrame(msgId: number, body: string): void {
    if (this.tcp === null) {
      throw new Error('socket not connected');
    }
    AppLog.instance().proto('Amba', '>>> ' + msgId + ' ' + this.head(body));
    this.tcp.send({ data: this.encodeFrame(msgId, body) });
  }

  private request(msgId: number, param: string | null, type: string | null,
    clientType: string = '', timeoutMs: number = 6000): Promise<string> {
    return new Promise<string>((resolve: (body: string) => void, reject: (e: Error) => void) => {
      const timer: number = setTimeout(() => {
        this.pending.delete(msgId);
        reject(new Error('timeout msg ' + msgId));
      }, timeoutMs);
      this.pending.set(msgId, { resolve: resolve, timer: timer });
      const payload = new SendParams();
      payload.token = this.token;
      payload.msg_id = msgId;
      payload.param = param;
      payload.type = type;
      if (clientType.length > 0) {
        payload.client_type = clientType;
      }
      this.sendFrame(msgId, JSON.stringify(payload));
    });
  }

  private requestExtra(msgId: number, extra: Record<string, Object>, timeoutMs: number = 6000): Promise<string> {
    return new Promise<string>((resolve: (body: string) => void, reject: (e: Error) => void) => {
      const timer: number = setTimeout(() => {
        this.pending.delete(msgId);
        reject(new Error('timeout msg ' + msgId));
      }, timeoutMs);
      this.pending.set(msgId, { resolve: resolve, timer: timer });
      const obj: Record<string, Object> = {
        'token': this.token,
        'msg_id': msgId
      };
      const keys: string[] = Object.keys(extra);
      for (let i = 0; i < keys.length; i++) {
        obj[keys[i]] = extra[keys[i]];
      }
      this.sendFrame(msgId, JSON.stringify(obj));
    });
  }

  // ---------------- 业务 ----------------

  async connect(timeoutMs: number = 6000): Promise<void> {
    if (this.tcp !== null) {
      return;
    }
    const log = AppLog.instance();
    log.info('Amba', '开始连接 ' + this.host + ':' + this.port);
    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    tcp.on('message', (info: socket.SocketMessageInfo) => {
      this.feed(new Uint8Array(info.message));
    });
    tcp.on('close', () => {
      log.warn('Amba', 'socket 已关闭');
      this.onState('连接已断开');
      this.stopHeartbeat();
    });
    tcp.on('error', (err: BusinessError) => {
      log.error('Amba', 'socket 错误: ' + err.message + ' code=' + err.code);
      this.onState('socket 错误: ' + err.message);
    });
    try {
      await tcp.connect({ address: { address: this.host, port: this.port }, timeout: timeoutMs });
    } catch (err) {
      log.error('Amba', 'TCP 连接失败: ' + (err as Error).message);
      throw err as Error;
    }
    this.tcp = tcp;
    await this.handshake(timeoutMs);
  }

  private async handshake(timeoutMs: number = 6000): Promise<void> {
    this.token = 0;
    const body: string = await this.request(257, null, null, 'phone_app', timeoutMs);
    const resp = JSON.parse(body) as HandshakeResp;
    if (resp.param !== undefined) {
      this.token = resp.param;
    }
    if (resp.rtspServer !== undefined && resp.rtspServer.length > 0) {
      this.liveUrl = resp.rtspServer[0];
    }
    if (resp.httpFileServer !== undefined) {
      this.httpFilePort = resp.httpFileServer;
    }
    if (resp.version !== undefined) {
      this.version = resp.version;
    }
    this.startHeartbeat();
    this.onState('已连接（token=' + this.token + ', 版本=' + this.version + '）');
  }

  private startHeartbeat(): void {
    this.stopHeartbeat();
    this.lastMsg1 = Date.now();
    this.lastFrameAt = Date.now();
    this.hbTimer = setInterval(() => {
      this.request(1, null, 'date_time', '', 3000).then((body: string) => {
        // 心跳响应（type=app_status 等），无需处理
      }).catch(() => {
      });
      // 以「任意帧」判断连接是否还活着：设备只推送不回 msg_id=1 时不会误重连
      if (Date.now() - this.lastFrameAt > 30000) {
        this.onState('连接无响应，正在重连…');
        this.autoReconnect();
      }
    }, 4000);
  }

  /** 心跳超时后自动重连一次；失败则交给用户手动重连 */
  private async autoReconnect(): Promise<void> {
    if (this.reconnecting) {
      return;
    }
    this.reconnecting = true;
    this.stopHeartbeat();
    try {
      if (this.tcp !== null) {
        try {
          await this.tcp.close();
        } catch (e) {
        }
        this.tcp = null;
      }
      await this.sleep(600);
      await this.connect(5000);
      this.onState('已重连');
      this.onReconnected();
    } catch (err) {
      this.onState('连接已断开');
    } finally {
      this.reconnecting = false;
    }
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private stopHeartbeat(): void {
    if (this.hbTimer >= 0) {
      clearInterval(this.hbTimer);
      this.hbTimer = -1;
    }
  }

  async getDeviceInfo(): Promise<DeviceInfo> {
    const body: string = await this.request(11, null, null);
    return JSON.parse(body) as DeviceInfo;
  }

  async refreshDirs(): Promise<DirEntry[]> {
    const body: string = await this.request(1280, null, null);
    const resp = JSON.parse(body) as DirsResp;
    this.dirs = resp.listing !== undefined ? resp.listing : [];
    return this.dirs;
  }

  async getSdInfo(): Promise<SdInfo> {
    const body: string = await this.request(100, null, null);
    return JSON.parse(body) as SdInfo;
  }

  async getAllParams(): Promise<Record<string, string>[]> {
    const body: string = await this.request(3, null, null);
    const resp = JSON.parse(body) as AllParamsResp;
    return resp.param !== undefined ? resp.param : [];
  }

  /**
   * 查询某项设置的可选值（msg 9，原生 GetOptionsJson{options:[...]}）。
   * 例：g_sensor_sensitity → ["high","mid","low","off"]
   */
  async getParamOptions(key: string): Promise<string[]> {
    const body: string = await this.request(9, key, null, '', 5000);
    const out: string[] = [];
    try {
      const obj = JSON.parse(body) as Record<string, Object>;
      const arr = obj['options'];
      if (arr !== undefined && arr !== null) {
        const list: Array<Object> = arr as Array<Object>;
        for (let i = 0; i < list.length; i++) {
          const v: Object = list[i];
          out.push(typeof v === 'string' ? v as string : JSON.stringify(v));
        }
      }
    } catch (err) {
    }
    return out;
  }

  /** 设置单项参数（msg_id=2，type=键名） */
  async setParam(key: string, value: string): Promise<void> {
    await this.request(2, value, key);
  }

  /** 开关类设置：原生用 "on"/"off"（小写），再兜底 ON/OFF、1/0 */
  async setParamOnOff(key: string, on: boolean): Promise<boolean> {
    const values: string[] = on ? ['on', 'ON', '1'] : ['off', 'OFF', '0'];
    return await this.setParamChecked(key, values);
  }

  /**
   * 设置单项参数并校验 rval，主值失败时按备选值重试。
   * 设备对某些枚举值的大小写/数字形式并不统一（如 ON / 1），这里做兜底。
   */
  async setParamChecked(key: string, values: string[]): Promise<boolean> {
    for (let i = 0; i < values.length; i++) {
      try {
        const body: string = await this.request(2, values[i], key, '', 6000);
        if (this.rvalOk(body)) {
          return true;
        }
      } catch (err) {
      }
    }
    return false;
  }

  /** 响应体里 rval 为 0（或没有 rval）视为成功 */
  private rvalOk(body: string): boolean {
    try {
      const resp = JSON.parse(body) as RvalResult;
      return resp.rval === undefined || resp.rval === 0;
    } catch (err) {
      return true;
    }
  }

  /**
   * 格式化 SD 卡：原生是 `R(4, "D:", null)`（AmbaUtil.N1），随后等设备回 msg 32（设置成功）。
   */
  async formatSd(): Promise<void> {
    const done: Promise<string> = this.request(32, null, null, '', 20000);
    this.request(4, 'D:', null, '', 2000).catch(() => {
    });
    try {
      await done;
    } catch (err) {
      // 设备可能不回 32，指令已下发，交给页面刷新确认
    }
  }

  /**
   * 修改记录仪 Wi-Fi 密码。
   * 原生：AmbaUtil.X(ssid, passwd) → msg 1552 {ssid, passwd}；
   *       AmbaUtil.c0(ssid, passwd, frequency) → msg 1554 {ssid, passwd, frequency:int}（0=2.4G，1=5G）。
   */
  async setWifi(ssid: string, passwd: string, frequency: number): Promise<void> {
    const extra1552: Record<string, Object> = { 'ssid': ssid, 'passwd': passwd };
    try {
      const body: string = await this.requestExtra(1552, extra1552, 8000);
      if (this.rvalOk(body)) {
        return;
      }
    } catch (err) {
    }
    const extra1554: Record<string, Object> = {
      'ssid': ssid,
      'passwd': passwd,
      'frequency': frequency
    };
    const body2: string = await this.requestExtra(1554, extra1554, 8000);
    if (!this.rvalOk(body2)) {
      throw new Error('设备拒绝修改（rval 非 0）');
    }
  }

  /** 抓拍：msg_id=769（设备返回 TakePhotoJson{ url, thumbnailUrl, rval }） */
  async capture(): Promise<TakePhotoResult> {
    const body: string = await this.request(769, null, null);
    return JSON.parse(body) as TakePhotoResult;
  }

  /** 紧急视频：msg_id=517（设备返回 { msg_id, rval }） */
  async emergencyRecord(): Promise<RvalResult> {
    const body: string = await this.request(517, null, null);
    return JSON.parse(body) as RvalResult;
  }

  /** 文件列表：kind = normal | event | image，offset 为分页偏移（0/20/40...） */
  async getFileList(kind: string, offset: number = 0): Promise<DvrFile[]> {
    const msgId: number = kind === 'event' ? 1289 : (kind === 'image' ? 1290 : 1288);
    const idx: number = kind === 'event' ? 1 : (kind === 'image' ? 2 : 0);
    if (this.dirs.length === 0) {
      await this.refreshDirs();
    }
    const body: string = await this.request(msgId, String(offset), null);
    const resp = JSON.parse(body) as FileListResp;
    this.lastTotal = resp.totalFileNum !== undefined ? resp.totalFileNum : 0;
    const names: string[] = resp.listing !== undefined ? resp.listing : [];
    const dir: string = this.dirs.length > idx ? this.dirs[idx].path : '';
    const out: DvrFile[] = [];
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      const full: string = dir.length > 0 ? dir.replace(/\/+$/, '') + '/' + name : name;
      const item: DvrFile = {
        name: name,
        path: full,
        thumb: full.replace(/\.[^.]+$/, '.thm')
      };
      out.push(item);
    }
    return out;
  }

  /** 缩略图 HTTP URL（设备上的 .thm 文件） */
  thumbUrl(file: DvrFile): string {
    return this.deviceUrl(file.thumb);
  }

  /** 把设备内路径拼成可下载的 HTTP URL */
  deviceUrl(devicePath: string): string {
    const portPart: string = (this.httpFilePort !== 0 && this.httpFilePort !== 80) ? (':' + this.httpFilePort) : '';
    return 'http://' + this.host + portPart + '/SMCAR/DOWNLOAD/' + devicePath.replace(/^\/+/, '');
  }

  /** 通过 HTTP 下载到沙箱文件：http://<host>[:httpFileServer]/SMCAR/DOWNLOAD/<设备完整路径> */
  async download(devicePath: string, savePath: string): Promise<number> {
    const file = fileIo.openSync(savePath,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      return await this.downloadToFd(devicePath, file.fd);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /**
   * 流式下载并直接写入已打开的文件描述符：收到一块写一块，大视频不会整体读进内存。
   * 支持进度回调与取消（ctr.cancelled = true 会中断本次请求）。
   */
  async downloadToFd(devicePath: string, dstFd: number,
                     onProgress?: (received: number, total: number) => void,
                     ctr?: DlControl): Promise<number> {
    const url: string = this.deviceUrl(devicePath);
    const req = http.createHttp();
    let written: number = 0;
    let stopped: string = '';

    const onData = (chunk: ArrayBuffer): void => {
      if (stopped.length > 0) {
        return;
      }
      if (ctr !== undefined && ctr.cancelled) {
        stopped = '已取消';
        try {
          req.destroy();
        } catch (e) {
        }
        return;
      }
      try {
        written += fileIo.writeSync(dstFd, chunk);
      } catch (err) {
        const e = err as BusinessError;
        stopped = e.message !== undefined ? e.message : '写入本地文件失败';
      }
    };
    const onProg = (info: http.DataReceiveProgressInfo): void => {
      if (onProgress !== undefined) {
        onProgress(info.receiveSize, info.totalSize);
      }
    };

    req.on('dataReceive', onData);
    req.on('dataReceiveProgress', onProg);
    try {
      let code: number = 0;
      try {
        code = await req.requestInStream(url, {
          method: http.RequestMethod.GET,
          connectTimeout: 8000,
          readTimeout: 120000
        });
      } catch (err) {
        if (ctr !== undefined && ctr.cancelled) {
          throw new Error('已取消');
        }
        throw err as Error;
      }
      if (ctr !== undefined && ctr.cancelled) {
        throw new Error('已取消');
      }
      if (code !== 200) {
        throw new Error('HTTP ' + code);
      }
      if (stopped.length > 0) {
        throw new Error(stopped);
      }
      if (written === 0) {
        throw new Error('空响应');
      }
      return written;
    } finally {
      req.off('dataReceive', onData);
      req.off('dataReceiveProgress', onProg);
      req.destroy();
    }
  }

  async close(): Promise<void> {
    this.stopHeartbeat();
    try {
      await this.request(258, null, null, '', 1000);
    } catch (e) {
    }
    if (this.tcp !== null) {
      try {
        await this.tcp.close();
      } catch (e) {
      }
      this.tcp = null;
    }
    this.onState('已断开');
  }
}
