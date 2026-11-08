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
  residual_life?: string;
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

export class AmbaClient {
  private host: string = DEFAULT_HOST;
  private port: number = DEFAULT_PORT;
  private tcp: socket.TCPSocket | null = null;
  private rx: Uint8Array = new Uint8Array(0);
  private pending: Map<number, PendingEntry> = new Map<number, PendingEntry>();
  private hbTimer: number = -1;
  private lastMsg1: number = 0;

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

  private onFrame(msgId: number, body: string): void {
    if (msgId === 1) {
      this.lastMsg1 = Date.now();
    }
    const p: PendingEntry | undefined = this.pending.get(msgId);
    if (p !== undefined) {
      this.pending.delete(msgId);
      clearTimeout(p.timer);
      p.resolve(body);
    }
  }

  private sendFrame(msgId: number, body: string): void {
    if (this.tcp === null) {
      throw new Error('socket not connected');
    }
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

  // ---------------- 业务 ----------------

  async connect(timeoutMs: number = 6000): Promise<void> {
    if (this.tcp !== null) {
      return;
    }
    const tcp: socket.TCPSocket = socket.constructTCPSocketInstance();
    tcp.on('message', (info: socket.SocketMessageInfo) => {
      this.feed(new Uint8Array(info.message));
    });
    tcp.on('close', () => {
      this.onState('连接已断开');
      this.stopHeartbeat();
    });
    tcp.on('error', (err: BusinessError) => {
      this.onState('socket 错误: ' + err.message);
    });
    await tcp.connect({ address: { address: this.host, port: this.port }, timeout: timeoutMs });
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
    this.hbTimer = setInterval(() => {
      this.request(1, null, 'date_time', '', 3000).then((body: string) => {
        // 心跳响应（type=app_status 等），无需处理
      }).catch(() => {
      });
      if (Date.now() - this.lastMsg1 > 11000) {
        this.onState('心跳超时');
      }
    }, 4000);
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

  /** 设置单项参数（msg_id=2，type=键名） */
  async setParam(key: string, value: string): Promise<void> {
    await this.request(2, value, key);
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

  /** 通过 HTTP 下载：http://<host>[:httpFileServer]/SMCAR/DOWNLOAD/<设备完整路径> */
  async download(devicePath: string, savePath: string): Promise<number> {    const portPart: string = (this.httpFilePort !== 0 && this.httpFilePort !== 80) ? (':' + this.httpFilePort) : '';
    const url: string = 'http://' + this.host + portPart + '/SMCAR/DOWNLOAD/' + devicePath.replace(/^\/+/, '');
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 60000
      });
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      const buf = resp.result as ArrayBuffer;
      const file = fileIo.openSync(savePath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, buf);
      fileIo.closeSync(file);
      return buf.byteLength;
    } finally {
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
