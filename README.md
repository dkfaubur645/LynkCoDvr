# 领克记录仪 · HarmonyOS 客户端

> LynkCoDvr —— 用 HarmonyOS（ArkTS / ArkUI）实现的领克 S1 行车记录仪客户端。
> 控制协议来自对**领克 App v4.2.9** 的脱壳逆向分析，用于验证协议在鸿蒙侧的可行性。

[![License: MIT](https://img.shields.io/badge/License-MIT-3BE8B0.svg)](LICENSE)
[![HarmonyOS](https://img.shields.io/badge/HarmonyOS-API%2026-000000.svg)](https://developer.huawei.com/consumer/cn/harmonyos/)
[![Version](https://img.shields.io/badge/version-1.1.0-3BE8B0.svg)](AppScope/app.json5)
[![ArkTS](https://img.shields.io/badge/ArkTS-ArkUI-3178C6.svg)](https://developer.huawei.com/consumer/cn/arkts/)

> [!WARNING]
> 本项目仅供**个人自有设备**的协议学习与鸿蒙适配测试使用，与领克（Lynk & Co）、海康威视（Hikvision）官方无关。
> 请勿用于未经授权的设备访问或商业用途，详见文末[免责声明](#免责声明)。

## 功能特性

| 模块 | 说明 |
| --- | --- |
| **设备连接** | 手机连接记录仪热点（`LYNCCO_*`，初始密码 `1234567890`）后，连接 `192.168.42.1:7878` |
| **私有帧协议** | `ABBC` + `msg_id`(4B BE) + `body_len`(4B BE) + JSON，见[协议速查](#协议速查) |
| **连接管理** | 257 握手（`sessionToken` / `rtspServer` / `httpFileServer`）、设备信息、三类目录、SD 卡、全部参数；每 4 s 心跳，30 s 无帧自动重连 |
| **实时画面** | RTSP 拉流（`@ohos/ijkplayer` 2.0.13），`rtsp_transport=tcp` + 低延迟直播参数 |
| **图库** | 普通录像 / 紧急视频 / 图片三类，按日期分组，3 列缩略图（HTTP `.thm`），支持多选编辑 |
| **预览** | 点击缩略图进入全屏预览；图片直接查看，视频用系统 `Video` 组件播放，支持左右切换 |
| **保存到相册** | 预览页与编辑模式通过系统安全控件 `SaveButton` 授权，图片/视频直接写入系统图库，**无需声明受限权限** |
| **抓拍 / 紧急视频** | 抓拍 `msg_id=769`（返回 `TakePhotoJson`），紧急视频 `msg_id=517` |
| **记录仪设置** | 录像时录音、紧急录像灵敏度（`msg 9` 动态档位）、记录仪 Wi-Fi 名称与密码（`1552` / `1554`）、格式化 TF 卡 |
| **状态面板** | 分辨率、固件版本、SD 卡容量 / 健康状态 / 剩余寿命，设备信息与 RTSP 地址复制 |
| **运行日志** | 记录协议帧与错误，可复制、清空，便于排查连接问题 |
| **界面** | 深色主题、三 Tab（记录仪 / 图库 / 我的）、横屏全屏（隐藏系统栏，返回键退出）、Wi-Fi 连接引导 |

## 环境要求

| 项目 | 要求 |
| --- | --- |
| 开发工具 | [DevEco Studio](https://developer.huawei.com/consumer/cn/deveco-studio/)，HarmonyOS SDK **API 26 / 6.1+** |
| 依赖管理 | ohpm，依赖 `@ohos/ijkplayer@2.0.13`（`ohpm install` 自动拉取） |
| 目标设备 | HarmonyOS 手机（本项目在 **LMR-AL10 / API 26** 上验证） |
| 系统权限 | `ohos.permission.INTERNET`、`ohos.permission.GET_NETWORK_INFO`、`ohos.permission.GET_WIFI_INFO` |

## 快速开始

### 1. 获取代码与依赖

```bash
git clone https://github.com/jetecho/LynkCoDvr.git
cd LynkCoDvr
ohpm install
```

### 2. 配置签名

正式包名 `com.jetecho.lingkorecord`，签名材料需与本机华为账号绑定：

1. 用 DevEco Studio 打开工程；
2. `File → Project Structure → Signing Configs`；
3. 勾选 **Automatically generate signature** 并登录华为账号。

> 仓库**不包含**任何证书、密码或密钥。DevEco 生成的签名配置只写入本地 `build-profile.json5`，
> **提交前请勿把本机 `signingConfigs` 一起提交**（仓库中的版本为空数组）。

### 3. 构建与安装

用 DevEco Studio 直接 `Run 'entry'`，或使用命令行：

```bash
devecocli build --build-mode release
```

产物位于 `entry/build/default/outputs/default/`，安装到设备：

```bash
hdc install -r entry-default-signed.hap
```

#### 工程路径含 `&` 时

hvigor 只接受 `[A-Za-z0-9-_.()@ ]` 等字符，路径含 `&` 会导致构建失败。
此时可用仓库内的镜像构建脚本（把工程镜像到合法路径再构建，并把 HAP 回拷到 `dist/`）：

```powershell
cd <repo>
powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1
# 构建并安装（需要已签名、设备已连接）
powershell -ExecutionPolicy Bypass -File .\scripts\build-release.ps1 -Install
```

> 脚本内的源路径、镜像路径、`hdc` 与 `devecocli` 路径写在文件顶部，请按本机环境调整。
> 未签名时脚本产出 `dist/entry-default-unsigned.hap`（可编译，不可安装）。

### 4. 连接记录仪并使用

在系统「WLAN 设置」中连接记录仪热点（SSID 形如 `LYNCCO_*`，初始密码 `1234567890`），
再回到应用「记录仪」页点击**连接设备**。三方应用无法代替系统连接已保存的 Wi-Fi，
因此应用只负责判断与引导，连接动作需在系统设置中完成。

## 协议速查

控制通道为 **TCP `192.168.42.1:7878`**，帧结构固定：

```
+----------+----------------+----------------+---------------------------+
| "ABBC"   | msg_id (BE)    | body_len (BE)  | UTF-8 JSON body           |
| 4 bytes  | 4 bytes        | 4 bytes        | body_len bytes            |
+----------+----------------+----------------+---------------------------+
```

请求体：`{"token":<sessionToken>,"msg_id":<n>,"param":<string|null>,"type":<string|null>}`；
设备推送帧的帧头可能为 `0xFFFFFFFF`，真实 `msg_id` 在 JSON 内。

| `msg_id` | 用途 |
| --- | --- |
| `1` | 心跳 / 时间同步（`type=date_time`），每 4 s |
| `2` | 写入单项参数（`type` 为参数名，`param` 为值） |
| `3` | 读取全部参数 |
| `4` / `32` | 格式化 SD 卡（`param=D:`），设备以 `32` 回报设置完成 |
| `9` | 查询参数可选档位（如紧急录像灵敏度） |
| `11` | 设备信息（型号 / 固件 / 硬件 / 序列号 …） |
| `100` | SD 卡状态（容量 / 健康 / 剩余寿命） |
| `257` | 握手：`sessionToken`、`rtspServer`、`httpFileServer` |
| `258` | 断开连接 |
| `517` | 立即录制紧急视频 |
| `769` | 抓拍（返回 `TakePhotoJson{url, thumbnailUrl, rval}`） |
| `1280` | 普通 / 紧急 / 图片三类目录 |
| `1288` / `1289` / `1290` | 三类目录的文件列表（`param` 为分页偏移 `0/20/40…`） |
| `1552` / `1554` | 修改记录仪 Wi-Fi 名称与密码（`1554` 携带频段） |

**媒体通道**

- 实时流：`rtsp://192.168.42.1/ch1/sub/av_stream`（实际地址以 257 响应的 `rtspServer` 为准），`rtsp_transport=tcp`
- 文件下载：`http://192.168.42.1[:httpFileServer]/SMCAR/DOWNLOAD/<设备内完整路径>`
- 缩略图：取同名 `.thm` 文件（例如 `xxx.mp4` → `xxx.thm`）

## 目录结构

```
AppScope/                       应用级配置（bundleName / 版本 / 图标 / 名称）
entry/src/main/
  module.json5                  模块声明与权限（INTERNET / GET_NETWORK_INFO / GET_WIFI_INFO）
  ets/
    entryability/               入口 Ability（深色系统栏）
    entrybackupability/         备份扩展 Ability
    common/AmbaClient.ets       控制协议客户端（TCP 7878 / 握手 / 目录 / 下载 / 抓拍 / 参数）
    common/AppLog.ets           运行日志
    common/WifiHelper.ets       当前 Wi-Fi 判断与连接引导
    pages/Index.ets             三 Tab UI + ijkplayer 实时画面 + 图库 + 设置页
  resources/base/media/         SVG / PNG 图标
hvigor/、hvigorfile.ts          构建配置
scripts/build-release.ps1       镜像构建脚本
```

## 常见问题

<details>
<summary><b>连接不上 / 一直提示未连接</b></summary>

1. 确认手机当前连接的是记录仪热点，而不是移动数据或其他 Wi-Fi；
2. 确认热点密码正确（初始 `1234567890`，可在「我的 → 记录仪设置 → 记录仪密码」修改）；
3. 应用内「我的 → 连接」重新连接，或查看「运行日志」中的握手响应。
</details>

<details>
<summary><b>保存到相册失败 / 视频保存很久</b></summary>

视频预览会占用设备端唯一的下载连接，保存前应用会先停播。文件较大时下载需要数十秒，
`SaveButton` 的授权窗口只有一次，应用会先创建媒体资源再下载写入，请保持页面在前台。
</details>

<details>
<summary><b>签名失败 / 安装被拒绝</b></summary>

包名 `com.jetecho.lingkorecord` 需要先在 DevEco Studio 里用你自己的华为账号自动签名；
旧证书只绑定旧包名，不能直接复用。未签名的 HAP 可以编译，但不能安装。
</details>

<details>
<summary><b>提交代码时把签名配置带出去了</b></summary>

DevEco Studio 会把证书路径与密码写进本地 `build-profile.json5`。提交前检查该文件，
不要把 `signingConfigs` 一并提交：

```bash
git checkout -- build-profile.json5
```
</details>

## 免责声明

本项目仅供**个人自有设备**的协议学习、互操作研究与鸿蒙适配测试使用，
**禁止**用于未经授权的设备访问、数据抓取或商业用途。

本项目与领克（Lynk & Co）、浙江吉利控股集团、杭州海康威视数字技术股份有限公司
无任何隶属或合作关系，未获其授权或背书。文中涉及的商标、软件著作权归其权利人所有。
使用者应自行承担使用本项目产生的一切风险与法律责任。

## 许可证

本项目基于 [MIT License](LICENSE) 开源。

Copyright © 2026 [jetecho](https://github.com/jetecho)

## 作者

**jetecho** · [GitHub](https://github.com/jetecho)

如果这个项目对你有帮助，欢迎 Star ⭐；提交 Issue / PR 前请确认不包含签名材料与设备私有信息。
