# 开发日志

记录本 fork（`Ztonlyone/novel-sound-add-music`）的每日进展、决策与遗留问题。
条目按时间倒序排列，最新的一天在最上面。

---

## 2026-12-20

### 结论 / 决策

- 选定方案：**在 novel-sound 上 fork，增加本地音乐模块**，不重写播放器，不走 Rust 核心。
- 仓库：`https://github.com/Ztonlyone/novel-sound-add-music`（公开 fork，上游 `ch6vip/novel-sound`）。
- 入口位置：先放「我的」+ 设置，不做第 5 个底部 tab（底部栏在 6 个 dock 组件里硬编码，加一个要改约 12 个文件 + 测试）。
- 元数据策略：第一版按文件名推断（去掉序号前缀、下划线转空格），不做标签解析。

### 关键发现

- **Rust 核心已闭源**：`DEVELOPMENT.md` 写明核心源码与 Rust 测试已迁入私仓，公开仓只消费 `prebuilt/core/` 的九份成品，`lib/src/rust/` 的 FRB 绑定由维护者更新。因此不能在公开 fork 里给 `fqapi_core` 加接口，之前设想的「Rust 层嵌 rquickjs 跑洛雪源」在公开仓不可行。
- **听书播放器不能复用**：`_AudioPlaybackController` 是 `part of audio_page.dart` 的私有类，且强制要求 `bookId + List<Chapter>`。
- **底层可以复用**：`NativePlayer(audioOnly: true).create(url, '')` 接受普通 `file://`；Android 侧 `NativePlayerPlugin.kt:699` 在 `keyHex` 为空时走 Media3 默认 DataSource（`createPlayerWithUri`）。
- **媒体会话只有一个槽位**：`ListenKeepAliveService`（channel `listen_playback`、通知 id 47）同时服务听书/短剧/音乐，只能互斥使用；靠 `NativePlayer.beforePlay` 与合作式让位。
- **没有任何标签解析依赖**：`pubspec.yaml` 里没有 ID3/FLAC 元数据库；`file_selector` 及其 Android 实现在锁文件里已存在，可直接用。
- **上游高频合并**：当日 HEAD 为 `91a5a0fe`（merge PR #800），热门文件体量很大（`drama_page.dart` 241 KB、`detail_page.dart` 109 KB、`audio_playback_controller.dart` 86 KB），因此新增代码全部放在独立目录/文件，存量只做最小接入。

### 完成

1. 本地克隆 `QQJT/novel-sound`，remote 整理为 `origin`（自己的 fork）+ `upstream`（上游），切出 `feat/music` 分支。
2. 新增 `lib/services/music_library_store.dart`
   - Hive 箱 `music_library_v1`，值全部是普通 Map，无 TypeAdapter。
   - 导入时把文件复制进 `应用支持目录/music/`，按「原始文件名 + 字节数」去重。
   - 删除时同时删除记录与文件；播放时回写真实时长。
   - `state:playback` 保存队列、当前索引与播放位置。
3. 新增 `lib/services/music_player.dart`
   - 基于 `NativePlayer(audioOnly: true)`，队列/上一首/下一首/播完自动续播。
   - `startListenForeground` 复用通知栏与媒体会话；用 `ownsRemoteOwner` 判断，避免覆盖听书/短剧的通知。
   - 冷启动 `restore()`：还原队列与位置但不自动播放，按播放时用 `create(..., startMs:)` 从原位继续。
   - 播放中每 10 秒落一次状态，暂停/切歌/停止时立即落盘。
4. 新增 `lib/pages/music_library_page.dart`
   - 曲库列表、导入（`file_selector`，Android 走 SAF）、删除确认、底部播放条（进度/播放暂停/上下首）。
   - 使用 `HomePalette` / `AppStyleTokens` 跟随现有四套主题。
5. 接入存量代码（共 28 行）：
   - `lib/main.dart`：启动并行段增加 `MusicLibraryStore.instance.warmUp`。
   - `lib/widgets/mine/mine_entries.dart`、`classic_mine_entries.dart`：各加一个「本地音乐」入口。
   - `lib/pages/settings_page.dart`：新增「本地音乐」设置分类，直达同一页面。
6. 加 fork 专用 CI：`.github/workflows/music-verify.yml`，只跑 `flutter pub get --enforce-lockfile` + `flutter analyze --no-pub`，不碰 APK 与签名。
7. 提交并推送 `feat/music`（基线 rebase 到上游 `fe079271`）：
   - `006f4c06` 模块骨架
   - `118fca96` CI 把 analyze 诊断转成 GitHub 注解
   - `c080ec68` 修掉 `use_null_aware_elements` 警告
   - CI run #3 `success`，`flutter analyze` 全量通过。

### 踩坑记录

- **PAT 缺少 `workflow` scope**：推送含 `.github/workflows/*` 的提交会被拒（`refusing to allow a Personal Access Token to create or update workflow ... without workflow scope`）。给 token 补 `workflow` 权限后推送成功。
- **Actions 日志下载要鉴权**：公开仓库的 `actions/runs/{id}/logs` 依然需要认证。解决办法是在工作流里把 `flutter analyze` 的输出用 `::error/::warning file=...` 转成注解，注解接口是公开的（`/check-runs/{id}/annotations`）。
- **`flutter analyze` 零容忍**：只有一条 `warning` 也会返回退出码 1，CI 直接失败。

### 未完成 / 风险

- 只在 CI 跑过 `flutter analyze`；没有在本机构建，也没跑 `flutter test`，没有出过 APK，实际播放未验证。
- 未做：标签解析、封面、歌单/收藏、歌词、频谱/EQ、第 5 个 tab、多端同步（音乐不进备份白名单，与本地 TXT/EPUB 保持一致）。
- 通知栏不支持拖动进度（上游 `syncPlaybackState` 的既有边界）。
- 播放与听书互斥是设计上的，不是 bug。

### 下一步

1. 本地装 Flutter 3.50.0（zip 约 1.78 GB），跑一次 `flutter test` 与 debug APK，在模拟器上验证：导入、播放、后台通知、切歌、重启恢复。
2. 做 ID3v2 / FLAC 注释解析（纯 Dart，风险最低），补歌手/专辑/封面。

---

<!--
模板：

## YYYY-MM-DD

### 结论 / 决策
-

### 关键发现
-

### 完成
-

### 未完成 / 风险
-

### 下一步
-
-->
