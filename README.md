<p align="center">
<img src="assets/images/app_logo.webp" width="120" alt="什锦铺">
</p>

<h1 align="center">什锦铺</h1>

<p align="center">
<strong>让阅读、追剧和听歌，简单一点。</strong><br>
小说 · 听书 · 短剧 · 漫剧 · 漫画 · 本地音乐（本 Fork 新增）
</p>

<p align="center">
<a href="../../releases"><img src="https://img.shields.io/badge/Release-Fork%20Releases-E89B35" alt="本 Fork Releases"></a>
<img src="https://img.shields.io/badge/Android%20%7C%20Windows%20%7C%20macOS-087E8B" alt="支持 Android、Windows 和 macOS">
<a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue" alt="GPL-3.0 开源协议"></a>
</p>

> **个人 Fork 说明**
>
> 本仓库基于 [ch6vip/novel-sound](https://github.com/ch6vip/novel-sound)（GPL-3.0）修改，在原有小说 / 听书 / 短剧 / 漫剧 / 漫画能力之外，新增 **本地音乐** 模块（当前面向 Android 构建与验证）。本地音乐由 App 壳与公开 Android 原生插件实现，不改动核心源码；本 Fork 与原项目无隶属关系。
>
> - 本 Fork 功能的问题与建议：请到[本仓库 Issues](../../issues) 反馈。
> - 原项目问题、上游版本与更新：请前往[上游仓库](https://github.com/ch6vip/novel-sound) / [上游 Releases](https://github.com/ch6vip/novel-sound/releases/latest)。
> - Fork 安装包与构建：见本仓库 [Releases](../../releases) 与下方「从源码构建」。
>
> 下方原项目介绍、致谢、交流群与赞助信息保留自上游；新增音乐功能以本 README「本地音乐」章节为准。

<p align="center">
<a href="#-介绍">介绍</a> ·
<a href="#-特性">特性</a> ·
<a href="#-本地音乐本-fork-新增">本地音乐</a> ·
<a href="#-常见问题">常见问题</a> ·
<a href="DEVELOPMENT.md">开发文档</a> ·
<a href="https://novel.tttq.de">官网</a>
</p>

---

## 📖 介绍

**什锦铺**是一款免费开源的内容聚合客户端，小说、短剧、漫剧、听书、漫画一站搞定，无广告。本 Fork 在此基础上新增**本地音乐**模块，见下方[「本地音乐」](#-本地音乐本-fork-新增)。

在线看故事，也能导入自己的电子书；把喜欢的作品和进度留在书架里，下载后没网也能慢慢看。界面基于 Flutter，核心为进程内 Rust 库。

---

## ✨ 特性

* **五频道聚合：** 小说、听书、短剧、漫剧、漫画集中浏览与搜索，进度自动保存，下次打开接着看。
* **阅读体验：** 字体、字号、行距、翻页方式随心调，支持深色、纯黑与墨水屏模式，段评、划线、书签、净化替换一应俱全。
* **听书：** 真人有声书与系统朗读双引擎，可调倍速、定时停止，支持后台播放。
* **书源扩展：** 兼容 legado（开源阅读）JSON 书源，可导入社区书源；支持 ZIP 书源插件，第三方插件警告后可装。
* **主题自定义：** 自定义主题与社区主题包导入，浅色、深色、OLED、墨水屏四种外观。
* **离线与同步：** 章节与剧集提前下载离线看；书架分组整理，本地备份导出恢复，WebDAV 多端同步。
* **本地书：** 导入 TXT / EPUB 等本地电子书，与在线作品同架管理。
* **本地音乐（本 Fork 新增）：** 导入本地音频，歌单/收藏/最近播放、中英双语搜索与排序；播放模式、倍速、定时关闭、渐入渐出、均衡器与多彩频谱；逐字歌词多种样式；Android 还支持桌面悬浮歌词、顶部胶囊歌词与状态栏透明歌词条（详见[「本地音乐」](#-本地音乐本-fork-新增)）。

---

## 🎵 本地音乐（本 Fork 新增）

> 当前本地音乐模块只在 Android 上构建与验证；其他平台尚未适配其原生能力。悬浮歌词属于 `SYSTEM_ALERT_WINDOW` 悬浮层，不是系统状态栏注入或真 OEM 灵动岛。

- **曲库与导入：** 支持 MP3、FLAC、M4A、MP4、M4B、AAC、OGG、OGA、Opus、WAV 本地音频导入；歌曲列表、收藏、歌单与最近播放；歌单内支持中英双语搜索，以及按首字母 / 歌手 / 专辑 / 时长 / 最近添加排序。
- **播放与音效：** 列表播放、单曲循环、随机播放；0.5×–3.0× 倍速（含自定义倍数）；定时关闭（播完当前曲后关闭 / 自定义 1–600 分钟）；歌曲与音量渐入渐出、应用内音量、均衡器与多种形态/配色的频谱可视化。
- **歌词：** 支持 LRC 与逐字卡拉OK时间标签；全屏歌词面板可调字体、对齐方式与背景透明度（高透明度可透出专辑封面模糊背景）；桌面悬浮歌词样式独立于全屏歌词（字号、基础/高亮/渐变结束色、逐字填充、行数、位置）。
- **悬浮歌词（Android）：**
  - **桌面悬浮歌词：** 可拖动、可调位置与样式、带关闭按钮。
  - **顶部胶囊歌词（仿灵动岛样式）：** 固定在状态栏下方，轻触展开当前/后续歌词与关闭按钮，跨应用显示。
  - **状态栏歌词：** 透明单行文字条悬浮在状态栏区域，可调显示宽度（30%–100%）、水平位置（±120dp）与垂直位置（±12dp），触摸可穿透（不影响下拉通知栏）；若被系统状态栏底色、图标或挖孔遮挡，可调整偏移或一键改用顶部胶囊兜底。锁屏/AOD 不显示。
- **全屏播放界面：** 黑胶唱片视图（默认关闭，可在播放外观或播放设置中开启）、播放背景与播放样式、胶囊样式迷你播放条等。
- **权限与数据：**
  - 频谱可视化在用户主动开启时申请「录音」权限，只分析当前播放音频，不录制、不保存、不上传；关闭面板或切到后台即停止采集。
  - 桌面/悬浮歌词在用户主动开启时检查并引导「显示在其他应用上层」授权，仅用于在其他应用上层绘制歌词，不读取、不操作其他应用内容。
  - 本地曲库、歌单、最近播放与样式设置保存在设备本地，不主动上传。

---

## 🛠️ 核心功能

1. **找作品：** 首页推荐、排行榜、分类浏览，或按作品名、作者名、编号搜索。
2. **读与听：** 在线阅读、听书、追剧、看漫画，阅读与播放进度自动记录。
3. **整理书架：** 收藏、分组、更新提醒，导入官方书架与历史（只读，不碰账号登录）。
4. **离线慢慢看：** 批量下载章节与剧集，没网继续阅读或播放。
5. **完全开源：** App 本体 GPL-3.0 开源，无广告，持续迭代。

---


---

## ❓ 常见问题

<details>
<summary><b>没网也能用吗？</b></summary>

可以看已导入的电子书、读已缓存的章节、播放已下载的媒体。只有已下载完成的内容才能离线使用，搜索和获取新内容仍需要联网。启动时可选择「离线阅读」。

</details>

<details>
<summary><b>一直加载、搜索失败或播放不了，怎么办？</b></summary>

先检查网络，换个网络或重启应用再试。在线内容依赖第三方服务，对方调整或网络波动可能导致暂时不可用。

持续失败请[反馈问题](https://github.com/ch6vip/novel-sound/issues)，附上应用版本、设备型号、作品名称或编号，以及错误截图。

</details>

<details>
<summary><b>使用代理或广告过滤时提示设备注册连接失败，重试无效？</b></summary>

首次使用在线内容时，应用需要通过 HTTPS 连接 `log.snssdk.com:443` 完成上游设备注册。部分广告过滤规则会把该域名归为日志服务并拒绝连接；在规则未改变时，重复点击重试仍会失败。

无需关闭代理、TUN/VPN 或全部广告过滤。在代理／DNS 过滤工具中仅为 **`log.snssdk.com`** 添加允许例外，优先于拒绝规则，并继续使用你选择的出口。不要放行整个 `snssdk.com` 域名族。对于 Clash / Mihomo，将精确域名规则插入现有 `rules` 列表并置于广告拒绝规则之前，策略选用你已有的适用出口；仅在你希望该域名直连时使用 `DIRECT`：

```yaml
prepend:
- DOMAIN,log.snssdk.com,DIRECT
```

保存并应用配置后，回应用点击重试。已导入／缓存的内容仍可离线阅读。

</details>

<details>
<summary><b>换设备怎么搬书架和进度？</b></summary>

在「我的 → 备份与导入」导出备份文件，传到新设备后选择「从备份文件恢复」，预览并确认。

也可以在「我的 → 备份与导入 → 多端同步」选择 WebDAV，填写 HTTPS 地址和凭据，选择目录并预览后保存，其他设备选择同一个目录。坚果云等缺少强 ETag 的服务请选择「WebDAV 兼容模式」，并让所有设备使用同一模式和目录。

本地备份文件包含收藏、书架分组、阅读和播放进度、已看剧集、书签和划线。本地电子书文件请单独保留，下载缓存、阅读时长和设置不在备份内。

</details>

<details>
<summary><b>系统朗读没有声音？</b></summary>

检查媒体音量，并确认设备安装了语音引擎和中文音色。在「设置 → 听书 → 系统朗读」选择可用语音；Windows 用户可在系统语音设置中安装中文音色。

</details>

---

## 🔨 从源码构建

App 本体为 Flutter 项目，核心以预编译二进制随仓分发，本地构建直接使用仓内成品库，不需要 Rust 工具链或私仓权限。构建步骤、平台说明与贡献方式见[开发文档](DEVELOPMENT.md)与[贡献指南](CONTRIBUTING.md)。

本 Fork 的本地音乐模块已包含在仓库源码（`lib/services/music_*`、`lib/pages/music_*` 与 `android/.../Music*Plugin.kt`）。Android 调试构建可使用 `flutter build apk --debug --target-platform android-arm64 --no-pub`；共存包设置 `FQAPP_COEXIST=true` 构建（包名 `com.fqapp.fqapp.mod`）。音乐模块的测试清单与检查命令见 `.github/workflows/music-verify.yml`。

---

## 💬 交流

本 Fork 的本地音乐功能遇到问题或有改进建议，请到[本仓库 Issues](../../issues) 提交反馈；原项目通用功能的问题仍可前往[上游 Issues](https://github.com/ch6vip/novel-sound/issues)。以下上游 QQ 交流群与赞助信息保留自原项目。

### 🤝 QQ 交流群

欢迎加入 **什锦铺** 交流群，分享使用心得、交流问题。用 QQ 扫码，或搜索群号 **726870896** 加入。

<p align="center">
<a href=".github/qq-group.jpg">
<img src=".github/qq-group.jpg" width="320" alt="QQ 交流群：什锦铺，群号 726870896">
</a>
</p>

### ❤️ 赞助

如果什锦铺让你的阅读和追剧更方便，欢迎点个 [⭐ Star](https://github.com/ch6vip/novel-sound/stargazers)。也可以通过[爱发电](https://afdian.com/a/ch6vip)、微信或支付宝请作者喝杯咖啡，支持后续更新。

<p align="center">
<a href=".github/wechat.png">
<img src=".github/wechat.png" width="640" alt="赞助什锦铺：微信支付和支付宝收款码">
</a>
</p>

点击图片可查看原图，方便扫码。

---

## 👥 贡献者

感谢每一位参与改进什锦铺的朋友。

<a href="https://github.com/ch6vip/novel-sound/graphs/contributors">
<img src=".github/contributors.svg" alt="贡献者">
</a>

## Star History

<a href="https://www.star-history.com/?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&theme=dark&legend=top-left">
<source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left">
<img src="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left" alt="什锦铺 Star History">
</picture>
</a>

---

## ❤️ 致谢

感谢 [Wenku8 界面项目](assets/licenses/wenku8/PORTING.md)与 [LINUX DO](https://linux.do/) 社区。ZIP 书源插件体系的形态设计源自 [@CoCo-1114](https://github.com/CoCo-1114) 的方案与参考实现（#648），在此致谢。legado 书源格式兼容参考开源阅读的公开格式规范实现。

以及所有提交代码、反馈问题、参与测试的朋友。

---

## ⚠️ 免责声明

> ****
> 在下载、安装或使用本软件前，请您仔细阅读并理解本声明。您一旦下载、安装或使用本软件，即视为已阅读、理解并同意接受本声明的全部内容。

### 一、软件性质

1. 本软件是一款免费开源的内容聚合客户端，提供内容浏览、阅读排版、播放与数据管理等技术功能，不提供任何内容运营、存储、发布或传播服务。
2. 在线内容来自第三方，版权归各自权利人所有。本项目与内容提供方无隶属关系，不托管作品，不绕过付费或访问权限；付费章节与会员权益请回官方应用查看。
3. 用户自行导入的书源、插件与本地文件，其来源、合法性与适用性由用户自行判断并承担责任。

### 二、用户行为

1. 用户应遵守所在地法律法规、网络安全要求以及相关网站的服务协议与版权规范，不得利用本软件从事侵犯知识产权、非法传播、未授权数据获取或其他违法违规行为。
2. 本软件不登录、不操作用户的第三方账号；书架与历史导入为只读操作。
3. 第三方书源、插件与社区均由其各自维护者独立运营，与本项目开发者无隶属关系，开发者不对其内容承担审查义务。

### 三、隐私与数据

1. 书架、进度和缓存保存在用户设备上，本软件不设立用于提供内容服务的自有内容服务器，不主动收集、上传或存储用户的阅读内容与个人隐私数据。
2. 如开启 AI 校对、WebDAV 同步等功能，相关内容会发送到用户自行选择的服务，使用前请阅读应用内说明。
3. 部分网络、存储权限仅用于实现用户主动启用的下载、备份、同步等功能。
4. 频谱可视化需要「录音」权限：仅在用户于均衡器面板主动开启「显示频谱」时申请，仅用于分析当前播放的音乐，不录制、不保存、不上传音频；关闭面板或切到后台即停止采集。
5. 桌面歌词需要「显示在其他应用上层」权限：仅在用户主动开启桌面歌词时检查并引导授权，用于在其他应用上层显示当前播放歌曲的歌词与逐字进度，不读取、不遮挡也不操作其他应用内容；关闭桌面歌词或退出应用后移除悬浮歌词窗。
6. 本地音乐库、歌单、最近播放与样式设置保存在用户设备本地，不主动上传；导入的音频文件仅在本机读取/存放。

### 四、知识产权

1. 开发者尊重并保护知识产权权利人的合法权益，反对任何侵犯著作权、商标权或其他合法权益的行为。
2. 权利人认为相关内容涉嫌侵权的，可依法向内容实际托管方主张权利，或向开发者提交包含身份证明、权属证明与具体说明的有效通知，开发者将在合理技术能力范围内配合处理。

### 五、许可

App 本体采用 [GPL-3.0](LICENSE) 开源协议，Copyright © 2026 ch6vip。核心以预编译二进制随仓分发，源码不公开；九份成品库（含 iOS 真机与两种模拟器架构）存放在 [prebuilt/core](prebuilt/core/)，文件名中的版本对应 App 版本。今后的代码贡献限于 App 壳与本仓公开的原生适配，见[贡献指南](CONTRIBUTING.md)。第三方组件仍按各自许可与署名分发。
