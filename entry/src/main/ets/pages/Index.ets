import { AmbaClient, DeviceInfo, SdInfo, DvrFile, TakePhotoResult } from '../common/AmbaClient';
import { common } from '@kit.AbilityKit';
import { promptAction, window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { IjkMediaPlayer, OnPreparedListener, OnErrorListener } from '@ohos/ijkplayer';

const PRIMARY: string = '#F54359';
const DARK: string = '#111C24';
const GRAY: string = '#8D8D8D';
const LIGHT_GRAY: string = '#B5B9C0';

interface DateGroup {
  date: string;
  files: DvrFile[];
}

@Entry
@Component
struct Index {
  private client: AmbaClient = new AmbaClient();
  private ctx: common.UIAbilityContext | null = null;
  private player: IjkMediaPlayer | null = null;
  private xcContext: object | null = null;

  @State tab: number = 0;
  @State status: string = '未连接';
  @State connected: boolean = false;
  @State connecting: boolean = false;
  @State deviceInfo: DeviceInfo = {};
  @State sdInfo: SdInfo = {};
  @State resolution: string = '2K';
  @State sdShort: string = '存储卡';
  @State rtspUrl: string = 'rtsp://192.168.42.1/ch1/sub/av_stream';
  @State latestName: string = '';
  @State latestThumb: string = '';
  @State albumKind: number = 0;
  @State albumFiles: DvrFile[] = [];
  @State groups: DateGroup[] = [];
  @State albumLoading: boolean = false;
  @State albumTotal: number = 0;
  @State editMode: boolean = false;
  @State selectedNames: string[] = [];
  @State downloadingName: string = '';
  @State playerState: string = 'idle';
  @State playerError: string = '';
  @State isFullscreen: boolean = false;
  @State captureBusy: boolean = false;
  @State recordBusy: boolean = false;
  @State previewVisible: boolean = false;
  @State previewName: string = '';
  @State previewPath: string = '';
  @State previewIsVideo: boolean = false;
  @State previewIndex: number = 0;
  @State previewTotal: number = 0;
  @State saving: boolean = false;
  private videoController: VideoController = new VideoController();

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    this.client.onState = (s: string): void => {
      this.status = s;
      if (s.indexOf('已连接') >= 0) {
        this.connected = true;
      }
    };
    this.rtspUrl = this.client.liveUrl;
    this.tryAutoConnect();
  }

  aboutToDisappear(): void {
    this.releasePlayer();
    this.client.close().catch(() => {
    });
  }

  onBackPress(): boolean {
    if (this.previewVisible) {
      this.closePreview();
      return true;
    }
    if (this.isFullscreen) {
      this.exitFullscreen();
      return true;
    }
    return false;
  }

  // ---------------- 连接 / 数据 ----------------

  async tryAutoConnect(): Promise<void> {
    if (this.connected || this.connecting) {
      return;
    }
    this.connecting = true;
    this.status = '正在检测设备…';
    try {
      await this.client.connect(2500);
      this.connected = true;
      this.rtspUrl = this.client.liveUrl;
      await this.loadAll();
    } catch (err) {
      this.connected = false;
      this.status = '未连接';
    } finally {
      this.connecting = false;
    }
  }

  async doConnect(): Promise<void> {
    if (this.connecting) {
      return;
    }
    this.connecting = true;
    this.status = '连接中…';
    try {
      await this.client.connect(6000);
      this.connected = true;
      this.rtspUrl = this.client.liveUrl;
      await this.loadAll();
      this.toast('设备连接成功');
    } catch (err) {
      this.connected = false;
      this.status = '连接失败';
      this.toast('连接失败：' + (err as Error).message);
    } finally {
      this.connecting = false;
    }
  }

  async doDisconnect(): Promise<void> {
    this.releasePlayer();
    await this.client.close();
    this.connected = false;
    this.status = '已断开';
  }

  async loadAll(): Promise<void> {
    try {
      this.deviceInfo = await this.client.getDeviceInfo();
      await this.client.refreshDirs();
      this.sdInfo = await this.client.getSdInfo();
      await this.loadParamsSummary();
      await this.loadLatest();
      await this.loadAlbum();
    } catch (err) {
      this.toast('读取设备信息失败：' + (err as Error).message);
    }
  }

  async loadParamsSummary(): Promise<void> {
    try {
      const params = await this.client.getAllParams();
      for (let i = 0; i < params.length; i++) {
        const res = params[i]['resolution'];
        if (res !== undefined && res.length > 0) {
          this.resolution = res;
        }
      }
    } catch (err) {
    }
    if (this.sdInfo.total_space !== undefined && this.sdInfo.total_space > 0) {
      this.sdShort = '存储卡 ' + this.fmtGb(this.sdInfo.total_space);
    } else if (this.sdInfo.total_space === -1) {
      this.sdShort = '存储卡缺失';
    } else {
      this.sdShort = '存储卡异常';
    }
  }

  async loadLatest(): Promise<void> {
    try {
      const part = await this.client.getFileList('normal', 0);
      if (part.length > 0) {
        this.latestName = part[0].name;
        this.latestThumb = this.client.thumbUrl(part[0]);
      } else {
        this.latestName = '';
        this.latestThumb = '';
      }
    } catch (err) {
    }
  }

  async loadAlbum(): Promise<void> {
    this.albumLoading = true;
    try {
      const kindStr = this.albumKind === 1 ? 'event' : (this.albumKind === 2 ? 'image' : 'normal');
      const all: DvrFile[] = [];
      let offset = 0;
      for (let page = 0; page < 10; page++) {
        const part = await this.client.getFileList(kindStr, offset);
        for (let i = 0; i < part.length; i++) {
          all.push(part[i]);
        }
        this.albumTotal = this.client.lastTotal;
        if (part.length < 20 || all.length >= this.albumTotal) {
          break;
        }
        offset += 20;
      }
      this.albumFiles = all;
      this.buildGroups();
    } catch (err) {
      this.toast('读取列表失败：' + (err as Error).message);
    } finally {
      this.albumLoading = false;
    }
  }

  buildGroups(): void {
    const out: DateGroup[] = [];
    for (let i = 0; i < this.albumFiles.length; i++) {
      const f = this.albumFiles[i];
      const date = this.fileDate(f.name);
      if (out.length === 0 || out[out.length - 1].date !== date) {
        const g: DateGroup = { date: date, files: [] };
        out.push(g);
      }
      out[out.length - 1].files.push(f);
    }
    this.groups = out;
  }

  async download(f: DvrFile): Promise<void> {
    if (this.downloadingName.length > 0) {
      this.toast('正在下载，请稍候');
      return;
    }
    this.downloadingName = f.name;
    this.toast('开始下载：' + f.name);
    try {
      const dir = this.ctx !== null ? (this.ctx as common.UIAbilityContext).filesDir : '';
      const savePath = dir + '/' + f.name;
      const bytes = await this.client.download(f.path, savePath);
      this.toast('已保存 ' + this.fmtSize(bytes) + '：' + f.name);
    } catch (err) {
      this.toast('下载失败：' + (err as Error).message);
    } finally {
      this.downloadingName = '';
    }
  }

  async downloadSelected(): Promise<void> {
    const names = this.selectedNames;
    for (let i = 0; i < names.length; i++) {
      for (let j = 0; j < this.albumFiles.length; j++) {
        if (this.albumFiles[j].name === names[i]) {
          await this.download(this.albumFiles[j]);
        }
      }
    }
    this.selectedNames = [];
    this.editMode = false;
  }

  toggleSelect(name: string): void {
    const next: string[] = [];
    let found = false;
    for (let i = 0; i < this.selectedNames.length; i++) {
      if (this.selectedNames[i] === name) {
        found = true;
      } else {
        next.push(this.selectedNames[i]);
      }
    }
    if (!found) {
      next.push(name);
    }
    this.selectedNames = next;
  }

  isSelected(name: string): boolean {
    for (let i = 0; i < this.selectedNames.length; i++) {
      if (this.selectedNames[i] === name) {
        return true;
      }
    }
    return false;
  }

  // ---------------- 预览 / 保存到相册 ----------------

  isVideoName(name: string): boolean {
    return name.toLowerCase().endsWith('.mp4');
  }

  imageExt(name: string): string {
    const i = name.lastIndexOf('.');
    let ext = i >= 0 ? name.substring(i + 1).toLowerCase() : 'jpg';
    if (ext === 'jpeg') {
      ext = 'jpg';
    }
    if (ext !== 'jpg' && ext !== 'png' && ext !== 'heic') {
      ext = 'jpg';
    }
    return ext;
  }

  openPreview(f: DvrFile): void {
    let idx = 0;
    for (let i = 0; i < this.albumFiles.length; i++) {
      if (this.albumFiles[i].name === f.name) {
        idx = i;
        break;
      }
    }
    this.previewIndex = idx;
    this.previewTotal = this.albumFiles.length;
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
    this.previewVisible = true;
  }

  closePreview(): void {
    try {
      this.videoController.stop();
    } catch (e) {
    }
    this.previewVisible = false;
  }

  previewPrev(): void {
    if (this.previewIndex <= 0 || this.albumFiles.length === 0) {
      return;
    }
    this.previewIndex = this.previewIndex - 1;
    const f = this.albumFiles[this.previewIndex];
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
  }

  previewNext(): void {
    if (this.previewIndex >= this.albumFiles.length - 1) {
      return;
    }
    this.previewIndex = this.previewIndex + 1;
    const f = this.albumFiles[this.previewIndex];
    this.previewName = f.name;
    this.previewPath = f.path;
    this.previewIsVideo = this.isVideoName(f.name);
  }

  /** 下载到应用沙箱后写入系统相册（需在 SaveButton 授权窗口内调用） */
  private async saveOneToAlbum(name: string, devicePath: string, isVideo: boolean): Promise<boolean> {
    if (this.ctx === null) {
      return false;
    }
    const ctx = this.ctx as common.UIAbilityContext;
    const tempPath = ctx.filesDir + '/_save_' + Date.now() + '_' + name;
    try {
      await this.client.download(devicePath, tempPath);
      const ph = photoAccessHelper.getPhotoAccessHelper(ctx);
      const dot = name.lastIndexOf('.');
      const titleBase = dot > 0 ? name.substring(0, dot) : name;
      const ext = isVideo ? 'mp4' : this.imageExt(name);
      const uri = await ph.createAsset(
        isVideo ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE,
        ext,
        { title: 'LynkCo_' + titleBase });
      const src = fileIo.openSync(tempPath, fileIo.OpenMode.READ_ONLY);
      const dst = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE);
      fileIo.copyFileSync(src.fd, dst.fd);
      fileIo.closeSync(src);
      fileIo.closeSync(dst);
      fileIo.unlinkSync(tempPath);
      return true;
    } catch (err) {
      return false;
    }
  }

  async onSaveCurrent(): Promise<void> {
    if (this.saving || this.previewPath.length === 0) {
      return;
    }
    this.saving = true;
    const ok = await this.saveOneToAlbum(this.previewName, this.previewPath, this.previewIsVideo);
    this.saving = false;
    this.toast(ok ? '已保存到相册' : '保存失败，请重试');
  }

  async onSaveSelected(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    let ok = 0;
    let total = 0;
    for (let i = 0; i < this.albumFiles.length; i++) {
      const f = this.albumFiles[i];
      if (this.isSelected(f.name)) {
        total++;
        const r = await this.saveOneToAlbum(f.name, f.path, this.isVideoName(f.name));
        if (r) {
          ok++;
        }
      }
    }
    this.saving = false;
    this.toast('已保存 ' + ok + '/' + total + ' 个文件到相册');
    if (ok > 0) {
      this.selectedNames = [];
      this.editMode = false;
    }
  }

  // ---------------- 实时播放器（ijkplayer） ----------------

  startPlayer(): void {
    if (!this.connected || this.xcContext === null) {
      return;
    }
    if (this.playerState === 'loading' || this.playerState === 'playing') {
      return;
    }
    this.playerState = 'loading';
    this.playerError = '';
    const p = IjkMediaPlayer.getInstance();
    this.player = p;
    try {
      p.release();
    } catch (e) {
    }
    p.setContext(this.xcContext, 'dvr_live');
    p.native_setup();
    // RTSP over TCP + 弱网/直播参数
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'rtsp_transport', 'tcp');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'timeout', '5000000');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_FORMAT, 'connect_timeout', '5000000');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'infbuf', '1');
    p.setOption(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'max_cached_duration', '3000');
    p.setOptionLong(IjkMediaPlayer.OPT_CATEGORY_PLAYER, 'framedrop', '1');

    const page = this;
    const onPrepared: OnPreparedListener = {
      onPrepared: () => {
        page.playerState = 'playing';
        page.playerError = '';
      }
    };
    const onError: OnErrorListener = {
      onError: (what: number, extra: number) => {
        page.playerState = 'error';
        page.playerError = 'what=' + what + ', extra=' + extra;
      }
    };
    p.setOnPreparedListener(onPrepared);
    p.setOnErrorListener(onError);
    p.setMessageListener();
    p.setDataSource(this.rtspUrl);
    p.prepareAsync();
    p.start();
  }

  stopPlayer(clearContext: boolean): void {
    if (this.player !== null) {
      try {
        this.player.stop();
        this.player.release();
      } catch (e) {
      }
      this.player = null;
    }
    this.playerState = 'idle';
    this.playerError = '';
    if (clearContext) {
      this.xcContext = null;
    }
  }

  releasePlayer(): void {
    this.stopPlayer(true);
  }

  retryPlayer(): void {
    this.stopPlayer(false);
    this.startPlayer();
  }

  // ---------------- 全屏 / 横屏 ----------------

  async enterFullscreen(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    this.isFullscreen = true;
    if (this.ctx === null) {
      return;
    }
    try {
      const win = await window.getLastWindow(this.ctx);
      await win.setPreferredOrientation(window.Orientation.LANDSCAPE);
      await win.setWindowLayoutFullScreen(true);
      await win.setWindowSystemBarEnable([]);
    } catch (err) {
      this.toast('横屏切换失败：' + (err as Error).message);
    }
  }

  async exitFullscreen(): Promise<void> {
    this.isFullscreen = false;
    if (this.ctx === null) {
      return;
    }
    try {
      const win = await window.getLastWindow(this.ctx);
      await win.setPreferredOrientation(window.Orientation.PORTRAIT);
      await win.setWindowLayoutFullScreen(false);
      await win.setWindowSystemBarEnable(['status', 'navigation']);
    } catch (err) {
    }
  }

  // ---------------- 抓拍 / 紧急视频 ----------------

  async doCapture(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    if (this.captureBusy) {
      return;
    }
    this.captureBusy = true;
    try {
      const r: TakePhotoResult = await this.client.capture();
      const rval = r.rval !== undefined ? r.rval : -1;
      if (rval === 0) {
        this.toast('抓拍成功');
        const t = r.thumbnailUrl !== undefined ? r.thumbnailUrl : (r.url !== undefined ? r.url : '');
        if (t.length > 0) {
          this.latestThumb = this.client.deviceUrl(t);
          this.latestName = '刚刚拍摄';
        }
        if (this.albumKind === 2) {
          await this.loadAlbum();
        }
      } else {
        this.toast('抓拍失败（rval=' + rval + '）');
      }
    } catch (err) {
      this.toast('抓拍失败：' + (err as Error).message);
    } finally {
      this.captureBusy = false;
    }
  }

  async doEmergencyRecord(): Promise<void> {
    if (!this.connected) {
      this.toast('请先连接设备');
      return;
    }
    if (this.recordBusy) {
      return;
    }
    this.recordBusy = true;
    try {
      const r = await this.client.emergencyRecord();
      const rval = r.rval !== undefined ? r.rval : -1;
      if (rval === 0) {
        this.toast('已保存紧急视频');
        await this.loadLatest();
        if (this.albumKind === 1) {
          await this.loadAlbum();
        }
      } else {
        this.toast('紧急视频失败（rval=' + rval + '）');
      }
    } catch (err) {
      this.toast('紧急视频失败：' + (err as Error).message);
    } finally {
      this.recordBusy = false;
    }
  }

  // ---------------- 工具 ----------------

  toast(msg: string): void {
    promptAction.showToast({ message: msg, duration: 2500 });
  }

  fmt(v: string | undefined): string {
    return v === undefined ? '-' : v;
  }

  fmtGb(mb: number): string {
    return (mb / 1024).toFixed(0) + 'G';
  }

  fmtSize(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return (bytes / 1024 / 1024).toFixed(1) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(0) + ' KB';
    }
    return bytes + ' B';
  }

  fileTime(name: string): string {
    const parts = name.split('_');
    if (parts.length >= 3) {
      const d = parts[1];
      const t = parts[2];
      if (d.length === 8 && t.length >= 6) {
        return d.substring(4, 6) + '-' + d.substring(6, 8) + ' ' +
          t.substring(0, 2) + ':' + t.substring(2, 4) + ':' + t.substring(4, 6);
      }
    }
    return name;
  }

  fileDate(name: string): string {
    const parts = name.split('_');
    if (parts.length >= 2) {
      const d = parts[1];
      if (d.length === 8) {
        return d.substring(0, 4) + '-' + d.substring(4, 6) + '-' + d.substring(6, 8);
      }
    }
    return '未知日期';
  }

  showHelp(): void {
    AlertDialog.show({
      title: '连接说明',
      message: '1. 打开系统设置 → WLAN\n2. 连接记录仪热点（LYNCCO_* 等，初始密码 1234567890）\n3. 提示“无法上网”时选择保持连接\n4. 回到本应用点“连接设备”\n\n连接成功后即可查看实时画面、抓拍、紧急视频与图库。',
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  copyRtsp(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.rtspUrl);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.toast('已复制 RTSP 地址');
    }).catch(() => {
      this.toast('复制失败');
    });
  }

  // ---------------- UI builders ----------------

  @Builder TabBarItem(idx: number, icon: Resource, label: string) {
    Column({ space: 3 }) {
      Image(icon)
        .width(22)
        .height(22)
        .fillColor(this.tab === idx ? PRIMARY : GRAY)
      Text(label)
        .fontSize(10)
        .fontColor(this.tab === idx ? PRIMARY : GRAY)
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.tab = idx;
      if (idx === 1 && this.connected && this.albumFiles.length === 0) {
        this.loadAlbum();
      }
    })
  }

  @Builder ActionBtn(label: string, icon: Resource, cb: () => void) {
    Column({ space: 6 }) {
      Column() {
        Image(icon)
          .width(30)
          .height(30)
          .fillColor(Color.White)
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .backgroundColor('rgba(255,255,255,0.10)')
      .border({ width: 1, color: 'rgba(255,255,255,0.25)' })
      .justifyContent(FlexAlign.Center)

      Text(label)
        .fontSize(10)
        .fontColor(Color.White)
    }
    .onClick(cb)
  }

  switchAlbumKind(idx: number): void {
    if (this.albumKind === idx) {
      return;
    }
    this.albumKind = idx;
    this.editMode = false;
    this.selectedNames = [];
    this.loadAlbum();
  }

  @Builder AlbumTab(idx: number, label: string) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(14)
        .fontColor(this.albumKind === idx ? Color.White : GRAY)
        .padding({ top: 8, bottom: 2 })
        .onClick(() => {
          this.switchAlbumKind(idx);
        })
      Row()
        .width(this.albumKind === idx ? 20 : 0)
        .height(3)
        .backgroundColor(PRIMARY)
        .borderRadius(1.5)
    }
    .padding({ bottom: 6 })
    .onClick(() => {
      this.switchAlbumKind(idx);
    })
  }

  @Builder SectionTitle(title: string) {
    Text(title)
      .fontSize(12)
      .fontColor(GRAY)
      .width('100%')
      .padding({ left: 16, top: 16, bottom: 6 })
  }

  @Builder InfoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(15)
        .fontColor('#FFFFFF')
      Blank()
      Text(value)
        .fontSize(13)
        .fontColor('#B5B9C0')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)
      Text('›')
        .fontSize(18)
        .fontColor('#5A5A5A')
        .margin({ left: 4 })
    }
    .width('100%')
    .height(48)
    .padding({ left: 16, right: 12 })
  }

  @Builder VideoSurface() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({
        id: 'dvr_live',
        type: XComponentType.SURFACE,
        libraryname: 'ijkplayer_napi'
      })
        .onLoad((context: object) => {
          this.xcContext = context;
          this.startPlayer();
        })
        .onDestroy(() => {
          this.releasePlayer();
        })
        .width('100%')
        .height('100%')

      if (this.playerState !== 'playing') {
        Column({ space: 8 }) {
          if (this.playerState === 'error') {
            Text('实时画面加载失败')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text(this.playerError)
              .fontSize(10)
              .fontColor('#777777')
              .padding({ left: 24, right: 24 })
            Button('重试')
              .height(30)
              .fontSize(12)
              .backgroundColor('rgba(255,255,255,0.15)')
              .fontColor(Color.White)
              .onClick(() => {
                this.retryPlayer();
              })
          } else {
            LoadingProgress()
              .width(32)
              .height(32)
              .color(PRIMARY)
            Text('正在连接视频流…')
              .fontSize(12)
              .fontColor(LIGHT_GRAY)
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }

  @Builder CameraPage() {
    Column() {
      // 顶栏（全屏时隐藏）
      if (!this.isFullscreen) {
        Stack({ alignContent: Alignment.Center }) {
          Text('记录仪')
            .fontSize(17)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Medium)
          Row({ space: 18 }) {
            Blank()
            Image($r('app.media.ic_help'))
              .width(22)
              .height(22)
              .fillColor(Color.White)
              .onClick(() => {
                this.showHelp();
              })
            Image($r('app.media.ic_settings'))
              .width(22)
              .height(22)
              .fillColor(Color.White)
              .onClick(() => {
                this.tab = 2;
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
        }
        .width('100%')
        .height(56)
      }

      // 状态条：分辨率 / 存储卡 / 全屏
      if (!this.isFullscreen) {
        Row({ space: 8 }) {
          Row({ space: 4 }) {
            Text(this.resolution)
              .fontSize(12)
              .fontColor('#4FC3A1')
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(5)
          .backgroundColor('rgba(255,255,255,0.10)')
          .border({ width: 1, color: 'rgba(255,255,255,0.15)' })

          Row({ space: 4 }) {
            Image($r('app.media.ic_sd'))
              .width(14)
              .height(14)
              .fillColor(Color.White)
            Text(this.sdShort)
              .fontSize(12)
              .fontColor(Color.White)
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(5)
          .backgroundColor('rgba(255,255,255,0.10)')
          .border({ width: 1, color: 'rgba(255,255,255,0.15)' })

          Blank()

          Image($r('app.media.ic_volume'))
            .width(20)
            .height(20)
            .fillColor(Color.White)
          Image($r('app.media.ic_fullscreen'))
            .width(20)
            .height(20)
            .fillColor(Color.White)
            .onClick(() => {
              if (this.connected) {
                this.enterFullscreen();
              } else {
                this.toast('请先连接设备');
              }
            })
        }
        .width('100%')
        .height(44)
        .padding({ left: 10, right: 10 })
      }

      // 画面 + 底部操作
      Stack({ alignContent: Alignment.Bottom }) {
        if (!this.connected) {
          Column({ space: 12 }) {
            Image($r('app.media.ic_wifi'))
              .width(56)
              .height(56)
              .fillColor(PRIMARY)
            Text('设备 Wi-Fi')
              .fontSize(18)
              .fontColor(Color.White)
              .fontWeight(FontWeight.Medium)
            Text('请先在系统设置中连接记录仪 Wi-Fi')
              .fontSize(13)
              .fontColor(LIGHT_GRAY)
            Text('LYNCCO_* / 初始密码 1234567890')
              .fontSize(12)
              .fontColor(LIGHT_GRAY)
            Button(this.connecting ? '连接中…' : '连接设备')
              .width(171)
              .height(44)
              .borderRadius(22)
              .backgroundColor(this.connecting ? '#66333333' : PRIMARY)
              .fontColor(Color.White)
              .fontSize(16)
              .enabled(!this.connecting)
              .onClick(() => {
                this.doConnect();
              })
            Row({ space: 18 }) {
              Text('使用说明')
                .fontSize(13)
                .fontColor(PRIMARY)
                .onClick(() => {
                  this.showHelp();
                })
              Text('重试连接')
                .fontSize(13)
                .fontColor(LIGHT_GRAY)
                .onClick(() => {
                  this.tryAutoConnect();
                })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.isFullscreen) {
          this.VideoSurface()
        } else {
          Column() {
            Column() {
              this.VideoSurface()
            }
            .width('100%')
            .aspectRatio(16 / 9)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }

        Column({ space: 10 }) {
          if (!this.isFullscreen) {
            Row({ space: 10 }) {
              if (this.latestThumb.length > 0) {
                Image(this.latestThumb)
                  .width(84)
                  .height(50)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(4)
                  .backgroundColor('#222222')
                Column({ space: 2 }) {
                  Text('最新拍摄')
                    .fontSize(11)
                    .fontColor(LIGHT_GRAY)
                  Text(this.fileTime(this.latestName))
                    .fontSize(11)
                    .fontColor(Color.White)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              } else {
                Text(this.albumLoading ? '正在读取文件…' : '当前无拍摄文件')
                  .fontSize(12)
                  .fontColor('#7D7D7D')
                Blank()
              }
              Text('刷新')
                .fontSize(12)
                .fontColor(PRIMARY)
                .onClick(() => {
                  this.loadAll();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16 })
          }

          Row({ space: 40 }) {
            this.ActionBtn(this.captureBusy ? '抓拍中…' : '抓拍', $r('app.media.ic_capture'), () => {
              this.doCapture();
            })
            this.ActionBtn(this.recordBusy ? '录制中…' : '紧急视频', $r('app.media.ic_emergency'), () => {
              this.doEmergencyRecord();
            })
            this.ActionBtn('回放', $r('app.media.ic_play'), () => {
              this.tab = 1;
              this.loadAlbum();
            })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ top: 8 })

          if (this.isFullscreen) {
            Row() {
              Blank()
              Text('退出全屏')
                .fontSize(12)
                .fontColor(Color.White)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor('rgba(0,0,0,0.45)')
                .borderRadius(4)
                .onClick(() => {
                  this.exitFullscreen();
                })
            }
            .width('100%')
            .padding({ right: 16, bottom: 12 })
          } else {
            Row() {
            }
            .height(10)
          }
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor('#000000')
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder AlbumCell(f: DvrFile) {
    Column() {
      Stack({ alignContent: Alignment.BottomStart }) {
        Image(this.client.thumbUrl(f))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .backgroundColor('#1A1A1A')
        if (this.isVideoName(f.name)) {
          Row() {
            Image($r('app.media.ic_play'))
              .width(24)
              .height(24)
              .fillColor('rgba(255,255,255,0.9)')
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }
        Text(this.fileTime(f.name))
          .fontSize(9)
          .fontColor(Color.White)
          .backgroundColor('rgba(0,0,0,0.55)')
          .padding({ left: 3, right: 3, top: 1, bottom: 1 })
          .margin({ left: 3, bottom: 3 })
          .borderRadius(2)
        if (this.editMode) {
          Row() {
            Blank()
            Image($r('app.media.ic_check'))
              .width(14)
              .height(14)
              .fillColor(Color.White)
              .padding(3)
              .borderRadius(10)
              .backgroundColor(this.isSelected(f.name) ? PRIMARY : 'rgba(0,0,0,0.35)')
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ right: 4, top: 4 })
        }
      }
      .width('100%')
      .height('100%')
      .borderRadius(2)
      .clip(true)
      .border({ width: this.isSelected(f.name) ? 2 : 0, color: PRIMARY })
      .onClick(() => {
        if (this.editMode) {
          this.toggleSelect(f.name);
        } else {
          this.openPreview(f);
        }
      })
    }
    .width('33.33%')
    .height(90)
    .padding(1.5)
  }

  @Builder AlbumPage() {
    Column() {
      Row() {
        Text('图库')
          .fontSize(17)
          .fontColor(Color.White)
          .fontWeight(FontWeight.Medium)
        Blank()
        Text(this.editMode ? '完成' : '编辑')
          .fontSize(13)
          .fontColor(PRIMARY)
          .onClick(() => {
            this.editMode = !this.editMode;
            if (!this.editMode) {
              this.selectedNames = [];
            }
          })
      }
      .width('100%')
      .height(56)
      .padding({ left: 16, right: 16 })

      Row({ space: 28 }) {
        this.AlbumTab(0, '普通录像')
        this.AlbumTab(1, '紧急视频')
        this.AlbumTab(2, '图片')
      }
      .width('100%')
      .height(40)
      .padding({ left: 16 })

      if (this.albumLoading) {
        Column({ space: 8 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(PRIMARY)
          Text('加载中…')
            .fontSize(12)
            .fontColor(GRAY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.albumFiles.length === 0) {
        Column({ space: 8 }) {
          Image($r('app.media.ic_photo'))
            .width(48)
            .height(48)
            .fillColor('#333333')
          Text(this.connected ? '暂无文件' : '无法读取数据，请连接设备')
            .fontSize(13)
            .fontColor(GRAY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.groups, (g: DateGroup) => {
            ListItem() {
              Column() {
                Row({ space: 6 }) {
                  Image($r('app.media.ic_tab_album'))
                    .width(14)
                    .height(14)
                    .fillColor('#B5B9C0')
                  Text(g.date)
                    .fontSize(13)
                    .fontColor(LIGHT_GRAY)
                  Blank()
                  Text(g.files.length + ' 个文件')
                    .fontSize(11)
                    .fontColor('#7D7D7D')
                }
                .width('100%')
                .height(30)
                .padding({ left: 8, right: 8 })

                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(g.files, (f: DvrFile) => {
                    this.AlbumCell(f)
                  }, (f: DvrFile) => f.name)
                }
                .width('100%')
              }
              .width('100%')
            }
          }, (g: DateGroup) => g.date)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }

      if (this.editMode) {
        Row() {
          Text('已选择 ' + this.selectedNames.length + ' 项')
            .fontSize(13)
            .fontColor(Color.White)
          Blank()
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule
          })
            .height(32)
            .fontSize(12)
            .fontColor(Color.White)
            .backgroundColor(PRIMARY)
            .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.onSaveSelected();
              } else {
                this.toast('未获得保存授权');
              }
            })
        }
        .width('100%')
        .height(56)
        .padding({ left: 16, right: 16 })
        .backgroundColor('#1A1A1A')
      }
    }
    .width('100%')
    .height('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder MePage() {
    Scroll() {
      Column() {
        Column({ space: 8 }) {
          Image($r('app.media.startIcon'))
            .width(64)
            .height(64)
            .borderRadius(16)
          Text('领克记录仪')
            .fontSize(18)
            .fontColor(Color.White)
            .fontWeight(FontWeight.Medium)
          Text('协议测试版 v1.1.0')
            .fontSize(12)
            .fontColor(LIGHT_GRAY)
        }
        .width('100%')
        .height(190)
        .backgroundColor(DARK)
        .justifyContent(FlexAlign.Center)

        this.SectionTitle('设备信息')
        Column() {
          this.InfoRow('连接状态', this.status)
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('设备型号', this.fmt(this.deviceInfo.camera_type))
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('固件版本', this.fmt(this.deviceInfo.firm_ver))
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('硬件版本', this.fmt(this.deviceInfo.hardware_ver))
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('序列号', this.fmt(this.deviceInfo.serial_num))
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('参数版本', this.fmt(this.deviceInfo.param_version))
        }
        .backgroundColor('#1A1A1A')
        .borderRadius(12)
        .margin({ left: 12, right: 12 })

        this.SectionTitle('存储卡')
        Column() {
          this.InfoRow('总容量', this.sdInfo.total_space !== undefined ? this.sdInfo.total_space + ' MB' : '-')
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('剩余空间', this.sdInfo.free_space !== undefined ? this.sdInfo.free_space + ' MB' : '-')
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('健康状态', this.fmt(this.sdInfo.health_status))
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('剩余寿命', this.fmt(this.sdInfo.residual_life))
        }
        .backgroundColor('#1A1A1A')
        .borderRadius(12)
        .margin({ left: 12, right: 12 })

        this.SectionTitle('连接')
        Column() {
          this.InfoRow('设备地址', '192.168.42.1:7878')
          Divider().color('#2A2A2A').margin({ left: 16 })
          Row() {
            Text('RTSP 地址')
              .fontSize(15)
              .fontColor('#FFFFFF')
            Blank()
            Text(this.rtspUrl)
              .fontSize(12)
              .fontColor('#B5B9C0')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .textAlign(TextAlign.End)
            Text('复制')
              .fontSize(12)
              .fontColor(PRIMARY)
              .margin({ left: 8 })
              .onClick(() => {
                this.copyRtsp();
              })
          }
          .width('100%')
          .height(48)
          .padding({ left: 16, right: 12 })
          Divider().color('#2A2A2A').margin({ left: 16 })
          Row({ space: 10 }) {
            Button(this.connected ? '已连接' : (this.connecting ? '连接中…' : '连接设备'))
              .height(36)
              .fontSize(13)
              .backgroundColor(PRIMARY)
              .fontColor(Color.White)
              .enabled(!this.connected && !this.connecting)
              .onClick(() => {
                this.doConnect();
              })
            Button('断开')
              .height(36)
              .fontSize(13)
              .backgroundColor('#2A2A2A')
              .fontColor('#DDDDDD')
              .enabled(this.connected)
              .onClick(() => {
                this.doDisconnect();
              })
            Button('刷新')
              .height(36)
              .fontSize(13)
              .backgroundColor('#2A2A2A')
              .fontColor('#DDDDDD')
              .onClick(() => {
                this.loadAll();
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 12 })
        }
        .backgroundColor('#1A1A1A')
        .borderRadius(12)
        .margin({ left: 12, right: 12 })

        this.SectionTitle('关于')
        Column() {
          this.InfoRow('通信协议', '领克 S1 · Amba TCP 7878')
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('媒体协议', 'RTSP(ijkplayer) + HTTP 下载')
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('数据来源', '领克 App v4.2.9 脱壳逆向')
          Divider().color('#2A2A2A').margin({ left: 16 })
          this.InfoRow('版本', '1.1.0')
        }
        .backgroundColor('#1A1A1A')
        .borderRadius(12)
        .margin({ left: 12, right: 12 })

        Text('提示：先连接记录仪 Wi-Fi，再回到「记录仪」页连接设备')
          .fontSize(11)
          .fontColor('#666666')
          .width('100%')
          .padding({ left: 16, right: 16, top: 16, bottom: 8 })
      }
      .width('100%')
      .padding({ bottom: 24 })
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#000000')
  }

  @Builder PreviewOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.previewIsVideo) {
        Video({
          src: this.client.deviceUrl(this.previewPath),
          controller: this.videoController
        })
          .autoPlay(true)
          .controls(true)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      } else {
        Image(this.client.deviceUrl(this.previewPath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
      }

      Column() {
        Row({ space: 8 }) {
          Image($r('app.media.ic_back'))
            .width(24)
            .height(24)
            .fillColor(Color.White)
            .onClick(() => {
              this.closePreview();
            })
          Text(this.previewName)
            .fontSize(12)
            .fontColor(Color.White)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_TO_GALLERY,
            buttonType: ButtonType.Capsule
          })
            .height(32)
            .fontSize(12)
            .fontColor(Color.White)
            .backgroundColor(PRIMARY)
            .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.onSaveCurrent();
              } else {
                this.toast('未获得保存授权');
              }
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor('#80000000')

        Blank()

        Row({ space: 24 }) {
          Text('‹')
            .fontSize(30)
            .fontColor(this.previewIndex > 0 ? Color.White : '#555555')
            .onClick(() => {
              this.previewPrev();
            })
          Text((this.previewIndex + 1) + ' / ' + this.previewTotal)
            .fontSize(12)
            .fontColor(Color.White)
          Text('›')
            .fontSize(30)
            .fontColor(this.previewIndex < this.previewTotal - 1 ? Color.White : '#555555')
            .onClick(() => {
              this.previewNext();
            })
        }
        .width('100%')
        .height(60)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#80000000')
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }

  build() {
    Stack() {
      Column() {
        if (this.tab === 0) {
          this.CameraPage()
        } else if (this.tab === 1) {
          this.AlbumPage()
        } else {
          this.MePage()
        }

        if (!this.isFullscreen) {
          Row() {
            this.TabBarItem(0, $r('app.media.ic_tab_camera'), '记录仪')
            this.TabBarItem(1, $r('app.media.ic_tab_album'), '图库')
            this.TabBarItem(2, $r('app.media.ic_tab_me'), '我的')
          }
          .width('100%')
          .height(58)
          .backgroundColor(DARK)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')

      if (this.previewVisible) {
        this.PreviewOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }
}
