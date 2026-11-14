/**
 * AppLog —— 应用内运行日志。
 *
 * - 内存环形缓冲（最近 500 条），供「我的 → 运行日志」实时查看；
 * - 同时落盘到沙箱 filesDir/app.log（超过 512KB 自动清空重来），方便事后排查；
 * - 每条日志仍会输出到 hilog（tag 见各调用处），可用 hdc hilog 过滤。
 */
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';

/** 一条日志 */
export interface LogEntry {
  time: string;
  level: string;
  tag: string;
  msg: string;
}

const MAX_MEM: number = 500;
const MAX_FILE: number = 512 * 1024;
const TAIL_BYTES: number = 48 * 1024;
const DOMAIN: number = 0x0000;

export class AppLog {
  private static inst: AppLog | null = null;

  static instance(): AppLog {
    if (AppLog.inst === null) {
      AppLog.inst = new AppLog();
    }
    return AppLog.inst;
  }

  private entries: LogEntry[] = [];
  private filePath: string = '';

  /** 页面启动时调用一次，绑定沙箱路径并恢复上次会话的尾部日志 */
  init(ctx: common.UIAbilityContext): void {
    if (this.filePath.length > 0) {
      return;
    }
    this.filePath = ctx.filesDir + '/app.log';
    this.rotateIfNeeded();
    this.loadTail();
    this.info('AppLog', '日志已启动，文件：' + this.filePath);
  }

  logPath(): string {
    return this.filePath;
  }

  all(): LogEntry[] {
    return this.entries;
  }

  /** 最近 n 条日志拼成文本（复制用） */
  dump(onlyError: boolean): string {
    const lines: string[] = [];
    for (let i = 0; i < this.entries.length; i++) {
      const e = this.entries[i];
      if (onlyError && e.level !== 'E' && e.level !== 'W') {
        continue;
      }
      lines.push(e.time + ' ' + e.level + '/' + e.tag + ' ' + e.msg);
    }
    return lines.join('\n');
  }

  info(tag: string, msg: string): void {
    this.add('I', tag, msg);
  }

  warn(tag: string, msg: string): void {
    this.add('W', tag, msg);
  }

  error(tag: string, msg: string): void {
    this.add('E', tag, msg);
  }

  /** 协议收发 */
  proto(tag: string, msg: string): void {
    this.add('P', tag, msg);
  }

  clear(): void {
    this.entries = [];
    if (this.filePath.length > 0) {
      try {
        const f = fileIo.openSync(this.filePath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        fileIo.closeSync(f);
      } catch (err) {
      }
    }
  }

  private add(level: string, tag: string, msg: string): void {
    const entry: LogEntry = {
      time: this.now(),
      level: level,
      tag: tag,
      msg: msg.length > 600 ? msg.substring(0, 600) + '…' : msg
    };
    this.entries.push(entry);
    if (this.entries.length > MAX_MEM) {
      this.entries.shift();
    }
    const text: string = entry.time + ' ' + level + '/' + tag + ' ' + entry.msg;
    if (level === 'E') {
      hilog.error(DOMAIN, tag, '%{public}s', text);
    } else if (level === 'W') {
      hilog.warn(DOMAIN, tag, '%{public}s', text);
    } else {
      hilog.info(DOMAIN, tag, '%{public}s', text);
    }
    this.append(entry);
  }

  private append(entry: LogEntry): void {
    if (this.filePath.length === 0) {
      return;
    }
    try {
      const line: string = entry.time + ' ' + entry.level + '/' + entry.tag + ' ' + entry.msg + '\n';
      const f = fileIo.openSync(this.filePath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.APPEND);
      fileIo.writeSync(f.fd, line);
      fileIo.closeSync(f);
    } catch (err) {
    }
  }

  private rotateIfNeeded(): void {
    try {
      const stat = fileIo.statSync(this.filePath);
      if (stat.size > MAX_FILE) {
        const f = fileIo.openSync(this.filePath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        fileIo.closeSync(f);
      }
    } catch (err) {
    }
  }

  /** 恢复上次会话尾部日志（最多 200 条） */
  private loadTail(): void {
    try {
      const stat = fileIo.statSync(this.filePath);
      const total: number = stat.size;
      if (total <= 0) {
        return;
      }
      const len: number = total > TAIL_BYTES ? TAIL_BYTES : total;
      const offset: number = total - len;
      const buf: ArrayBuffer = new ArrayBuffer(len);
      const f = fileIo.openSync(this.filePath, fileIo.OpenMode.READ_ONLY);
      fileIo.readSync(f.fd, buf, { offset: offset, length: len });
      fileIo.closeSync(f);
      const decoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeToString(new Uint8Array(buf));
      const lines: string[] = text.split('\n');
      const start: number = lines.length > 200 ? lines.length - 200 : 0;
      for (let i = start; i < lines.length; i++) {
        const line: string = lines[i].trim();
        if (line.length === 0) {
          continue;
        }
        const parsed: LogEntry = this.parseLine(line);
        if (parsed.msg.length > 0) {
          this.entries.push(parsed);
        }
      }
    } catch (err) {
    }
  }

  private parseLine(line: string): LogEntry {
    // 格式：HH:mm:ss.SSS L/tag msg
    const e: LogEntry = { time: '', level: 'I', tag: '', msg: line };
    const firstSpace: number = line.indexOf(' ');
    if (firstSpace <= 0) {
      return e;
    }
    e.time = line.substring(0, firstSpace);
    const secondSpace: number = line.indexOf(' ', firstSpace + 1);
    const head: string = secondSpace > 0 ? line.substring(firstSpace + 1, secondSpace) : '';
    const rest: string = secondSpace > 0 ? line.substring(secondSpace + 1) : '';
    const slash: number = head.indexOf('/');
    if (slash > 0) {
      e.level = head.substring(0, slash);
      e.tag = head.substring(slash + 1);
      e.msg = rest;
    }
    return e;
  }

  private now(): string {
    const d = new Date();
    return this.pad(d.getHours()) + ':' + this.pad(d.getMinutes()) + ':' +
      this.pad(d.getSeconds()) + '.' + this.pad3(d.getMilliseconds());
  }

  private pad(v: number): string {
    return v < 10 ? '0' + v : '' + v;
  }

  private pad3(v: number): string {
    if (v < 10) {
      return '00' + v;
    }
    if (v < 100) {
      return '0' + v;
    }
    return '' + v;
  }
}
