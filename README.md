# 领克记录仪（LynkCoDvr）HarmonyOS 客户端

参考领克 App v4.2.9 **脱壳逆向**得到的领克 S1 行车记录仪协议，实现的 HarmonyOS 测试客户端。

## 功能

- **连接**：手机连记录仪热点（`LYNCCO_*`，初始密码 `1234567890`）后，连接 `192.168.42.1:7878`
  - 私有 TCP 帧协议：`ABBC` + msg_id(4B BE) + body_len(4B BE) + JSON
  - 257 握手（sessionToken / rtspServer / httpFileServer）、11 设备信息、1280 三类目录、100 SD 卡、3 全部参数
  - 心跳：每 4s `msg_id=1, type=date_time`
- **实时画面**：RTSP（`@ohos/ijkplayer` 2.0.13），`rtsp_transport=tcp`、低延迟直播参数
- **图库**：普通录像 / 紧急视频 / 图片；按日期分组、3 列缩略图（HTTP `.thm`）、编辑多选
- **预览**：点击缩略图进入全屏预览；图片直接查看、视频用系统 `Video` 组件播放，支持左右切换
- **保存到相册**：预览页与编辑模式使用系统安全控件 `SaveButton` 授权，保存图片/视频到系统图库（无需声明受限权限）
- **设置页**（我的）：与主界面一致的深色主题
- **抓拍**：`msg_id=769`（响应 `TakePhotoJson`）
- **紧急视频**：`msg_id=517`
- **横屏全屏**：旋转横屏 + 隐藏系统栏，返回键退出

## 环境要求

- DevEco Studio（HarmonyOS SDK API 26 / 6.1+）
- ohpm 依赖：`@ohos/ijkplayer@2.0.13`（安装 `ohpm install` 自动拉取）
- 目标设备：HarmonyOS 手机（本项目在 LMR-AL10 / API 26 上验证）

## 构建

由于 **hvigor 不允许工程路径包含 `&`**，而当前工作区路径为 `E:\code\Link&coRecord`（含 `&`），
工程不能原地构建；仓库内的 `scripts/build-release.ps1` 会：

1. 把工程镜像到合法路径 `E:\code\LynkCoDvrBuild`
2. 执行 Release 构建
3. 把 HAP 拷回 `dist/`

```powershell
cd <repo>
powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
# 或构建并安装（需要已签名）
powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1 -Install
```

> 若把工程放在不含 `&` 的路径（如 `E:\code\LynkCoDvr`），可直接 `devecocli build --build-mode release`。

## 签名说明

- 正式 bundleName：`com.jetecho.lingkorecord`
- 本机现有签名材料只绑定旧包名，**正式包名需要先在 DevEco Studio 里自动签名**（登录华为账号）：
  File → Project Structure → Signing Configs → Automatically generate signature
- 未签名时脚本产出 `dist/entry-default-unsigned.hap`（可编译，不可安装）
- 仓库**不包含**任何签名证书/密码/密钥

## 目录结构

```
AppScope/                 应用级配置（bundleName、图标、名称）
entry/src/main/
  module.json5            模块与权限（INTERNET / GET_NETWORK_INFO）
  ets/
    entryability/         入口 Ability（深色系统栏）
    common/AmbaClient.ets 记录仪控制协议客户端（TCP 7878 / 下载 / 抓拍 / 紧急视频）
    pages/Index.ets       三 Tab UI（记录仪 / 图库 / 我的）+ ijkplayer 实时画面
  resources/base/media/   SVG 图标
scripts/build-release.ps1 镜像构建脚本
```

## 协议与逆向资料

协议依据（本仓库外）：`E:\code\Link&coRecord\_rea_work\S1-protocol-report.md`
（含消息 ID 表、握手响应、JSON 结构、RTSP/下载地址、验证清单）。

## 免责声明

本项目仅供**个人自有设备**的协议学习与鸿蒙适配测试使用，禁止用于未经授权的设备访问或商业用途。
应用与协议相关的商标、软件著作权归其权利人所有。
