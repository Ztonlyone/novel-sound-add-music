# 开发日志

记录本 fork（`Ztonlyone/novel-sound-add-music`）的每日进展、决策与遗留问题。
条目按时间倒序排列，最新的一天在最上面。

---

## 2026-12-25 README 更新：补充 Fork 说明与本地音乐模块文档

- 原 README 基本沿用上游内容（仅隐私条款新增两条），未说明本 Fork 新增的本地音乐模块。更新 `README.md`：
  - 顶部改为个人 Fork 说明（基于 `ch6vip/novel-sound`、GPL-3.0、无隶属关系；Fork 问题走本仓库 Issues，上游问题/版本走上游；安装包见本仓库 Releases/构建章节），Release 徽章改为本仓库 Releases（相对链接），避免引导用户安装上游无音乐模块的版本；
  - 标题/简介/特性补充「本地音乐（本 Fork 新增）」，新增「本地音乐」章节：支持格式、曲库/歌单/搜索排序、播放模式/倍速/定时/渐入渐出、均衡器/频谱、歌词与样式、桌面悬浮/顶部胶囊/状态栏悬浮歌词行为与限制、黑胶唱片、权限与本地数据说明；
  - 构建章节补充音乐模块源码位置、Android 调试/共存包构建命令与 `music-verify.yml` 入口；
  - 反馈区区分本 Fork Issues 与上游 Issues；隐私条款新增第 6 条本地音乐数据保存在本机说明。
- 仅文档改动，无代码/测试变更；README 保持上游原介绍、致谢、交流群与赞助信息并注明保留自上游。

---

## 2026-12-24（夜间）真机实测确认（用户反馈）

### 结果

- 用户真机实测反馈：本轮新增功能与改进**基本全部 OK**（含状态栏歌词透明条/可调位置宽度/触摸穿透/胶囊兜底等）；未提出需要立即修复的具体问题，本轮无新增代码改动，最终包 `statusbar-20261224` 与模拟器/自动化验收结论保持有效。
- 交接文档 §28 真机确认条目已同步；如后续真机发现个别需要微调的细节，再按具体现象跟进。

---

## 2026-12-24（晚间）状态栏歌词 MVP：透明文字条 + 可调位置/宽度 + 触摸穿透 + 胶囊兜底（计划 §28，用户确认）

### 结论 / 决策

- 用户确认按「透明文字条 + 可调位置宽度 + 触摸穿透 + 胶囊兜底」做 MVP。实现为现有桌面歌词的**第三种显示方式** `statusBar`（`MusicDesktopLyricsMode{panel, capsule, statusBar}`），共用开关、`SYSTEM_ALERT_WINDOW` 权限、桌面样式、控制器与 `state:desktop_lyrics`；旧配置缺 mode/未知 mode 回退 `panel`，关闭/失败/原生 closed 保留当前 mode；`panel/capsule/statusBar` 互斥切换（先移除旧窗口再建新窗口），面板拖动/尺寸缓存隔离保持。
- **布局偏好**：`MusicDesktopLyricsStyle` 新增 `statusBarWidthFraction`（0.3–1.0，默认 0.6，2 位小数）、`statusBarHorizontalOffset`（-120..120dp，默认 0，整数 dp）、`statusBarVerticalOffset`（-12..12dp，默认 0，整数 dp），随 `state:desktop_lyrics_style` 持久化并透传原生载荷；旧记录/缺失/非有限/越界回退默认并规范化。
- **原生透明条**（`StatusBarLyricsView`，`MODE_STATUS_BAR="statusbar"`）：无背景/无底板/无关闭按钮，单行当前歌词（无同步歌词显示歌名 fallback），超宽省略，粗体+阴影；复用桌面基础/高亮/渐变结束色、卡拉OK开关与行起止时间整行左→右进度，字号夹紧 11–20sp，忽略 lineCount/position；约 30fps 仅播放中且当前行带时间轴时重绘，暂停/隐藏/fallback 歌名静止。
- **窗口与定位**：`TYPE_APPLICATION_OVERLAY` + `TRANSLUCENT` + `FLAG_NOT_FOCUSABLE|FLAG_LAYOUT_IN_SCREEN|FLAG_NOT_TOUCHABLE|FLAG_LAYOUT_NO_LIMITS`，API 28+ cutout `SHORT_EDGES`（30+ `ALWAYS`），`TOP|START`；宽度=安全区宽×比例，水平居中+偏移夹紧安全区；垂直以状态栏带（`safe.top` > 状态栏资源 > 24dp）居中+偏移并夹紧 `[0, screenHeight-h]`；安全区/旋转/尺寸/样式变化重定位（坐标不变不 updateViewLayout），异常捕获；日志 `statusbar overlay added x=.. y=.. w=.. h=..` / `statusbar overlay layout ...`，`show ok ... mode=statusbar`。
- **UI**：播放设置「显示方式」新增第三芯片「状态栏歌词」（key `music-desktop-lyrics-mode-status-bar`）；选中且 `appearance != null` 时显示状态栏布局区：宽度/水平/垂直滑杆（读数 `60%`/`+30 dp`/`-3 dp`，监听 `appearance.desktopLyricsStyle` 实时写入持久化）+ 透明条/触摸穿透说明 + 兜底提示和「使用顶部胶囊兜底」按钮（走同一 `setDisplayMode(capsule)` 逻辑，复用失败/权限反馈）。`appearance == null` 时仍显示三芯片但隐藏布局/样式区；`desktopLyrics == null` 隐藏整块。
- **胶囊兜底**：`capsule` 模式完整保留且可选；状态栏布局区提供显式兜底提示与按钮；不做自动检测/自动降级（系统状态栏是否遮挡无法可靠探测）。

### 审查与修复（2 个独立只读代理：核心/原生 + UI/交互）

1. 中（UI）：320×360 + 2.0/3.0 字号下滚到底点兜底后布局区折叠，反馈/关闭态提示会滚出视口 → `_DesktopLyricsModeSection` 用 GlobalKeys + 切换后 post-frame `Scrollable.ensureVisible(alignment: 0.0)` 定位到反馈 → 关闭态提示 → 芯片；补窄屏失败/关闭态可见性测试；
2. 低（核心）：无同步歌词/仅歌名 fallback 时仍 30fps 空转 → `onDraw` 仅当前行带时间轴时续帧（`drawStatusBar` 返回 `row.timed`）；补 7 项 Kotlin 单测（`MusicDesktopLyricsStatusBarTest.kt`：宽度/状态栏带/位置与夹紧/模式 wire/样式边界/载荷容错，提取 `parseDesktopLyricsMode`/`parseBoundedStyleFloat` internal、`parseDesktopLyricsPayload` internal）；
3. 低（UI）：zh_TW「狀態欄/狀態列」混用 → 统一为「狀態列」（ARB、`app_localizations.dart`、测试、契约）；
4. 低（UI 测试缺口）：补墨水屏状态栏芯片/滑杆/兜底按钮配色、滑杆 label/semanticFormatter/读数 ExcludeSemantics、极值读数（100%/+120 dp/-12 dp）3.0 字号窄屏回归；顺带修复读数 Row 在极值+大字号溢出（读数 `Expanded` + `FittedBox(scaleDown)` 右对齐）；
5. 可选（核心测试）：补 `toggle()` 关闭保留 statusBar 与 `enableAfterPermission()` 沿用 statusBar 两项控制器测试。

### 验证结果

- 门禁：`flutter analyze --no-pub` 无问题；`dart format --output=none --set-exit-if-changed lib test` 0 changed；`git diff --check` 干净；Kotlin `:app:compileDebugKotlin` 通过；`./gradlew :app:testDebugUnitTest --tests "com.fqapp.fqapp.MusicDesktopLyricsStatusBarTest"` 7 项全过；全量 **31 测试文件 1246 项全过**（`music_appearance_test` 110、`music_desktop_lyrics_test` 90、`music_now_playing_page_test` 133）；l10n 共 **276 message keys**（+8 新 key，更新模式/样式/位置说明三语）。
- 最终 APK（取代此前 `island2` 为最新包）：
  - 普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-statusbar-20261224.apk`（109,697,590 B，sha1 `d8d590869d5ed45815a2d5965caf79586a40bdf6`，`com.fqapp.fqapp`）。
  - 共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-statusbar-20261224.apk`（109,697,590 B，sha1 `167de2efdcecdeef93f1f7e54f04c46b9080cc9d`，`com.fqapp.fqapp.mod`，`FQAPP_COEXIST=true` 构建）。
- 模拟器 `music_verify2`（`ly_statusbar_*` / `ly_statusbar_final_*`）：
  - 关闭态/开启态选第三芯片、布局区滑杆默认读数 60%/0 dp/0 dp；选中后日志 `statusbar overlay added x=216 y=23 w=648 h=83`、frame `[216,23][864,106]`（宽 648=1080×0.6，y=23 为状态栏带 128px 内垂直居中）；截图确认透明渐变文字显示在状态栏区域（`ly_statusbar_06_statusbar_selected.png`）。
  - 宽度 85% → `x=81 w=918`；水平 +50dp 触发右界夹紧 `x=162`；垂直 +7dp → `y=41`；滑杆读数与原生 frame 实时一致。
  - 从顶部下滑成功拉出通知栏（窗口 flags `NOT_TOUCHABLE`，触摸穿透）；`dumpsys window` 中系统将 overlay alpha 自动限为 0.80 放行触摸。
  - 兜底按钮：`hide removed=true` → `island overlay added x=364 y=133 mode=capsule`；切回 `mode=statusbar` 恢复 85%/+50/+7 布局；切桌面面板 `overlay added x=296 y=149 mode=panel` 再切回正常（`ly_statusbar_12_fallback_capsule.png` 等）。
  - Home 跨应用仍显示（`ly_statusbar_14_home_crossapp.png`）；`force-stop` 冷启进音乐页恢复 `mode=statusbar` 与 `x=162 y=41 w=918`（`ly_statusbar_15_cold_statusbar.png`）；最终包复验 `ly_statusbar_final_01/02/03/04_*` 正常。
  - 最终包日志：标准 logcat 10,453 行 0 命中（FATAL/ANR/E flutter/RenderFlex overflow/Unhandled/AndroidRuntime）、app.log 4,695 行 `[E]` 0；共存最终包空库正常（前轮 `ly_statusbar_20_coexist.png`、`ly_statusbar_21_coexist_music.xml`）、logcat 3,271 行 0 命中、app.log 12,082 行 `[E]` 0；标准数据（13 曲）保留；模拟器已关闭。

### 遗留 / 注意

- 仍为 `TYPE_APPLICATION_OVERLAY` 悬浮层，不是系统状态栏/OEM 灵动岛/无障碍/MediaSession；锁屏/AOD 不承诺。
- 状态栏不透明、图标重叠或挖孔遮挡时无法自动探测，需用水平/垂直偏移或点「使用顶部胶囊兜底」；不做自动回滚。
- 条上无点击/拖动/关闭，调整只能在播放设置；单行、字号 11–20sp、忽略行数/桌面位置、按行进度非逐词。
- 触摸穿透依赖 `FLAG_NOT_TOUCHABLE`；Android 12+ 自动 alpha 0.80 放行已在模拟器验证，真机/ROM 差异需实机反馈；个人热点/挖孔/横屏效果建议真机确认。
- 文档：计划 §28/状态表、`../交接文档-2026-12-24-状态栏歌词.md`、`../新增功能记录.md`、`../状态栏与灵动岛歌词可行性分析-2026-12-23.md` §7、`D:/flutter-install/verify/RUNBOOK.md` §28、契约 `status-bar-lyrics-contract.md`。

---

## 2026-12-24（傍晚）顶部胶囊间距微调：安全区上边距 4dp → 2dp（计划 §27 微调，用户反馈）

### 结论 / 决策

- 用户反馈要求“胶囊歌词间距调小到 0–2dp，让它更贴状态栏”。选择 2dp（位于要求区间内，仍在状态栏/挖孔安全区下沿内不越界）：`android/app/src/main/kotlin/com/fqapp/fqapp/MusicDesktopLyricsPlugin.kt` 中 `ISLAND_TOP_MARGIN_DP` 由 `4f` 改为 `2f`，同步更新 `computeIslandPosition`/`createIslandOverlay`/`IslandLyricsView` 注释；Dart/UI/l10n/持久化无变化，不影响桌面悬浮面板或其它功能。

### 验证结果

- `./gradlew.bat :app:compileDebugKotlin --no-daemon -q` 通过；Dart 未改（前序 31 文件 1224 项测试状态保持）；重新构建普通/共存 APK。
- 微调最终包（取代 `island` 为最新包）：
  - 普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-island2-20261224.apk`（109,674,654 B，sha1 `384e07df15380dc2e9f033f050ea005d4d069472`，`com.fqapp.fqapp`）。
  - 共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-island2-20261224.apk`（109,674,654 B，sha1 `665dc8bde34802b859c7f03909c643e0b3f96dbd`，`com.fqapp.fqapp.mod`）。
- 模拟器 `music_verify2`（`ly_island2_*`）：冷启进入音乐页自动恢复胶囊，日志 `island overlay added x=364 y=133 mode=capsule`、`show ok lines=5 ... mode=capsule`；窗口 frame `[364,133][715,231]`（原 `[364,139][715,237]`；安全区 top=128，2dp×2.625=5.25→round 5，y=133，较原上移 6px≈2.3dp）；截图 `ly_island2_01_capsule_top.png`；标准 logcat 2,307 行 0 命中、app.log 2,761 行 `[E]` 0；共存最终空库正常（`ly_island2_02_coexist.png`）、logcat 2,308 行 0 命中、app.log 11,313 行 `[E]` 0；模拟器已关闭。
- 文档：计划 §27 状态/§27.3、`../交接文档-2026-12-24-顶部胶囊悬浮歌词.md` §7、`../新增功能记录.md`、`../状态栏与灵动岛歌词可行性分析-2026-12-23.md`、`D:/flutter-install/verify/RUNBOOK.md` §27.3、契约 `island-lyrics-contract.md`。

### 遗留 / 注意

- 2dp 为 0–2dp 范围内保守取值；若需更贴可再调为 0–1dp（仅改一个常量）。仍位于 `TYPE_APPLICATION_OVERLAY` 安全区下沿，不覆盖系统状态栏图标/挖孔物理区域。

---

## 2026-12-24（下午）顶部胶囊悬浮歌词（仿灵动岛，与桌面歌词统一，计划 §27，用户确认）

### 结论 / 决策

- 用户对 §24 调研的决策：1）接受仿灵动岛悬浮层方案；2）接受跨应用显示；3）希望与桌面歌词做成一个东西（像 QQ 音乐/酷狗），不行再做独立顶部胶囊。最终采用**统一方案**：把状态栏/仿灵动岛歌词做成现有桌面歌词的第二种**显示方式**（`MusicDesktopLyricsMode{panel,capsule}`），共用开关、`SYSTEM_ALERT_WINDOW` 权限、样式（字号/颜色/渐变/行数）、控制器、持久化键与入口；不新增权限/Service/通知改动，不做真系统状态栏/真 OEM 灵动岛/无障碍。
- **模式/持久化**：`state:desktop_lyrics` 扩展 `{'enabled': bool, 'mode': 'panel'|'capsule'}`（旧记录缺 mode→panel，不升 schema）；`MusicDesktopLyrics` 新增 `mode` 通知器与 `setDisplayMode(mode)`：关闭态只保存偏好（不自动开启/不请求权限/不 show），开启态在串行队列内 `hide` 旧窗口→按新模式 `show`（失败时 enabled=false 并保留新 mode）；同 mode no-op；toggle/权限返回续开/原生 closed 均保留当前 mode；payload 顶层新增 `mode`；dispose 释放 mode 通知器。
- **原生胶囊**：`MusicDesktopLyricsPlugin.kt` 抽 `DesktopLyricsBaseView`，`OverlayLyricsView` 行为（面板位置预设/拖动/预测量/关闭列/缓存/日志）不变；插件记录 `overlayMode`，模式变化先移除旧视图再创建新视图；新增 `IslandLyricsView`：顶部居中黑色胶囊（`safe.top+4dp`、水平居中、安全区 clamp、attach/size/config 变化防循环重居中）、复用 `DesktopStyle` 颜色/渐变/`lineCount`（位置忽略、字号夹紧 11–20sp）、收起单行当前歌词（无同步歌词显示歌名）、点击展开当前+后续最多 3 行并带右侧 × 关闭（复用 `{type:"closed"}`）、再点其他区域收起；当前行按行起止时间整行左→右裁剪（`karaokeGradient=true` 底 baseColor + 已唱层 highlightColor→highlightEndColor 横向渐变；false 整行 highlightColor）；后续行 baseColor/0.82×；30fps 仅播放中重绘、暂停静止、`uptimeMillis` 插值；`isClickable` + `performClick` 支持无障碍展开/收起；展开最小高度 36dp；无拖动；日志附加 `mode=`。
- **UI**：`MusicPlaybackSettingsSheet` 新增可选 `desktopLyrics`；播放设置「桌面歌词」区新增「显示方式」块（标题/说明/两枚 48dp ChoiceChip `music-desktop-lyrics-mode-panel`、`music-desktop-lyrics-mode-capsule`；关闭态显示「当前已关闭，先点顶栏开启」提示 `music-desktop-lyrics-mode-disabled-hint`；切换失败/权限/不支持显示内联反馈 `music-desktop-lyrics-mode-feedback`）；曲库页与全屏页打开播放设置时传入 `desktopLyrics`；顶栏「桌面歌词」按钮仍开关当前方式。
- **l10n**：+5 三语 key（显示方式 title/桌面悬浮/顶部胶囊/共用提示/关闭态提示），共 **268 message keys**；同步更新桌面样式 hint 与位置 hint（顶部胶囊固定居中不受位置影响）。

### 审查修复（2 个独立只读代理：核心/原生 + UI/交互）

1. 面板拖动坐标与尺寸缓存被胶囊创建/移除污染 → 仅 panel 视图更新 `lastX/Y/PositionWasUser/PanelWidth/Height/Position`，`createIslandOverlay` 不改写，`removeOverlayView` 仅 panel 保存，保证拖动面板→胶囊→面板恢复拖动位置。
2. `setDisplayMode` 在 attach 未开始时按默认 disabled 写盘覆盖 `enabled:true` → `_attachFuture == null` 先 `await attach()`。
3. 胶囊 `performClick` 空实现无法无障碍展开 → `isClickable=true`，`performClick` 调 `toggleExpanded`，触摸 UP 普通点击不再重复切换。
4. 最小字号单行展开高度可能小于收起高度 → 展开高度加 36dp 下限。
5. 设置面板切换失败无反馈、关闭态无提示 → StatefulWidget 内联反馈 + disabled hint + fakes 失败禁用语义 + 测试；`compact=false` 芯片显式 `VisualDensity.standard` 全平台 48dp；位置 hint 说明胶囊忽略位置。
6. 补测试：自动 attach 恢复+切换、无曲目开启态切换、快速串行、切换中 dispose、样式不变切换/规范化跳过、失败反馈映射、关闭态提示、appearance=null 隐藏、窄屏中英文提示/反馈不溢出。

### 完成

1. 服务：`lib/services/music_desktop_lyrics.dart`（模式枚举/持久化/控制器/载荷）。
2. 原生：`android/app/src/main/kotlin/com/fqapp/fqapp/MusicDesktopLyricsPlugin.kt`（基类 + `IslandLyricsView` + 模式切换/状态隔离/无障碍）。
3. 页面：`lib/pages/music_playback_settings_sheet.dart`（显示方式 Stateful 块/反馈/提示）、`music_library_page.dart`/`music_now_playing_page.dart` 传参。
4. l10n：三份 ARB + `app_localizations.dart`（共 268 keys）。
5. 测试：`music_desktop_lyrics_test` 55→79、`music_library_page_test` 86→88、`music_now_playing_page_test` 126→128；全量 **31 文件 1224 项全过**；`flutter analyze` 无问题、format 0 changed、diff-check 干净、Kotlin 编译通过。
6. 文档：计划 §27 与状态表/§27.3；新 `../交接文档-2026-12-24-顶部胶囊悬浮歌词.md`；`../新增功能记录.md`；`../状态栏与灵动岛歌词可行性分析-2026-12-23.md` 追加决策与落地；`D:/flutter-install/verify/RUNBOOK.md` §27；契约 `island-lyrics-contract.md`。

### 验证结果

- 最终 APK（2026-12-24）：普通 `novel-sound-music-debug-arm64-1.0.207-island-20261224.apk`（109,674,658 B，sha1 `0849f3285052d5cc9d3c5ba0c2d5487c66315e27`，`com.fqapp.fqapp`）；共存 `novel-sound-music-coexist-debug-arm64-1.0.207-island-20261224.apk`（109,674,658 B，sha1 `266024e9dbdcb7ee61620064151601f8a434d1d3`，`com.fqapp.fqapp.mod`）。
- 模拟器 `music_verify2`（`ly_island_*`/`ly_island_final_*`）：关闭态选顶部胶囊只保存不显示，播放设置显示关闭态提示；开启后 `island overlay added x=364 y=139 mode=capsule`、frame `[364,139][715,237]` 顶部居中，单行/渐变（fallback 歌名与同步歌词 `清晨的风吹过窗台`）正常；点击展开宽 945（3 行配置，当前+后续行+右侧 ×），再点收起恢复 351；展开点 × → `native close` 并移除窗口；关闭后保留胶囊模式重开仍为胶囊；已开启时切桌面悬浮：`hide removed=true` → `overlay added ... position=top anchor=true` 面板显示，`show ok ... mode=panel`；切回胶囊 `hide`→`island overlay added ... mode=capsule`；Home 跨应用后胶囊在桌面仍显示（`ly_island_13_home_crossapp.png`），返回应用正常；冷启进音乐页自动恢复胶囊 `show ok ... mode=capsule`；最终包冷启恢复、关闭态提示与两模式芯片正常；标准最终 logcat 1,647 行 0 命中、app.log 2,717 行 `[E]` 0；共存最终包启动/空库正常、logcat 2,191 行 0 命中、app.log 11,288 行 `[E]` 0；模拟器已关闭。

### 遗留 / 注意

- 不是系统状态栏/真 OEM 灵动岛；`TYPE_APPLICATION_OVERLAY` 位于状态栏下方安全区；锁屏/AOD 不承诺；跨应用依赖应用进程存活（音乐播放由现有前台服务保活）。
- 胶囊固定顶部居中不可拖动、忽略样式 `position`、字号夹紧 11–20sp、展开最多 `lineCount` 行；当前行整行按行进度裁剪（非逐词）；与桌面面板共用 `enabled`，同一时刻仅一种方式显示；关闭态选方式不自动开启。
- 设置面板内联反馈仅在面板打开时显示；切换失败会禁用悬浮歌词（保留新选 mode），需再次点顶栏开启。
- 原生胶囊视觉/触摸/跨应用/真机挖孔和横屏未做 JVM 单测/真机多厂商验证（编译 + 模拟器验证）。

---

## 2026-12-24（凌晨）实机反馈 5 项优化：桌面歌词独立样式 / 曲库搜索入口 / 胶囊播放条 / 黑胶唱片界面 + 状态栏/灵动岛歌词调研（计划 §20–§24）

### 结论 / 决策

- 用户实机测试后提出 5 项反馈，并明确每个功能/变更需详细规划、拆分给子代理、定时回报、主对话监督整合，且更新开发日志/交接记录/新增功能记录。本轮按计划 §20–§25 执行：主对话冻结 21 个三语 l10n key（各 **263 message keys**）与契约 `D:/flutter-install/verify/round4-ui-fixes-contract.md`，并行启动子代理 A（桌面歌词内核/原生）、B（曲库页搜索+胶囊条）、R（状态栏/灵动岛调研），A/B 完成后启动 C（全屏唱片+设置面板）；主对话集成库页 `appearance`、补测试、门禁、APK、模拟器、2 维只读审查与修复、文档提交。
- **§20 桌面歌词独立样式**：新增 `MusicDesktopLyricsStyle`（字号 12–40sp 整数默认 20；base/highlight/gradientEnd 色复用 `MusicLyricColor`，auto 结束色=跟随高亮色；卡拉OK逐字填充默认开；行数 1–3 默认 2；位置 top/center/bottom 默认 top）与 `state:desktop_lyrics_style` 持久化；`MusicAppearanceStore.desktopLyricsStyle`/`vinylDisc` 通知器与 `setDesktopLyricsStyle`/`setVinylDisc`；控制器只监听桌面样式（全屏 `lyricsStyle` 不再影响原生 `show`）；原生 `DesktopStyle` 支持渐变高亮（行坐标 LinearGradient，相同则纯色）、关闭逐字时整行高亮、当前+后续最多 3 行（0.68×/约0.58×，按上一行实际字号递减）、位置锚定/切换重锚/同位置保留拖动/安全区 clamp/首帧预测量前应用时钟。独立 `MusicDesktopLyricsStyleSheet`（字号滑杆+读数、三色板、卡拉OK开关、行数/位置芯片、恢复默认；触控热区≥48dp）从播放设置面板「桌面歌词」区进入；播放设置新增可选 `appearance`，曲库页与全屏页传入。
- **§21 曲库歌曲列表搜索入口**：解决「歌曲列表没看到搜索入口」；「歌曲」分段非空时顶部常驻搜索栏，复用 `filterMusicTracks` 双语规范化/多词 AND，IME 组词暂缓，有效查询显示计数 `music-library-search-count` 与清空，无结果显示可滚动空态 `music-library-search-empty`/`music-library-search-empty-clear` + 底部安全区；以当前可见列表为播放队列，收藏/删除/长按不变，空曲库隐藏，切分段保留会话查询。页面统一单一 `CustomScrollView`（不再按高度切换树），搜索栏 `GlobalKey` 槽位保留焦点/IME；键盘弹出（`MediaQuery.viewInsets` 或 `FlutterView.viewInsets` 兜底）以固定占位槽隐藏分段栏/迷你条/dock 预留且不移动 Expanded 索引；打开全屏/均衡器/播放设置前 unfocus；移除重复语义标签。
- **§22 迷你播放条胶囊化**：`_MusicPlayerBar` 改为底部浮动胶囊（外边距 12/8、圆角 28、surface+hairline+轻阴影/e-ink 白底黑边 1.2 无阴影、`ClipRRect` 裁切频谱、圆形 40dp 封面、48dp 传输按钮、1.5 文本 clamp），保留全部既有 key/tooltip/语义/Slider/时间/模式切换；嵌入 dock clearance 由 `dockFootprint+8` 改 `dockFootprint`（配合胶囊 8dp 底边距，总间隙 8dp 而非 16dp）。
- **§23 全屏黑胶唱片界面**：`state:vinyl_disc` 默认关闭；「播放外观」面板 `music-vinyl-disc-toggle` + 播放设置 `music-playback-settings-vinyl-toggle`（e-ink 顶栏隐藏外观按钮时仍可达）；开启后全屏默认唱片视图：自绘黑胶（纹路/高光/标签环）、中心圆形封面（`cacheWidth:384`，空/错误回退图标；e-ink 回退黑白占位不显示彩色封面）、静态外层阴影不随旋转、18s 匀速旋转（仅播放中+可见+非 e-ink/disableAnimations；暂停/切歌词停住保角度；dispose 释放）；背景/模糊/遮罩/极简纯黑/频谱沿用页面级逻辑，经典样式在唱片模式隐藏封面卡；显示区外层手势 + 语义切换（点击唱片或非控件空白切歌词并可切回，顶栏/底部控件/歌词行 seek 不误触）。
- **§24 状态栏/灵动岛歌词**：只读调研完成，输出 `../状态栏与灵动岛歌词可行性分析-2026-12-23.md`。结论：Android 无公开第三方系统状态栏/真 OEM 灵动岛歌词接口；MediaSession/MediaStyle 仅歌名/歌手/封面/进度，改标题会污染歌曲信息且受刷新/厂商限制；OEM 超级岛/流体云/原子岛依赖白名单/私有协议（不可作交付路线）；无障碍覆盖状态栏侵入/合规成本高不推荐。推荐 MVP：复用现有 `SYSTEM_ALERT_WINDOW` 与桌面歌词插件/控制器，新增顶部居中黑色「仿灵动岛」胶囊歌词（单行卡拉OK、点击展开两行、×关闭、与桌面歌词互斥、默认关闭、复用现有权限/入口），约 1–1.8 人日；待用户决策 3 个问题（接受仿灵动岛悬浮层而非真系统状态栏；是否必须跨应用；互斥与默认关闭策略）。本轮未改产品代码。

### 审查修复（2 个独立只读代理：核心/原生 + UI/交互）

1. 原生首帧预测量在 `updateClock` 之前读取 positionMs=0，中段开启按第 0 行测尺寸导致偏移 → 预测量前先 `view.updateClock(payload.positionMs, payload.playing)`。
2. `lineCount=3` 窄屏第二行自动缩小后第三行可能更大 → 后续行基准改为上一行实际 `fontPx`（第三行 0.58/0.68 比例）。
3. 桌面样式外部写入非法字号/行数未规范化 → 新增 `normalized()`，`copyWith`/store 构造/`setDesktopLyricsStyle` 全路径规范化并补测试。
4. 英文行数 `1 lines` → `{count} line(s)`（ARB/映射同步）。
5. `load()` 在 ready=true 且配置读取抛错时误锁定 → `readFailed` 标记保持可重试并补测试。
6. **键盘弹出短屏溢出 + 输入框焦点丢失（高）**：根因有三——`resizeToAvoidBottomInset` 收缩 + 固定子项未隐藏；`Column/CustomScrollView` 条件树与 `Expanded` 索引变化重建搜索框；嵌入式壳层 Scaffold 消费 MediaQuery viewInsets 导致页面读不到键盘。修复：单一 CustomScrollView + 固定占位槽隐藏固定栏 + `GlobalKey` 槽位 + MediaQuery/FlutterView 双重键盘检测；新增聚焦后键盘抬起保持同一 EditableTextState/焦点/可输入/收起恢复、原始 viewInsets 消费等回归测试；实机复验 `LARGE` 输入与固定栏显隐。
7. e-ink 无法进入播放外观面板导致唱片开关不可达 → 播放设置面板新增开关；e-ink 唱片封面改占位；阴影移出旋转层。
8. 桌面样式面板芯片/色块触控热区不足 48dp → 调整 padding/默认 tap 目标并加断言；嵌入 dock 间距 16dp → clearance 90；返回音乐页自动弹键盘 → 打开全屏/面板前 unfocus；搜索框重复语义 → 依赖 TextField 自身语义；dispose 测试强化；主题/导航/倍速测试适配新布局（ListView→CustomScrollView、98→90、98→90/≤710、确保可见 rate 芯片）。

### 完成

1. 服务/原生：`lib/services/music_appearance.dart`、`music_library_store.dart`、`music_desktop_lyrics.dart`、`android/.../MusicDesktopLyricsPlugin.kt`。
2. 页面：新 `lib/pages/music_desktop_lyrics_style_sheet.dart`；改 `music_playback_settings_sheet.dart`、`music_now_playing_page.dart`、`music_library_page.dart`。
3. l10n：三份 ARB + `app_localizations.dart` +21 key，共 **263 message keys**。
4. 测试：`music_appearance_test` 102→103、`music_desktop_lyrics_test` 55、`music_library_page_test` 84→86、`music_now_playing_page_test` 122→123（及阶段中新增后合计）；更新 `music_lyrics_store_test` 桩、`music_tab_navigation_test`、`music_page_theme_test`；全量 **31 文件 1194 项全过**。
5. 文档：计划 §20–§26；`../交接文档-2026-12-24-桌面歌词独立样式.md`、`../交接文档-2026-12-24-曲库列表搜索入口与胶囊播放条.md`、`../交接文档-2026-12-24-全屏黑胶唱片界面.md`、`../状态栏与灵动岛歌词可行性分析-2026-12-23.md`；`../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §26；契约 `round4-ui-fixes-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；`dart format --output=none --set-exit-if-changed lib test` 0 changed；`git diff --check` 干净；`./gradlew :app:compileDebugKotlin` 通过；全量 **31 文件 1194 项全过**。
- 最终 APK（2026-12-24）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-round4-20261224.apk`（109,619,858 B，sha1 `c0b86e557517e6e9881bcce35a5f150482436587`，`com.fqapp.fqapp`）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-round4-20261224.apk`（109,619,858 B，sha1 `6fd95659579ed13de52f933c890eb9908dbb0560`，`com.fqapp.fqapp.mod`）。
- 模拟器 `music_verify2`（证据 `ly_r4_*`/`ly_r4_final_*`）：
  - 音乐页搜索栏+胶囊条外观（`ly_r4_final_05_music.png`）；搜索 `LARGE`→「找到 1 首歌曲」、`zzz`→0 首+空态+清空；键盘弹出时固定栏隐藏且 `LARGE` 正常输入（`ly_r4_final_41_keyboard_on.png`）、键盘收起恢复（`ly_r4_final_42/43`）；从全屏页返回不自动弹键盘；
  - 桌面歌词样式面板改字号 20→29、颜色/渐变结束色、3 行、顶部/底部并持久化；原生日志 `show ok lines=9 positionMs=18302 playing=false gradient=true fontSize=29.0 lineCount=3 position=top`，`overlay added x=82 y=149 position=top anchor=true`（window frame `[82,149][998,357]`），底部锚定 frame 在安全区底部上方；悬浮窗截图显示卡拉OK高亮/渐变、后续行 3 行配置/顶部位置与持久化；
  - 黑胶唱片开关持久化（冷启/重装保留），开启后默认旋转唱片、有封面显示圆形封面（`ly_r4_27_disc_a.png`）/无封面占位（`ly_r4_18`）、点击唱片/空白切歌词与切回、语义切换正常（`ly_r4_19/20`）；e-ink 静止/黑白占位/播放设置入口由 123 项页面测试覆盖；
  - 标准最终 logcat 5,099 行 0 命中（FATAL/E flutter/Unhandled/RenderFlex overflow/AndroidRuntime FATAL），app.log 11,688 行 `[E]` 0；共存最终包启动/空库正常，logcat 2,060 行 0 命中、app.log 10,849 行 `[E]` 0；模拟器已关闭。

### 遗留 / 注意

- 桌面歌词默认样式/独立配置；不做字体家族/对齐/透明度/自定义十六进制色；不显示上一行；位置预设切换重锚、拖动不持久化。
- 曲库搜索不做拼音反查/模糊匹配/跨分段，不持久化查询；搜索栏随长列表滚动（单一稳定树换取焦点/短屏可用）。
- 黑胶默认关闭（在播放外观或播放设置开启），不持久化当前唱片/歌词子视图，无拖动旋盘/3D 翻转。
- 状态栏/灵动岛歌词尚未实现，等待用户在 §24 调研文档的 3 个决策问题（仿灵动岛悬浮层/跨应用/互斥与默认关闭）上确认后再立项；真机未验证。

---

## 2026-12-23（晚上·再续）歌单内歌曲搜索（中英双语）+ 歌曲排序（计划 §19，用户确认）

### 结论 / 决策

- 用户要求「添加歌单内歌曲搜索的功能，支持中英双语搜索，增加歌曲排序功能，支持按照首字母排序，按照歌手排序等等常用排序」。范围落地为 **歌单详情页（我的收藏与全部用户歌单）**：搜索框 + 排序面板；搜索/排序为页面会话视图，不改写歌单 `trackIds` 顺序、不持久化，切换歌单/离开重进重置，store 刷新保留。
- **搜索规范化/匹配**：新 `lib/services/music_search_sort.dart`：`normalizeMusicSearchText` 全角 ASCII→半角、全角空格/NBSP→空格、中英文标点/下划线/连字符等→空格、小写、合并空白去首尾；`matchesMusicTrackSearch/filterMusicTracks` 按空白/标点分词、多关键词 AND、子串匹配 `title/artist/album/sourceName`（移除 `subtitle` 防 `·` 跨字段误命中），空/纯空白/纯标点查询等价无搜索；返回副本不改输入；中文、英文大小写/全角与混合均可搜。
- **排序模型/规则**：`MusicSortMode{playlistOrder,titleInitial,artist,album,durationShort,durationLong,recentlyAdded}` 共 7 项；`musicSortInitial` 跳过前置空白/标点/数字取首个字母/汉字：英文 A–Z（大小写/全角归一），中文仅 GB2312 一级汉字（GBK 首字节 B0–D7、尾字节 A1–FE）按拼音首字母区间 A/B/…/Z 映射；数字/符号/繁体/生僻/扩展/不可编码字符归 `#`；`_gbkBytes` 识别编码替换字节 `0xA7F6` 视为不可编码并缓存，`_collationUnits` 对不可编码汉字使用 `0x110000+rune` 回退，保证 `㐀/㐁` 等有确定且互异单元；同首字母按 ASCII 小写码位、GB2312/GBK 字节、回退码位比较，`#` 后空串最后；歌手/专辑空值最后；时长升/降序 `durationMs<=0`（0/负）未知统一最后；最近添加（曲库）按 `addedAt` 降序；并列按曲名/原始索引稳定排序；返回新列表。
- **搜索/排序 UI**：
  - `MusicPlaylistPage` 非空歌单顶部搜索栏 `music-playlist-search-field`（`Semantics(label: 搜索提示)`、hint「搜索歌曲、歌手或专辑」、前缀搜索图标、有效查询显示 `music-playlist-search-clear`）；中文 IME 组词中（`composing` 有效未收起）暂缓过滤避免无结果闪烁；摘要 `music-playlist-filter-summary` 显示「找到 {count} 首歌曲」/「排序：{mode}」，同时出现以 ` · ` 连接；无结果可滚动空态 `music-playlist-search-empty`+提示+清空按钮 `music-playlist-search-empty-clear`，底部预留 `bottomInset`；空歌单保持原空态不显示工具栏。
  - 排序入口 `music-playlist-sort`（tooltip「排序：{当前}」，非默认强调色）；打开前 `FocusScope.unfocus()` 收起键盘；`showModalBottomSheet` 带 `barrierLabel`/路由名 `music-playlist-sort-sheet`；`_PlaylistSortSheet` 按 `MediaQuery.viewInsets.bottom` 底部抬升、最大高度 85%/720 可滚动、标题 `Semantics(header:true)`、7 项 ListTile `music-playlist-sort-<mode>` 带图标/`selected` 语义/勾选/强调色；打开期间切换歌单捕获 `playlistId` 不一致即丢弃旧选择。
  - 重排/队列协作：仅 `_canReorder`（歌单顺序且无有效搜索）保留 `ReorderableListView.builder`、拖拽柄与 ghost id 映射；搜索/排序生效改普通 `ListView.builder`、隐藏拖拽柄、`_onReorder` 守卫；`_visibleTracks` 结果缓存（tracks/query/sort/reload/切歌单失效）；`_playableTracks` 基于可见列表排除缺失文件；点歌曲/播放全部从当前可见可播放队列索引播放；无有效可播放项隐藏播放全部；时长文字 clamp 1.5 修复 320×360/3.0 字号行溢出。
- **l10n**：+14 三语 key（`musicPlaylistSearchHint/Clear/Empty/EmptyHint/Count`、`musicPlaylistSortTitle/Current/PlaylistOrder/TitleInitial/Artist/Album/DurationShort/DurationLong/RecentlyAdded`），各 **242 message keys**；英文 `Title initial A–Z`/`Recently added (library)`；简中「最近添加（曲库）」/繁中「最近加入（曲庫）」「清空搜尋」。
- **审查修复（2 个独立只读代理：核心 + UI）**：
  1. GBK 扩展区（尾字节 40–A0）汉字误落 GB2312 一级区间导致假首字母 → 仅接受 B0–D7/A1–FE 字节；繁体/生僻/扩展归 `#`；测试。
  2. 编码器替换字节 0xA7F6 被当有效编码致不可编码汉字排序坍缩 → `_gbkBytes` 返回 null + `0x110000+rune` fallback；测试 `㐀/㐁/說` 等。
  3. 标点不分词与 subtitle `·` 误命中 → 标点转空格、移除 subtitle、支持中文逗号/间隔号/连字符/冒号；纯标点=空查询。
  4. 空白查询 UI 判定不一致 → `_hasActiveSearch`（normalize 后非空）统一摘要/清空图标/拖拽守卫。
  5. 排序面板期间切歌单误应用旧选择 → 捕获 `playlistId` 判断。
  6. 键盘遮挡排序面板 → 打开前 unfocus + viewInsets 抬升并限高。
  7. 无结果空态忽略底部安全区 → padding `24 + bottomInset`。
  8. 语义缺口 → 搜索框 label、排序面板 header/selected/barrierLabel/路由名。
  9. IME 组词即过滤闪烁 → composing 有效未收起时跳过，上屏后生效。
  10. 性能/3.0 溢出 → 可见列表与 GBK 缓存；时长文字 clamp 1.5。
  11. 文案与测试缺陷 → `Title initial A–Z`/`Recently added (library)`、删空断言、补 320×360/3.0、键盘、安全区、语义、IME、空白查询、缺失过滤队列、store 刷新保留、切歌单丢选择等测试。

### 完成

1. 服务：新 `lib/services/music_search_sort.dart`（规范化、双语匹配/过滤、GB2312/GBK 首字母与排序、7 模式稳定排序、缓存）。
2. UI：`lib/pages/music_playlist_page.dart`（搜索栏/摘要/无结果空态/排序面板/语义/IME/键盘 inset/缓存/重排与队列协作）。
3. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+14 key，共 242）。
4. 测试：新 `test/music_search_sort_test.dart`（15）；`test/music_playlist_page_test.dart` 23→38；CI 30→31；合计 **31 文件 1122 项全过**。
5. 文档：`../后续功能详细计划-2026-12-22.md` §19 与状态表/交付；新 `../交接文档-2026-12-23-歌单搜索与排序.md`；`../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §25；契约 `D:/flutter-install/verify/playlist-search-sort-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart format 0 changed；`git diff --check` 干净；全量 **31 文件 1122 项全过**（`music_search_sort_test` 15、`music_playlist_page_test` 38）。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-playlistsearch-20261223.apk`（109,589,162 B，sha1 `eb0879e0a77bf2b6e440a17756afe84670872f28`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-playlistsearch-20261223.apk`（109,589,162 B，sha1 `a41cff43293a410b86c20a48dbe1bfa513c4e3ca`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`：
  - 首轮（`ly_ps_01..11_*`）：收藏 7 首进入歌单页；搜索 `LARGE`→`large 60m` 1 首（摘要「找到 1 首歌曲」）、`tone`→`m4b tone`/`mp4 tone` 2 首、`zzz`→「没有找到匹配的歌曲」+提示+清空按钮+「找到 0 首歌曲」，空态清空恢复；排序面板 7 项及当前勾选；首字母排序行序 `cancel 61m → 测试歌曲A → large 60m → lyrics demo track → m4b tone → mp4 tone → ogg meta`；歌手排序 `测试歌曲A` 首位、空歌手按曲名；搜索 `tone` + 歌手排序摘要「找到 2 首歌曲 · 排序：歌手 A–Z」，清空搜索保留歌手排序。
  - 最终包（`ly_ps_final_01..07_*`）：安装保留收藏 7 首/Night 1/Work 0；最终搜索 `LARGE`、排序面板（含「最近添加（曲库）」）与首字母排序行序通过；标准最终 logcat 3,278 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled、app.log 6,728 行 `[E]` 0；共存最终包首页/我的收藏 0 首正常、mod logcat 1,824 行 0 命中；标准 13 曲/4 lrc 完好。

### 遗留 / 注意

- 搜索/排序仅歌单详情页会话视图，不持久化；离开重进/切换歌单重置；不修改歌单保存顺序；搜索/排序状态禁用拖拽重排，恢复歌单顺序并清空搜索后拖拽柄回归。
- 搜索为规范化子串 AND（曲名/歌手/专辑/文件名），不做拼音输入反查（`qingtian`→晴天）、模糊纠错、同音字、中文分词；标点转分隔空格。
- 中文首字母/歌手/专辑排序仅覆盖 GB2312 一级常用简体字（同首字母按 GBK 字节近似拼音），繁体/生僻/扩展/不可编码字符归 `#` 并按码位确定顺序；搜索仍直接匹配原文；时长未知（0/负）排最后；最近添加按曲库 `addedAt` 非歌单加入时间。
- 无结果时仍显示「找到 0 首歌曲」摘要；空歌单不显示搜索/排序栏；模拟器未实测中文 IME 键盘组词/真机大歌单性能（widget/单测覆盖）。

---

## 2026-12-23（晚上·续）最近播放 + 更多默认播放背景与播放样式（计划 §18，用户确认）

### 结论 / 决策

- 用户要求「添加播放历史功能或者最近播放功能，添加更多可选的默认播放背景和播放样式的选择」。选择落地 **最近播放**（而非带时间戳/次数的完整历史）、将内置背景扩到 **8 个**，并新增 **3 种播放样式**（沉浸 / 经典封面 / 极简纯黑）集成进原播放背景面板（升级为「播放外观」）。
- **最近播放存储**：`MusicLibraryStore` 新键 `state:recent_played`（`{'trackIds': [...]}`，无 schema 升级）；`recentPlayedLimit=100`；`recentPlayedIds()` 最近在前、去重/去空白/截断、损坏回退空；`recordRecentPlayed(id)` 走 `_serialize` 串行，空白忽略、已最前 no-op、否则移到最前并 bump `changes`（box 不可用静默忽略）；`clearRecentPlayed()` 返回 `bool`（box 不可用 false，写入成功 true，仅有实际记录才 bump）；`remove()` 内 `_purgeTrackFromRecent` 异常隔离只记日志、规范化丢弃非字符串/空白/重复/超限项，不阻断封面/歌词清理和 `changes`。
- **记录时机/非阻塞**：`MusicPlayer` 新增可选 store 注入（`forTesting(library:)`）；`_recordRecentPlayback(track)` 捕获异常只记 W；`_load` 在 `play()` 成功且未被抢占后、`resume()` 在 `play()` 成功后以 `unawaited` 触发，移出渐入/媒体会话/状态保存关键路径（避免导入等串行存储占用时播放被拖延/无声）；播放失败不记录；`restore()` 不记录直到用户播放；覆盖 playQueue/next/previous/自动下一首/repeatOne/恢复起播；重复曲目去重不重排。
- **最近播放 UI**：曲库页分段栏新增第三项「最近播放」（`music-section-recent`），横向滚动改 `Wrap` 折行并对齐默认 padded 触控目标；分段栏字号 clamp 2.0，mini bar 整体 clamp 1.5、时间行 clamp 1.5（顺带修复 320dp 大字号 pre-existing 溢出）；`_recentTracks`/`_hasRecentRecord` 随 store 变化 `_reload()` 刷新；最近列表标题行改 `Wrap` 防英文大字号溢出；行键 `music-recent-track-<id>`、当前曲高亮、点按以当前最近列表快照作为队列播放、长按加入歌单；空态改 `SingleChildScrollView` 可滚（320×360 2.0/3.0 不溢出），原始记录非空但曲目全失效时显示清空按钮；`_clearRecent` 按返回值提示「已清空播放记录」/「清空播放记录失败，请重试」并保留记录，`hideCurrentSnackBar` 防提示排队。
- **更多默认播放背景**：`MusicBackground.presetIds` 3→8（新增 `forest` 森野 / `sunset` 落日 / `midnight` 午夜 / `sakura` 樱雾 / `mist` 晨雾）；独立生成 5 张 720×1280 原创抽象星空渐变 JPEG（重生成两轮：最终 luma≈23–30、p95≈34–45 对齐原 3 张且纹理更平滑）；`fromMap` 接受全部预设、非法回退 aurora；背景网格 `<330dp` 3 列否则 4 列，缩略图 `Image.asset(cacheWidth: 240)` 降低解码内存。
- **播放样式模型/持久化**：新 `MusicPlaybackStyle{immersive, classic, minimal}`（默认 immersive）+ `musicPlaybackStyleFromName` 容错；`MusicAppearanceStore` 新增 `playbackStyle` 通知器、`setPlaybackStyle`（先通知后尽力持久化、吞错、dispose 后 no-op）与 load 解析（`state:playback_style`，`{'style': name}`，不 bump changes/不改 schema）；`_playbackStyleTouched` 防止库未就绪前用户已选的样式被延迟 load 重试覆盖；dispose 释放四个 notifier。
- **播放样式渲染**：沉浸=原背景+模糊+遮罩+频谱；经典封面=背景+遮罩+顶栏与歌词区之间的封面卡片（108dp/矮屏 72dp、`cacheWidth: 384`、无封面或读取失败回退占位 disc 图标）且隐藏频谱；极简纯黑=`#0B0C10` 纯色底、无背景/模糊/遮罩/频谱/封面卡片；墨水屏忽略经典/极简图像层保持白底黑字；页面监听 `playbackStyle` 刷新。
- **播放外观面板**：头部/顶栏背景按钮 tooltip/语义统一为「播放外观」；「播放样式」区标题+说明「沉浸带背景与频谱，经典显示封面，极简纯黑」+3 个 ChoiceChip（键 `music-playback-style-{immersive,classic,minimal}`，默认 tap 高度、选中反色、单一语义 label/selected/tap、选择不关闭面板、`_busy` 时真正 disabled）；「播放背景」区标题改中立「播放背景」+ 8 预设自适应网格（缩略图 `cacheWidth:240`）+ 歌曲封面 + 相册自定义；极简时隐藏模糊提示、显示「极简纯黑样式不显示播放背景，切换其它播放样式后生效」并将背景网格/封面/相册禁用并 Opacity 0.45。
- **l10n**：新增 18 个 key（`musicNowPlayingAppearanceTitle`、`musicPlaybackStyleTitle/Hint/Immersive/Classic/Minimal/MinimalBackgroundNote`、5 个背景标签、`musicTabRecent`、`musicRecentEmpty/EmptyHint/Clear/ClearFailed/Cleared`），更新 2 个值（`musicNowPlayingBackgroundTitle`→播放背景 / Playback background；英文 minimal→Minimal dark、clear→Clear history、繁体 hint 统一「視覺佈局」等），三份 ARB 各 **228 message keys**。
- **审查修复（2 个独立只读代理：核心 + UI）**：
  1. 最近写入阻塞起播（高）：改为 `unawaited` 移出关键路径；注入 store 用慢/失败存储测试渐入/媒体会话照常完成。
  2. `_purgeTrackFromRecent` 异常中断 remove：异常隔离 + 规范化 + 失败注入测试。
  3. 清空假成功：返回 bool + 失败提示 + hideCurrentSnackBar。
  4. 延迟 load 覆盖本地样式选择：`_playbackStyleTouched` + 测试。
  5. 最近空态/分段栏/标题行英文大字号溢出：可滚动空态、`Wrap` 分段栏/标题行、字号 clamp、触控目标与测试。
  6. 工具提示/分区标题不一致、极简下背景选项看似可用：统一「播放外观/播放背景」、极简说明+禁用+淡化、隐藏模糊提示；样式芯片 disabled 语义、语义 selected。
  7. 缩略图全尺寸解码、经典封面参数与分辨率：cacheWidth 240/384、清理无用参数；新背景亮度/纹理重生成；补全部预设资源存在性测试防未提交。
  8. l10n 润色与测试补齐（缺失封面回退、e-ink 忽略样式、频谱随样式隐藏）。

### 完成

1. 服务：`lib/services/music_library_store.dart`（最近播放/清空/删除清理/播放样式配置）；`lib/services/music_player.dart`（最近记录非阻塞、store 注入）；`lib/services/music_appearance.dart`（播放样式、8 预设、touched 保护）。
2. 资源/UI：新 5 张 `assets/music/backgrounds/*.jpg`；`lib/pages/music_library_page.dart`（最近分段/列表/清空/空态/布局 clamp）；`lib/pages/music_now_playing_page.dart`（播放外观面板、样式、经典封面、极简纯黑、网格与缩略图缓存）。
3. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+18 key、更新值，共 228）。
4. 测试：5 个测试文件更新（108/80/55/102/63）；歌词库测试桩补新 store 方法；CI 仍 30；合计 **30 文件 1092 项全过**。
5. 文档：`../后续功能详细计划-2026-12-22.md` §18 与状态表/交付；新 `../交接文档-2026-12-23-最近播放与播放外观.md`；`../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §24；契约 `D:/flutter-install/verify/recent-appearance-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart format 0 changed；`git diff --check` 干净；全量 **30 文件 1092 项全过**（`music_library_store_test` 108、`music_appearance_test` 80、`music_player_test` 55、`music_now_playing_page_test` 102、`music_library_page_test` 63）。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-recentstyle-20261223.apk`（109,571,606 B，sha1 `27b118bb72e499f80f2b6dfbe547b115c39c4c7b`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-recentstyle-20261223.apk`（109,571,606 B，sha1 `cf37610c6c92e472f039b884221b61ded279a533`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`：
  - 首轮（`ly_rs_01..18_*`）：音乐页三项分段；最近空态→自动下一首后顺序记录→点击最近行置顶并播放快照队列→清空回空态并提示；播放外观面板显示 3 样式+8 背景；选择森野渲染；经典封面卡片显示；极简纯黑纯色无背景；冷启后最近列表/极简样式/森野背景保持；切回沉浸显示森野背景；日志零异常。
  - 最终包（`ly_rs_final_01..09_*`）：安装保留 13 曲/4 lrc（原自定义背景文件切换到预设时按设计清理）；最近列表保留 `large 60m`；播放外观面板显示新标题/说明/8 背景；选择极简显示说明且背景/封面/相册项 `clickable=false`；切回沉浸+关闭显示森野背景；标准最终 logcat 5,526 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled、app.log 6,494 行 `[E]` 0；共存最终包首页/音乐空库/最近项正常、mod logcat 2,211 行 0 命中；标准 13 曲/4 lrc 完好。

### 遗留 / 注意

- 最近播放为按曲目去重的最近列表（上限 100），无时间戳/播放次数/进度；点击最近行后列表重排而播放队列为点击时快照；失效 id 仅在清空/删除清理（可能暂占上限，空态提供清空）；清空无确认/撤销；最近行仅点按播放/长按加歌单，不单独提供收藏/删除按钮。
- 8 张背景为程序生成的原创抽象星空渐变（720×1280），5 张新背景已随仓库提交；播放样式为全局设置不按曲目记忆；极简纯黑为固定 #0B0C10；经典封面为固定卡片（矮屏 72dp），无旋转动画。
- 墨水屏忽略经典/极简样式保持白底；模拟器无音频输出不影响本次验证；未做真机大列表滚动/100 条最近性能与桌面/墨水屏真机外观验证。

---

## 2026-12-23（晚上）倍速播放（预设档位 / 自定义倍数，计划 §17，用户确认）

### 结论 / 决策

- 用户要求新增 **倍速播放** 功能并支持 **自定义倍数**。实现为全局播放设置（随 `state:playback_settings` 同箱持久化）与原生播放器 `setRate` 实时变速；入口位于「播放设置」面板模式芯片下方的「播放速度」区，提供 7 档预设与自定义输入弹窗。
- **设置模型/持久化**：`MusicPlaybackSettings` 新增 `playbackRate`（默认 1.0×），常量 `kMusicPlaybackRateMin=0.5`、`kMusicPlaybackRateMax=3.0`、`kMusicPlaybackRateDefault=1.0`、`kMusicPlaybackRatePresets=[0.5, 0.75, 1, 1.25, 1.5, 2, 3]`；`normalizeMusicPlaybackRate` 对非有限/非正数回退 1.0，正数夹紧 0.5–3.0 并保留两位小数；`toMap`/`fromMap` 容错（旧配置缺字段默认 1.0×）；`copyWith` 总是规范化倍速；`MusicPlayer` 构造与 `updatePlaybackSettings` 也规范化，保证模型/播放器/界面一致。
- **播放器实时应用/并发**：`updatePlaybackSettings` 检测倍速变化，当前播放器已创建时立即 `NativePlayer.setRate`（不重启、不 seek、不暂停），保存并刷新媒体会话；`_pushPlaybackRate` + `_rateEpoch` 丢弃过期回执，`_appliedRate` 跟踪当前播放器已确认生效的倍速。
  - 实时下发失败：回滚设置到原倍速并 `notifyListeners`/`_syncForeground`，不打断播放；再次选择目标值可重试。
  - 加载时下发失败：不阻断播放，媒体会话按实际默认 1.0× 展示（`_effectivePlaybackRate`），再次提交同值（点选同值芯片/自定义同值）或 `resume()` 自动重试。
  - 播放器创建中（`!player.isCreated`）改倍速只更新设置，`create` 完成后 `_load` 按最新倍速下发，不误判失败回滚。
  - `_load` 在 `create` 成功后、`play` 之前下发倍速（`create → setRate → setVolume → play`）；切歌/单曲循环/随机/删除当前曲/恢复队列后起播均重新应用保存倍速；暂停/恢复保持同一播放器倍速，暂停中改倍速立即下发。
- **媒体会话/桌面**：`_syncForeground` 传 `speed: _effectivePlaybackRate`、`minimumRate: 0.5`、`maximumRate: 3.0`；倍速变化/重试/回滚均刷新媒体会话（Android `PlaybackState.speed`）。补齐 Linux MPRIS `onSetting` 处理 `Rate`/`Volume` 写入：规范化后下发、更新设置/持久化/刷新会话，失败抛错（此前只读注册缺失会报 `stale_owner`）。
- **UI**：
  - `lib/pages/music_playback_settings_sheet.dart` 新增「播放速度」区：标题行 icon `gauge` + `Expanded` 单行省略标题 + 右侧当前值（`music-playback-rate-value`，整体 `Semantics(container:true, excludeSemantics:true, label: 播放速度：{rate}×)` 避免重复朗读）；预设 ChoiceChip `music-playback-rate-{0.5,0.75,1,1.25,1.5,2,3}`（文本 `0.5×`…`3×`，复用 e-ink 反色高对比芯片）；`music-playback-rate-custom`「自定义…」在当前值不在预设中时选中；点选/自定义用 `retryRate: true` 允许失败后同值重试（真实播放器无脏状态时 no-op）。
  - 新增 `_PlaybackRateDialog` StatefulWidget/State：控制器预填当前倍速并全选（输入即替换）、在 `State.dispose` 释放；`AlertDialog(scrollable: true)`；数字小数键盘；输入过滤 `^\d*\.?\d*$`（只允许数字与一个小数点，不截断多位数）；提交时去除末尾单独 `.` 后按 `^(\d+(\.\d{1,2})?|\.\d{1,2})$` 与 0.5–3.0 校验（接受 `.5`、`3.`、`1.50` 等），非法显示 `musicPlaybackRateInvalidRange` 并保留弹窗；`helperText` 常显范围提示、`helperMaxLines: 3`、`errorMaxLines: 4` 避免窄屏截断。
  - 顺带修复音量行英文 320dp/2.0 字号溢出（`Expanded` + 单行省略，`_sectionTitle` 增加 `singleLine` 参数）。
- **l10n**：三份 ARB + `lib/l10n/app_localizations.dart` 新增 7 个三语 key：`musicPlaybackRateTitle`、`musicPlaybackRateCurrent({rate})`、`musicPlaybackRateCustom`、`musicPlaybackRateDialogTitle`、`musicPlaybackRateLabel`、`musicPlaybackRateHint`、`musicPlaybackRateInvalidRange`；各 **210 message keys**，英文 `Playback speed`、`Custom playback speed`、`up to 2 decimal places`。
- **审查修复（2 个独立只读代理：核心 + UI）**：
  1. Linux MPRIS 可写 `Rate` 但未注册 `onSetting` → 补齐 Rate/Volume 处理与模拟 Linux 单测。
  2. `setRate` 失败静默不同步/无法重试 → 实时回滚 + 同值/resume 重试 + 加载失败实际 1.0× + `_rateEpoch` + 创建中保护；补测试。
  3. 直接构造的 `MusicPlaybackSettings` 绕过规范化 → `copyWith`/播放器构造/更新设置全路径规范化。
  4. 英文 320dp/2.0 字号面板标题与音量行 RenderFlex 溢出（8.5px）→ `Expanded` + 省略；补英文窄屏测试。
  5. 弹窗提示/错误截断、预填追加、`3.` 误判、键盘提交与语义重复 → helper 常显+多行、预填全选、末尾 `.` 规范化、语义合并、英文措辞；补边界与英文测试。

### 完成

1. 服务：`lib/services/music_playback_settings.dart`（倍速字段/常量/规范化/持久化）；`lib/services/music_player.dart`（实时/失败回滚/重试/创建竞态/媒体会话 speed/MPRIS onSetting）。
2. UI：`lib/pages/music_playback_settings_sheet.dart`（播放速度区、自定义弹窗、无障碍合并、英文窄屏修复）。
3. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+7 key，共 210）。
4. 测试：`test/music_playback_settings_test.dart` 7→9；`test/music_player_test.dart` 43→51；`test/music_library_page_test.dart` 54→57；`_app`/`mountPage` 支持指定 locale；CI 仍 30 文件。
5. 文档：`../后续功能详细计划-2026-12-22.md` §17 与状态表/交付；新 `../交接文档-2026-12-23-倍速播放.md`；`../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §23；契约 `D:/flutter-install/verify/playback-rate-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart format 0 changed；`git diff --check` 干净；全量 **30 文件 1064 项全过**（`music_playback_settings_test` 9、`music_player_test` 51、`music_library_page_test` 57）。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-musicrate-20261223.apk`（109,384,187 B，sha1 `f804e33dd63ce1ee9c748178d378c29b6c1b1bb7`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-musicrate-20261223.apk`（109,384,187 B，sha1 `1e419651cc025acdd57e4fd5609e0f6469539c5a`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`（证据 `ly_rate_01..22_*`、`rate_mediasession_*.txt`）：
  - 安装保留 13 曲/4 lrc/1 背景；设置面板显示 `播放速度：1×`、7 个预设与自定义；自定义弹窗预填 `1` 且全选（键入 `3.5` 直接替换），`3.5`/`1.234` 显示完整错误「请输入 0.5–3.0 之间的倍数（最多两位小数）」，`1.2` 生效显示 `播放速度：1.2×`。
  - 播放 `large 60m` 媒体会话 `PLAYING speed=1.2`；打开面板点 `1.5×` 后 `speed=1.5`；暂停后 `PAUSED speed=1.5` 且重开面板 `播放速度：1.5×`、弹窗预填 `1.5`；暂停中自定义 `2.25×` 后媒体会话暂停/播放均 `speed=2.25`，继续播放约 6s 后暂停进度由 `02:52` 前进到 `03:34`。
  - `force-stop` 冷启后设置面板仍 `播放速度：2.25×`，恢复播放 `large 60m` 媒体会话 `PLAYING speed=2.25, position=214720`（进度保持）；重置 `1×` 成功。
  - 共存最终包 mod 启动首页正常、音乐空库、设置默认 `播放速度：1×`；标准包 13 曲/4 lrc/1 背景完好；标准最终 logcat 2,264 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled、app.log 5,547 行 `[E]` 0；共存 mod logcat 2,144 行 0 命中。

### 遗留 / 注意

- 倍速范围 0.5–3.0×、最多两位小数；预设 `[0.5, 0.75, 1, 1.25, 1.5, 2, 3]`，1.75/2.5 等可自定义输入。
- 使用原生播放器默认变速（改变音调，非保持音高）；模拟器 `-no-audio` 无法主观验证各档听感/音质，`setRate`/媒体会话 speed 由单测与模拟器验证；真机音质/耗电待验证。
- 倍速随全局设置持久化，不按曲目单独记忆；冷启恢复上次倍速。
- Linux MPRIS 写入已接入并有模拟单测，未在真实 Linux 桌面客户端实测；Android 媒体卡片仅展示倍速。

---

## 2026-12-23（傍晚）定时关闭（播完当前曲后 / 自定义时长，计划 §16，用户确认）

### 结论 / 决策

- 用户要求新增 **定时关闭** 功能，支持 **播完当前曲后关闭** 与 **自定义时长关闭**。实现为会话级播放器定时器，入口放在现有「播放设置」底部面板（音量滑杆下方），不新增持久化键、不改存储 schema；冷启/进程被杀后定时自动恢复关闭。
- **状态模型**：新 `lib/services/music_sleep_timer.dart`：`MusicSleepTimerMode{off, endOfTrack, duration}`；`MusicSleepTimerState.off()/endOfTrack()/duration(remaining:)` 不可变值对象（`==/hashCode/toString`、`isActive`）；常量 `kMusicSleepTimerMinMinutes=1`、`kMusicSleepTimerMaxMinutes=600`；`formatMusicSleepTimerRemaining(Duration)` 向上取整秒，输出 `mm:ss` 或 `hh:mm:ss`。
- **会话定时器**：`MusicPlayer.sleepTimer` 为 `ValueNotifier<MusicSleepTimerState>`（初始 off）；公开 `setSleepTimerAfterCurrentTrack()`、`setSleepTimerFor(Duration)`、`cancelSleepTimer()`。自定义时长使用单调 `Stopwatch` + `Timer.periodic(1s)` 仅刷新 `remaining` 显示 + `Timer(duration)` 触发到期，并以 generation 令牌保证替换/取消后旧回调失效；重复设置会取消旧计时器。
- **到期/播完当前曲行为**：
  - `endOfTrack`：当前曲自然完成时（`_handleCompleted`）取消定时并 `_stopPlayback(fadeOut:false)` 停止，保留当前曲目与队列；优先于单曲循环（不重播）；手动上一首/下一首后定时跟随新的当前曲；停止后可再次播放。
  - `duration`：到期播放中先清除定时，再走 `_stopPlayback(fadeOut:true)`（歌曲渐入渐出开启时先 220ms 渐出再停止）；保留当前曲、队列与播放模式，不清空、不退出应用。
  - 到期时若已暂停或无播放器（恢复队列但未起播）：仅清除定时为 off，不改写当前/待恢复进度，不发送播放器控制调用；之后恢复播放不会因已清除的定时器自动停止。
  - `_sleepStopPending` 防止到期渐出期间收到自然 `completed` 事件触发 `repeatOne` 重播或自动切歌；`whenComplete` 复位。
  - 手动 `stop()`、`cancelSleepTimer()`、替换定时、`stopIfTrack(当前曲)` 均清除定时；删除非当前曲不清除。
- **UI**：`lib/pages/music_playback_settings_sheet.dart` 音量滑杆下方新增「定时关闭」区（`ValueListenableBuilder` 监听 `player.sleepTimer`）：三个 ChoiceChip（复用 `_choiceChip`，e-ink 反色/无勾选/描边）——`music-sleep-timer-off`（关闭）、`music-sleep-timer-end`（播完当前曲后关闭）、`music-sleep-timer-custom`（自定义时长…）；`endOfTrack` 显示说明 `music-sleep-timer-note`；`duration` 显示倒计时 `music-sleep-timer-countdown`（`剩余 {time} 后关闭播放`）。
- **自定义弹窗**：独立 `_SleepTimerMinutesDialog` StatefulWidget/State 持有 `TextEditingController` 并在 `State.dispose` 释放，错误态保存在 State（避免路由重建丢状态/提前销毁）；`AlertDialog(scrollable:true)` 适配窄屏/大字号；数字键盘 + `FilteringTextInputFormatter.digitsOnly`，移除 3 位长度截断使四位 `1000` 由 1–600 校验拒绝并显示 `请输入 1–600 之间的分钟数`；取消/确定回传分钟数后调用 `setSleepTimerFor`。
- **l10n**：三份 ARB + `lib/l10n/app_localizations.dart` 新增 10 个三语 key（`musicSleepTimerTitle`、`musicSleepTimerOff`、`musicSleepTimerEndOfTrack`、`musicSleepTimerCustom`、`musicSleepTimerDialogTitle`、`musicSleepTimerMinutesLabel`、`musicSleepTimerMinutesHint`、`musicSleepTimerInvalidRange`、`musicSleepTimerEndNote`、`musicSleepTimerRemaining({time})`），各 **203 message keys**。
- **审查修复（2 个独立只读代理：核心 + UI）**：
  1. 墙钟 `deadline` 受系统时间调整影响且状态暴露无用字段 → 改单调 `Stopwatch` + generation 令牌，状态仅保留 `mode/remaining`。
  2. 到期渐出与自然 `completed` 竞态可能重播/切歌 → `_sleepStopPending` 守卫并补歌曲渐入渐出开启时的竞态测试。
  3. 暂停/无播放器到期错误停止或清 progress → 仅清定时保留进度；补暂停保留 12s、恢复队列 pending position 13s 回归测试。
  4. 弹窗状态放在 `showDialog` 闭包外/`controller` 提前销毁/3 位输入截断 → StatefulWidget 管理 controller+错误态、`scrollable:true`、移除长度限制；补 `1000` 拒绝和 320×360/2.0 字号弹窗测试。
  5. 编辑中误删 `MusicPlayer` 的 `playing/hasPrevious/hasNext/position/duration` getters → 立即恢复，最终 analyze 零 issue。

### 完成

1. 服务：新 `lib/services/music_sleep_timer.dart`；`lib/services/music_player.dart`（`sleepTimer`、设置/取消 API、单调计时与到期处理、`_sleepStopPending`、stop/stopIfTrack/替换清理）。
2. UI：`lib/pages/music_playback_settings_sheet.dart`（定时关闭区、三芯片、提示/倒计时、Stateful 自定义弹窗、scrollable、校验与不截断）。
3. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+10 key，共 203）。
4. 测试：新 `test/music_sleep_timer_test.dart`（4）；`test/music_player_test.dart` 34→**43**；`test/music_library_page_test.dart` 52→**54**；5 个测试假播放器补 `sleepTimer` 桩；CI 29→**30**。
5. 文档：`../后续功能详细计划-2026-12-22.md` §16 与状态表/交付；新 `../交接文档-2026-12-23-定时关闭.md`；`../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §22；契约 `D:/flutter-install/verify/sleep-timer-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart format 0 changed；`git diff --check` 干净；全量 **30 文件 1051 项全过**（`music_sleep_timer_test` 4、`music_player_test` 43、`music_library_page_test` 54）。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-sleeptimer-20261223.apk`（109,342,103 B，sha1 `ac4b9f6e395bb6428b10cfd39a35f8f5599ae3bb`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-sleeptimer-20261223.apk`（109,342,103 B，sha1 `e7c8a8b453d59748e2059709dd1740eaa3cab212`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`：
  - 首轮（`ly_110..129_*`）：设置面板「定时关闭」三芯片/选中态/提示正常；单曲循环 + 播完当前曲后关闭，播放 8s `测试歌曲A` 后 9.5s 仍当前曲且播放已停止（按钮「播放」、进度 0%），未单曲重播，重开面板定时已关闭；自定义输入 `0` 显示「请输入 1–600 之间的分钟数」，输入 1 分钟显示 `剩余 00:56 后关闭播放`，62s 后自动停止（单曲循环下同样停止），重开面板已关闭；恢复列表模式；共存包安装/冷启空音乐库正常，标准包 13 曲/4 lrc/1 背景完好；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled。
  - 最终包（`ly_final_01..13_*`）：安装保留 13 曲/4 lrc/1 背景；设置面板完整显示定时区；自定义弹窗输入 `1000` 保留为 `1000` 并显示范围错误；清空改输 `15` 生效，显示 `剩余 14:55 后关闭播放`；点「关闭」恢复 off、倒计时消失；共存最终包 mod 首页/音乐空库正常（既有启动超时重试），标准包 13 曲/4 lrc/1 背景完好；最终标准 logcat 4,671 行 0 命中，app.log（`files/logs/app.log`）4,455 行 `[E]` 0；共存 mod logcat 2,214 行 0 命中。

### 遗留 / 注意

- 定时关闭为**会话级**状态，不写入持久化；冷启/进程被杀后自动恢复 off。
- 只停止播放，不清空队列/当前曲、不退出应用；播放模式、音量、队列保持不变。
- 暂停或无播放器时到期仅清除定时，不改写/清空进度；定时消失后恢复播放不会自动停止。
- 「播完当前曲后关闭」在自然完成时直接停止（不再渐出）；自定义时长在播放中到期且歌曲渐入渐出开启时会先渐出 220ms。
- 依赖进程内 Dart `Timer`；若系统杀进程则定时丢失；模拟器 `-no-audio` 无法主观验证渐出听感（由 `setVolume` 序列单测覆盖）；真机后台/锁屏长时间计时待验证。

---

## 2026-12-23（下午·再续）播放模式（列表/单曲循环/随机）+ 歌曲/音量渐入渐出（计划 §15，用户确认）

### 结论 / 决策

- 用户要求新增 **单曲循环、随机播放、列表播放** 三种播放模式，以及 **歌曲渐入渐出**、**音量渐入渐出** 功能。新增 `lib/services/music_playback_settings.dart`（`MusicPlaybackMode{list, repeatOne, shuffle}`、`MusicPlaybackSettings{mode, songFadeEnabled, volumeFadeEnabled, volume}`，默认 `list / 渐入渐出开 / 渐入渐出开 / 1.0`；`mode.next` 循环 `list→repeatOne→shuffle→list`；容错 `fromMap`、`toMap`、`copyWith`、`==`；`normalizeMusicVolume` clamp 0..1/NaN→1.0）；常量渐变时长 `kMusicSongFadeInDuration=280ms`、`kMusicSongFadeOutDuration=220ms`、`kMusicVolumeFadeDuration=180ms`、`kMusicVolumeFadeStep=30ms`。持久化新增同箱 `state:playback_settings`（`MusicLibraryStore.playbackSettingsConfig/savePlaybackSettingsConfig`，复用配置 map 读写、不 bump changes/不改 schema）；无旧数据兼容问题（缺省即默认设置）。
- **播放模式**：
  - `list`（列表播放）：保持原有行为，按队列顺序自动/手动 next、previous，播完末曲停在末曲并回到 0（不循环列表）。
  - `repeatOne`（单曲循环）：自然播完后 `resume()` 从 0 重播当前曲（seek 0 + play + 渐入）；手动上一首/下一首仍按列表边界，末曲手动 next 禁用。
  - `shuffle`（随机播放）：`_shuffleBag` 随机袋保证除当前曲外所有曲目在重复前各播放一次，袋空后重新洗牌（排除当前避免连播同曲）；`_shuffleHistory`（上限 100）支持上一首沿历史回退；单曲队列无 next/prev；随机切换在 `next`/`previous` 串行队列 `_navigationFuture` 中执行，避免双击 next 重复入历史/丢袋项；切歌/重排/删除/恢复/切模式时重置洗牌状态。
  - 模式切换 / 上一首 / 下一首状态变化会 `_syncForeground()` 刷新通知栏/媒体会话 `hasPrev/hasNext`。
- **歌曲渐入渐出**：`MusicPlayer` 维护目标 `_settings.volume` 与实际发送给原生 `NativePlayer.setVolume` 的 `_audibleVolume`，用单 ramp 定时器（约 30ms 节拍、真实流逝时间归一化）驱动音量包络；`play()` 前 `_preparePlaybackVolume` 先置起点（歌曲渐变开→0，关→目标），`play()` 后渐入到目标；`pause()`/`stop()`/`stopIfTrack(当前曲)`/切歌 `_load` 在真正 pause/释放/创建新曲前先渐出到 0（旧曲自然播完不重复渐出；暂停/停止请求等待渐出完成，动作令牌 `_actionEpoch`/`_generation` 防止被后续操作接管）；停止/释放时取消 ramp。
- **音量渐入渐出**：新增应用内音量目标（0..1，设置面板 0–100%、20 档 5% 步进，与系统媒体音量相乘）；播放中修改音量时，`volumeFadeEnabled=true` 从当前实际音量平滑 ramp 到新目标（180ms），关闭时立即 `setVolume(new)`；暂停中修改则直接更新物理音量，恢复播放按歌曲渐入规则从 0 渐入到新目标；音量滑杆本身带实时百分比（tabular figures、单行、`ExcludeSemantics`、`Slider.label` 音量 + `showValueIndicator: never` 单一语义节点）。
- **并发/竞态加固（独立审查后）**：`_load` 改为**先等旧曲渐出/保存状态完成，再提交新 `_index` 与状态**，所有 `await` 边界同时校验 `_generation` 与 `_actionEpoch`，暂停/恢复/停止在切歌渐出窗口内抢占时不会把旧播放器绑定到新索引或丢加载；`stopIfTrack` 即使在渐出中被暂停等操作抢占也仍从队列移除被删曲目并修正索引/清理幽灵会话；暂停/停止/切歌渐出期间用户改音量不再取消渐出（保持 ramp 到 0，完成后再用新目标）；原生 `playing=false` 事件仅在 `playWhenReady=false` 时取消 ramp，避免缓冲抖动截断渐入/音量渐变；切模式刷新媒体通知能力位；`next/previous` 串行。
- **UI**：
  - 新 `lib/pages/music_playback_settings_sheet.dart`：底部面板「播放设置」，三枚模式 ChoiceChip（`music-mode-{list,repeatOne,shuffle}`，带列表/单曲/随机图标，选中强调色反色+无勾选、e-ink 高对比）、两个 `SwitchListTile`（`music-song-fade-toggle` 歌曲渐入渐出、`music-volume-fade-toggle` 音量渐入渐出，墨水屏黑轨白滑块/白轨黑描边黑滑块，普通主题强调色）、音量行（图标随静音切换 `volume_x/volume_2`、标题、百分比读数 `music-volume-value`、`Slider` `music-volume-slider`，墨水屏 inactive `#BDBDBD`）；`_apply` 相同设置 no-op。
  - `MusicLibraryPage` AppBar 新按钮 `music-playback-settings`（`settings_2`，tooltip 播放设置）→ 打开设置面板；迷你播放条新增模式按钮 `music-play-mode`（标准 48dp 触控目标，图标 `list_music/repeat_1/shuffle`，tooltip/语义 `播放模式：{当前模式}`，点击循环切换）。
  - 全屏播放页底部控制行新增左侧模式按钮 `music-now-playing-play-mode` 与右侧设置按钮 `music-now-playing-playback-settings`（对称布局保持播放按钮居中；设置按钮无曲目时仍可用，disabledColor 与兄弟按钮一致）。
  - **l10n**：新增 11 个三语 key（`musicPlayModeList/RepeatOne/Shuffle`、`musicPlayModeCurrent({mode})`、`musicPlaybackSettingsTitle`、`musicPlaybackModeSection`、`musicSongFadeTitle/Hint`、`musicVolumeFadeTitle/Hint`、`musicVolumeLabel`），英文列表模式用 "Play in order"；三份 ARB 各 **193 message keys**（`app_localizations.dart` 同步 getter/`_formatMessage`/三语 map）。
- **测试**：新 `test/music_playback_settings_test.dart`（7）；`test/music_player_test.dart` 19→**34**（模式切换/持久化/恢复、单曲循环完成重播、随机袋无重复/历史上一首/单曲、随机完成、歌曲渐入 setVolume 0→1 单调、暂停/恢复渐出渐入、停止渐出、切歌旧渐出→新渐入、暂停抢占切歌、双击 shuffle next、渐出中改音量、缓冲 playing=false 不截断、stopIfTrack 抢占、模式切换刷新通知）；`test/music_library_store_test.dart` 101→**102**；`test/music_library_page_test.dart` 48→**52**（模式按钮、设置面板交互/no-op、窄屏+textScale 2.0、墨水屏高对比配色）；`test/music_now_playing_page_test.dart` 95→**97**（全屏模式/设置按钮、无曲目设置按钮可用）；假播放器补 `playbackSettings/updatePlaybackSettings` 桩；`music_lyrics_store_test` 桩补 store 设置方法；CI 28→**29**；合计 **29 文件 1036 项全过**。

### 完成

1. 服务：新 `lib/services/music_playback_settings.dart`；`lib/services/music_player.dart`（模式/随机袋/历史、渐入渐出 ramp、设置持久化/恢复、并发守卫）；`lib/services/music_library_store.dart`（`state:playback_settings`）。
2. UI：新 `lib/pages/music_playback_settings_sheet.dart`；`lib/pages/music_library_page.dart`（AppBar 入口、迷你条模式按钮）；`lib/pages/music_now_playing_page.dart`（全屏模式/设置按钮与面板入口）。
3. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+11 key，共 193）。
4. 测试：新 `test/music_playback_settings_test.dart`；扩展 `music_player_test`、`music_library_store_test`、`music_library_page_test`、`music_now_playing_page_test`；更新 4 个测试假播放器与歌词库测试桩；CI 增第 29 文件。
5. 文档：`../后续功能详细计划-2026-12-22.md` §15 与状态表/交付；新 `../交接文档-2026-12-23-播放模式与渐入渐出.md`；新 `../新增功能记录.md`；`D:/flutter-install/verify/RUNBOOK.md` §21；契约 `D:/flutter-install/verify/playback-modes-fades-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart 文件 format 0 changed；`git diff --check` 干净；全量 **29 文件 1036 项全过**。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-playmode-20261223.apk`（109,357,611 B，sha1 `de0bc5379ea3fa262a1271d8a71c29fd799feeb1`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-playmode-20261223.apk`（109,357,611 B，sha1 `247caf0ae6292bed6f2796f1f4cfb097a8c7bede`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`（最终包证据 `{shots,dumps}/ly_80..105_*`）：
  - 安装保留 13 曲/4 lrc/1 背景；音乐页 AppBar 出现「播放设置」按钮（均衡器/播放设置/导入），迷你条模式按钮 48dp + 提示 `播放模式：列表播放`；设置面板三模式芯片 + 两个渐入渐出开关 + 音量 100% 滑杆（语义 `100%, 音量`）均正常，选中芯片强调色反色显示。
  - 单曲循环：模式按钮/设置面板切至单曲循环，播放 8s `测试歌曲A`，9.5s 后仍为 `测试歌曲A` 且播放中（位置 45%，第二轮），未自动切歌。
  - 随机播放：限制性单命令测试 `large 60m`→next 随机到 `lyrics demo track`→暂停→previous 回到 `large 60m`；模式按钮提示 `播放模式：随机播放`。
  - 设置持久化：设置面板关闭歌曲/音量渐入渐出并调音量 50%，`force-stop` 冷启后 迷你条模式仍 `随机播放`、当前曲 `large 60m` 恢复、设置面板音量 `50%, 音量`、两个开关原始 XML `checked=false`；重新打开开关并设 100% + 列表模式后恢复默认；全屏页 5 按钮（模式/上一首/播放/下一首/设置）可打开播放设置，播放按钮保持居中（widget 几何断言）。
  - 共存/日志：最终共存包安装 mod 首页/音乐空库正常；标准包 13 曲/4 lrc/1 bg 完好；最终 logcat 7,196 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled；app.log 3,472 行 `[E]` 0。
- 独立只读审查（2 个代理）修复：`_load` 渐出窗口并发（先渐出再提交索引 + 全 await 校验 generation/actionEpoch）、stopIfTrack 被抢占仍删队列、渐出中改音量不截断渐出、`playing=false` 仅在 `playWhenReady=false` 取消 ramp、切模式刷新通知栏 hasPrev/hasNext、shuffle 双击 next 串行；设置面板 e-ink 高对比配色、迷你条模式按钮恢复 48dp 触控目标、全屏设置按钮无曲目仍可用、测试 `textScale 2.0` 真正作用于弹层、英文文案 "Play in order"；补 6 项竞态回归测试/e-ink 配色测试/无曲目设置测试。

### 遗留 / 注意

- 列表播放保持原行为：顺序播完停止在末曲（不循环列表）；单曲循环仅自然播完重播当前曲，手动 next/prev 仍按列表边界；随机播放自然播完/手动 next 随机（随机袋不重复直到全部体验一次），上一首沿随机历史；单曲队列随机/列表无 next。
- 歌曲渐入渐出为**顺序淡出→淡入**（切歌时旧曲先 220ms 淡出，再创建新播放器 280ms 淡入），不是重叠 crossfade；自然播完旧曲不重复淡出；暂停/停止/切歌渐出完成后再 pause/释放/加载；重复点按下一首在渐出窗口内现在保持旧曲状态一致（先前的竞态已修）。
- 音量是**应用内播放器音量**（0–100%，与系统媒体音量相乘），非修改系统媒体流；音量滑杆 20 档（5% 步进）；`volumeFadeEnabled` 控制调节时平滑过渡，歌曲渐入渐出控制播放/暂停/停止/切歌的音量包络；两者独立开关，默认开启，持久化 `state:playback_settings`。
- 随机袋/历史不持久化，冷启后保留队列/当前索引与模式，随机历史清空（上一首初始禁用）；真机实际听感/低端机 30ms ramp 性能待验证（模拟器无音频输出，渐变由原生 setVolume 调用序列测试验证）；桌面歌词/迷你条频谱/歌词面板样式不受影响。

---

## 2026-12-23（下午·续）歌词面板背景直通专辑封面模糊（计划 §14，用户反馈）

### 结论 / 决策

- 用户指出上一轮「背景透明度」实际只调深色遮罩，要求改成**直通专辑封面模糊效果**。已实现：`backgroundTransparency` 语义升级为「0% = 当前背景 + 默认遮罩（与旧版完全一致）；>0 时在基础背景之上按透明度叠加全屏**专辑封面高斯模糊层**（`music-now-playing-cover-blur`，Opacity = transparency），同时深色遮罩 alpha × `(1 - transparency)`；100% = 完全透出模糊封面且无遮罩」。此前 §13 条目中“仅遮罩”描述为上一版行为，现由本条取代。
- **模糊源/回退**：优先当前曲目 `coverPath`；无封面或读取失败时模糊当前选中的 `MusicBackground`（预设/自定义/封面回退）；背景类型为 `cover` 且文件失败时直接回退 `_presetImage(presetId)`，不再对同一损坏路径二次解码。无封面时模糊层同样完整生效（专辑封面缺失曲目回退模糊当前背景）。
- **模糊实现**：`ImageFiltered(ImageFilter.blur(sigmaX/Y: 28, tileMode: TileMode.clamp))` + `ClipRect` + `RepaintBoundary`（避免边缘透明羽化/溢出）；模糊源解码宽度上限 **384px**（初版 1440，审查后降内存且 100% 截图与 1440 版像素指标一致）；软件光栅化（`usesSoftwareGpuRendering`）跳过 `ImageFiltered`，改用 48px 低分辨率解码 + `FilterQuality.low` 双线性放大近似，避免 SwiftShader/低端设备实时模糊卡顿；墨水屏不渲染该层。
- **可访问性/交互**：背景层与模糊层均 `IgnorePointer + ExcludeSemantics`（`_backgroundImage`/`_presetImage` 图片补 `excludeFromSemantics: true`，errorBuilder 回退也被外层 ExcludeSemantics 覆盖），装饰背景不再进入语义树；`Opacity` 直接跟手滑块；所有既有背景/遮罩/频谱层顺序保持（基础背景 → 模糊封面层 → 遮罩 → 环境频谱 → SafeArea 内容）。
- **背景面板提示**：当选表格背景透明度 > 0 时，背景选择面板顶部显示说明「歌词样式背景透明度 > 0：正在叠加专辑封面模糊层，所选背景在 0% 时完全显示」（key `music-background-blur-note`），避免高透明度下切换预设/自定义背景看似无效；样式面板提示更新为「调高后透出专辑封面模糊背景（无封面时模糊当前背景）」。
- **l10n**：更新 3 条背景透明度提示文案（zh / zh_TW / en），新增 1 个三语 key `musicNowPlayingBackgroundBlurNote`；三份 ARB 各 **182 message keys**（`app_localizations.dart` 同步 getter/三语 map）。

### 完成

1. 渲染：`lib/pages/music_now_playing_page.dart`（`_buildBlurredCoverLayer`、`_backgroundImage/_presetImage` 增加 `cacheWidth/filterQuality/excludeFromSemantics`、模糊层叠加与遮罩联动、`ExcludeSemantics`、软件渲染降级、背景面板提示）；`lib/services/music_appearance.dart` 更新 `backgroundTransparency` 文档语义；无新持久化字段/存储键（沿用 `state:lyrics_style`）。
2. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+1 key，共 182；hint 更新）。
3. 测试：`test/music_now_playing_page_test.dart` 90→**95**，合计 **28 文件 1007 项全过**（CI 仍 28）。新增/强化：0/50/100% 下模糊层 Opacity 与遮罩联动、`ImageFiltered` 精确匹配 `sigma=28 + TileMode.clamp`、模糊源 `ResizeImage.width=384`、无封面/自定义背景/自定义封面失败/`cover` 类型失败回退、软件渲染无 `ImageFiltered` 且 `ResizeImage.width=48 + FilterQuality.low`、装饰背景与模糊层语义树 0 个 image 节点、背景面板模糊说明提示与默认 0% 不显示、320dp/大字号此前保持。
4. 文档：`../后续功能详细计划-2026-12-22.md` §14 与状态表/交付；新 `../交接文档-2026-12-23-背景封面模糊.md`；`RUNBOOK.md` §20；契约 `lyrics-cover-blur-contract.md`（并更新 `lyrics-style-contract.md` §5 说明）。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart 文件 format 0 changed；`git diff --check` 干净；全量 **28 文件 1007 项全过**。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-coverblur-20261223.apk`（109,318,867 B，sha1 `a07da8ad78b5de33f89c18cd6517df59d5d48671`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-coverblur-20261223.apk`（109,318,867 B，sha1 `c54fe65695da40f475098305bb91e7d4d76a657a`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`（最终包证据 `{shots,dumps}/ly_45..70_*`）：
  - 普通包 `install -r` 保留 13 曲/4 lrc/1 背景；`测试歌曲A`（有封面）暂停在 0:00，全屏页 0% 基线为极光+遮罩；设置 100% 后整屏透出封面模糊渐变（橙→蓝灰，光滑无条纹、无遮罩），背景带边缘能量 `4.02→0.96`，均值 RGB `[48.6,81.5,50.6]→[122.5,102.2,82.4]`；50% 为混合（边缘能量 2.96、均值 `[82.5,95.8,66.2]`，与 0% 像素差异 89.78%，0↔100% 100%，50↔100% 99.74%）；最终包 100% 截图指标与初版完全一致。
  - 无封面曲 `lyrics demo track` 100% 回退模糊当前极光背景（边缘 1.60、均值 `[82.6,135.3,83.9]`）；`force-stop` 冷启（遇既有 backend startup timeout，点重试后）后页面像素与冷启前 0.00% 差异、样式面板滑杆仍 `100%, 背景透明度`，验证持久化。
  - 最终包背景面板弹出时显示模糊叠加说明 `ly_64_final_bg_sheet.xml`；恢复默认后滑杆 `0%, 背景透明度`、页面背景带恢复 `4.02/[48.6,81.5,50.6]` 基线（`ly_68_final_*`）。
  - 最终共存包安装启动正常（mod 首页/音乐空曲库）；标准包数据完整（测试歌曲A/large 60m/歌词 demo、4 lrc、1 bg）；最终 logcat 13,443 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled；app.log 2,215 行 `[E]` 0，7 条 `[W] _ClientSocketException` 为本地后端冷启超时既有日志（非本功能）。
- 独立只读审查（2 个代理）并修复：装饰背景/回退图语义泄漏 → ExcludeSemantics + excludeFromSemantics；`cover` 类型失败回退重复解码 → 直接预设；模糊源解码 1440→384 降内存；高透明度下背景选择看似失效 → 背景面板说明提示；软件渲染测试补 `width=48` 断言、ImageFilter 精确断言、封面失败与语义测试。
- 审查备注：验证模拟器 `reqGlEsVersion=196608`（GLES 3.0）导致 `usesSoftwareGpuRendering=false`，实际走的是 `ImageFiltered` 路径且稳定无崩溃；软件降级路径仅由 widget 测试覆盖（既有应用级 renderer capability 检测未改动）。

### 遗留 / 注意

- 仅在应用内全屏播放页生效；桌面歌词、迷你播放条、EQ 频谱不变。
- 背景透明度 > 0 且曲目有封面时，模糊封面层叠加在当前所选播放背景之上（高透明度会覆盖预设/自定义背景；背景面板已提示，0% 完全显示所选背景）；若后续想让“所选背景自身模糊”，可改为按背景类型分流或增加独立「封面模糊」开关。
- 高斯模糊半径固定 28 逻辑像素，透明度控制的是模糊层不透明度 + 遮罩减淡，不是模糊半径；`ImageFiltered` 在无头 SwiftShader 模拟器上运行稳定，未复现此前 `MaskFilter+Shader` 崩溃；软件降级是低分辨率近似而非真高斯；真机低端 GPU 表现/耗电待验证。
- 封面模糊源解码上限 384px、软件 48px；无封面/坏封面回退模糊当前背景；未做真机性能 profiling。

---

## 2026-12-23（下午）歌词面板样式自定义：字体/字号/颜色/对齐方式/背景透明度（计划 §13，用户确认）

### 结论 / 决策

- 用户要求在既有歌词样式基础上继续做「歌词面板样式自定义：字体、字号、颜色、对齐方式和背景透明度」。在保留既有字号 3 档 / 歌词颜色 10 档 / 高亮颜色 10 档 / 逐字渐变开关 / 恢复默认的前提下，`MusicLyricsStyle` 新增 **字体 `MusicLyricFontFamily{system,serif,mono}`**、**对齐方式 `MusicLyricAlignment{left,center,right}`**、**背景透明度 `double backgroundTransparency`（0..1，默认 0）**，沿用 `state:lyrics_style` 持久化，旧记录缺键回退 `system/center/0.0`。
- **字体与回退**：`system → null`（系统默认）、`serif → Home Serif`（内置 Noto Serif SC 子集）、`mono → Home Mono`（内置 Roboto Mono）；新增 `musicLyricFontFamilyFallback` / `musicLyricFontFamilyName(..., traditional:)` 与 `kMusicLyricSerifFallback` / `kMusicLyricSerifTraditionalFallback` / `kMusicLyricMonoFallback`。繁体中文下不使用简体子集 `Home Serif`，改用系统繁体衬线回退（`Noto Serif CJK TC` 等），与首页 `homeSerifStyle` 策略一致，避免 GB2312 外繁体/生僻字在同句落回无衬线造成混排；`Home Mono` 中文走系统回退（等宽效果主要体现在拉丁/数字）。
- **对齐与整行渐变**：所有歌词行（同步/非同步/活动/逐词 `Text.rich`/整行渐变）统一应用 `textAlign`；`Text.rich` 外层对齐 + 逐词 `TextScaler.noScaling` 保持。整行渐变 `ShaderMask` 外包 `Align` 收缩到文字实际宽度后再按左/中/右定位，修复左/右对齐短句渐变仍按整行宽度推进导致过早填满的问题（多行仍按可用宽度换行并在段内对齐）。
- **背景透明度**：样式面板新增 0–100% 滑杆（10 档）+ 百分比读数；调节深色遮罩梯度 alpha = 默认 `0.28/0.30/0.78` × `(1 - transparency)`，100% 时不渲染 `music-now-playing-scrim`；墨水屏无背景/遮罩不受影响；提示文案说明「调高后歌词背后的遮罩更透明，背景图更清晰」。`normalizeMusicLyricBackgroundTransparency` 对 NaN/Infinity/越界做规范化，供 `fromMap/copyWith/toMap` 共用。
- **可访问性与布局**：滑杆 `label` 绑定「背景透明度」语义名、`semanticFormatterCallback` 输出百分比，`showValueIndicator: never` 避免拖动弹出文字气泡（旁侧已有实时百分比）；读数 `Text` 使用 `ConstrainedBox(minWidth: 44)` + `maxLines: 1` + `softWrap: false` + `tabularFigures` + `ExcludeSemantics`，修复 textScale 2.0 下 100% 换行/溢出与语义树重复读数。字体/对齐 chip 带对应语义标签；面板内 `_apply` 对相同样式 no-op，重复点击不重复写盘。
- **桌面歌词联动**：`buildDesktopLyricsStyle` 仍只携带颜色/字号/逐字渐变；`MusicDesktopLyricsController` 记录最近成功 `show` 的原生样式载荷 `_shownStyle`，新增样式变化比较（`mapEquals`），仅字体/对齐/背景透明度变化时跳过无意义 `show` 重发，原生关心的颜色/字号/渐变变化仍即时重现。
- **l10n**：新增 10 个三语 key（`musicNowPlayingStyleFont`、`FontSystem/FontSerif/FontMono`、`Align`、`AlignLeft/AlignCenter/AlignRight`、`Background`、`BackgroundHint`），三份 ARB 各 **181 message keys**（`app_localizations.dart` 同步 getter 与三语 map）。

### 完成

1. 模型/持久化：`lib/services/music_appearance.dart`（新枚举、字体回退常量/函数、透明度规范化、字段/`copyWith/toMap/fromMap/==/hashCode/toString`）；沿用 `state:lyrics_style` 无新存储键。
2. UI/渲染：`lib/pages/music_now_playing_page.dart`（样式面板字体/对齐/背景透明度滑杆与读数；全分支字体族+回退+对齐；整行渐变 `Align`；遮罩透明度；`_apply` no-op；语义/大字号防换行）。
3. 桌面歌词：`lib/services/music_desktop_lyrics.dart`（仅应用内字段变化跳过 `show`，`_shownStyle`）。
4. l10n：三份 ARB + `lib/l10n/app_localizations.dart`（+10 key，共 181）。
5. 测试：`music_appearance_test` 69→**73**、`music_now_playing_page_test` 78→**90**、`music_desktop_lyrics_test` 52→**53**；合计 **28 文件 1002 项全过**；CI 仍 28 文件。新增覆盖：字体回退/繁体回退、透明度规范化、非同步歌词字体/对齐、copyWith 保留新字段、整行渐变几何对齐、滑杆语义/读数不重复、320dp+textScale2.0 单行读数、no-op 不重复写盘、真实 `MusicLibraryStore` 新字段 Hive 往返、桌面歌词仅应用内字段变化不重发。
6. 文档：`../后续功能详细计划-2026-12-22.md` §13 与状态表/交付；新 `../交接文档-2026-12-23-歌词面板样式.md`；`D:/flutter-install/verify/RUNBOOK.md` §19；契约 `D:/flutter-install/verify/lyrics-style-contract.md`。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动 Dart 文件 `dart format --set-exit-if-changed` 0 changed；`git diff --check` 干净；全量 **28 文件 1002 项全过**。
- APK（`D:/flutter-install/apk/`）：
  - 普通包 `novel-sound-music-debug-arm64-1.0.207-lyricstyle-20261223.apk`（109,288,843 B，sha1 `9586c00646a84ed92b0628fb5d0e246c17dfc240`，`com.fqapp.fqapp` / 什锦铺）。
  - 共存包 `novel-sound-music-coexist-debug-arm64-1.0.207-lyricstyle-20261223.apk`（109,288,843 B，sha1 `e6dcecd08c3b56c68392e37617b7b12cc0b2ec72`，`com.fqapp.fqapp.mod` / 什锦铺·改，`FQAPP_COEXIST=true`）。
- 模拟器 `music_verify2`（证据 `D:/flutter-install/verify/{shots,dumps}/ly_*`）：
  - 最终包 `install -r` 保留 13 曲/4 lrc/1 背景；样式面板顶部可见「字体（跟随系统/衬线/等宽）」「字号」「对齐方式（左对齐/居中/右对齐）」「背景透明度 0–100% + 提示」，滚动可见既有颜色/逐字渐变/恢复默认；320dp/矮屏/2.0 缩放由 widget 测试覆盖。
  - 视觉：衬线→等宽文字区域像素变化 4.82%；居中→左对齐 6.99% 且所有行起于左边距，右对齐行贴右边距，恢复居中；背景透明度 0/50/100% 左侧背景带均 RGB `[50.2,86.6,56.0]`→`[64.8,110.8,70.8]`→`[79.4,134.9,85.6]`，恢复 0% 回到基线；整行渐变宽度/对齐由新增 widget 几何测试验证。
  - 持久化：衬线/等宽 + 左对齐 + 50% 关闭面板重开保持，`force-stop` 冷启动后最终包仍保持（`ly_15_cold_*`、`ly_33_final_*`）；恢复默认后滑杆 0%、字体跟随系统、居中、页面背景回到基线。
  - 语义：最终包 uiautomator 中滑杆为单一 `SeekBar`，`desc='50%, 背景透明度'`（0% 为 `0%, 背景透明度`），读数不再作为独立语义节点重复播报。
  - 共存 / 日志：最终共存包安装启动正常（mod 首页/音乐空曲库），标准包数据仍完整（3 首测试/`lyrics demo track`、4 lrc、1 bg）；最终 logcat 6461 行 0 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled，app.log 833 行 `[E]` 0/Exception 0。
- 独立审查（2 个只读代理）已修：繁体/生僻字衬线回退策略；`copyWith/toMap` 透明度规范化；大字号读数换行；滑杆可访问名称与重复读数；测试缺口补齐；另修复整行渐变异字宽度与桌面歌词无意义重发 `show`。

### 遗留 / 注意

- 新字体/对齐/背景透明度只作用于应用内全屏歌词面板；桌面歌词原生悬浮窗继续使用颜色/字号/逐字渐变映射（新增字段变化不会重发 show）。
- `Home Serif` 仅 GB2312 简体子集，繁体中文自动改用系统繁体衬线回退；`Home Mono` 仅拉丁/标点等宽，中文按系统回退；widget 测试验证回退配置，最终包在模拟器验证了简体衬线/等宽字体视觉效果，繁体/少见字体的系统字体可用性与真机观感待真机确认。
- 字号仍为既有小/标准/大 3 档，颜色仍为既有基础/高亮各 10 档（含跟随主题）；未做连续字号、自定义取色器、每曲独立样式；背景透明度控制的是歌词背后深色遮罩（100% 无遮罩，亮背景可读性取决于所选颜色）。
- 未做桌面歌词字体/对齐/背景透明度原生渲染与锁屏面板；模拟器无音频输出，不影响本功能。

---

## 2026-12-23（中午）多彩频谱：5 形态 + 5 配色（计划 §12，用户确认）

### 结论 / 决策

- 用户确认将频谱升级为千千静听/QQ 音乐风格：**5 种形态**（霓虹柱状 `neonBars` / 经典镜像 `classicMirror` / 圆点矩阵 `dotMatrix` / 流光曲线 `flowWave` / 环形极光 `radialAurora`）× **5 种配色**（跟随主题 `theme` / 霓虹 `neon` / 彩虹 `rainbow` / 极光 `aurora` / 封面取色 `cover`）；应用于均衡器面板与全屏播放页，迷你播放条保持低透明度（0.20）但跟随形态/配色；样式持久化、墨水屏黑白降级；复用现有 `MusicSpectrum` 32 频段与 `RECORD_AUDIO`/`Visualizer` 权限，不改原生采集。
- **样式与持久化（S1）**：新 `lib/services/music_spectrum_style.dart`：`SpectrumForm`/`SpectrumColorMode`/`MusicSpectrumStyle`（默认 `neonBars`+`neon`；`copyWith/toMap/fromMap` 容错/`==`）；`extractSpectrumCoverColors(rgba,{width,height,maxColors})`（alpha≥128、过暗/过灰过滤、4bit 桶权重=饱和度×亮度、Int64 累加、贪心 64 RGB 距离去重、确定性）；`loadSpectrumCoverPalette(path)`（`dart:ui` `targetWidth:32` 解码 + `rawStraightRgba` 直通 RGBA、按路径缓存含失败 []、并发去重、`_cacheEpoch` 防 clear 竞态、返回不可变、永不抛）。`MusicLibraryStore` 新增同箱 `state:spectrum_style`（`spectrumStyleConfig/saveSpectrumStyleConfig`）；`MusicAppearanceStore` 新增 `spectrumStyle` notifier/`initialSpectrumStyle`/`setSpectrumStyle`（先通知后持久化吞错、dispose 后 no-op），`load()` 读取并把该 key 纳入「三配置均 null 且库未就绪不锁定」判定，`dispose` 释放。
- **绘制器（S1）**：新 `lib/widgets/spectrum_visualizer.dart`：`resolveSpectrumColors(mode, HomePalette, {coverColors,count})`（eink 全黑；theme=accentFill；neon 青紫粉、aurora 绿青蓝紫 4 停靠点插值；rainbow HSV 色轮 `i/count*330`；cover 封面色插值/空回退 neon）；`SpectrumVisualizerPainter(form,bars,colors,opacity,baselineColor)` 5 形态与 `shouldRepaint`。**关键稳定性修复**：初版 flowWave 使用「`MaskFilter.blur` + 渐变 Shader 同 Paint」在 headless 模拟器 SwiftShader 下反复触发宿主 qemu `SIGSEGV (exit 139)`（3 次复现，约 40–70s 或横滑后）；修复为去掉 blur 后仍在横滑后复现，最终**完全移除所有 `Shader`（Linear/Sweep/RadialGradient）与 `MaskFilter.blur`**，5 形态全部改为纯色圆角矩形/圆点/分段贝塞尔路径/圆弧/放射线绘制（辉光用半透明叠层、flowWave 填充用 clipPath+频段彩条、描边用 32 段纯色二次曲线、radial 内环 32 段纯色圆弧对齐柱子），最终包连续运行 ~17.5 分钟（含 flowWave≥75s+横滑、环形极光等）零崩溃、零新增异常；同时消除每帧 32+ Shader/blur 分配，性能更好。eink 全黑调色板下提亮幅度压低保持灰度可读。测试 43 项（模型、取色边界/8.5M 像素不溢出、PNG 缩放/并发/清缓存竞态、配色、5 形态像素级断言：eink 灰度、opacity alpha、radial 重心/四向色对齐、classic 上下对称、flowWave 基线、shouldRepaint）。
- **均衡器面板（S2）**：`MusicEqualizerSheet` 可选 `appearance`/`player`（曲库页传入共享 `_appearance`/`_player`）；`_SpectrumSection` 用 `ValueListenableBuilder<MusicSpectrumStyle>` + 新绘制器；画布容器内 `ClipRRect(10)` 裁剪 glow 防溢出；封面取色按 `player.current?.coverPath` 异步加载（generation/mounted 守卫，空/失败回退空列表→neon）；频谱激活时画布下显示「形态」5 chips（`music-spectrum-form-${form.name}`）与「配色」5 chips（`music-spectrum-color-${mode.name}`），点击即时更新/持久化（相同项不重复写盘）；无外观注入时本地 notifier 不落盘；墨水屏仍不渲染区块。
- **全屏播放页（S2）**：启用预留 `spectrum` 参数（默认 `MusicSpectrum.instance`、`didUpdateWidget` 处理更换）；`_appearance.spectrumStyle` 监听随样式刷新；封面取色异步加载；在背景/scrim 之上、SafeArea 内容之下渲染 `music-now-playing-spectrum` 环境频谱层（仅 `!eink && active && bars 非空`，opacity 0.32，`IgnorePointer`/`RepaintBoundary`，不拦截交互/不改既有布局 keys）。
- **迷你播放条（S2）**：`MusicLibraryPage` 维护封面色（随 player.coverPath 变化异步加载、generation/mounted 守卫）；`_MusicPlayerBar` 频谱层改新绘制器（样式 ValueListenable + spectrum.state，opacity 0.20，保留 key `music-player-spectrum`/ClipRect/RepaintBoundary/IgnorePointer，eink 隐藏，不拦截点击）。
- **l10n/CI**：新增 12 个三语 key（`musicSpectrumFormLabel` + 5 形态 + `musicSpectrumColorLabel` + 5 配色），三份 ARB 各 **171 message keys**；CI 27→28（加 `test/music_spectrum_style_test.dart`）。
- **独立审查（2 个只读代理：core / UI）修复**：radial 内环 SweepGradient 90° 错位（改为同源 count 色 + `GradientRotation(-π/2)`，最终纯色圆弧同序）；`extractSpectrumCoverColors` Int32 累加溢出→Int64List；`rawRgba` 预乘→`rawStraightRgba`；封面缓存 clear 在途竞态→epoch + pending identity；性能优化（classic 暗段只画未亮段并合批 Path、dot blur 移出循环/最终移除）；eink/opacity/几何/缩放/并发测试加强；EQ 画布 `ClipRRect` 裁剪；ChoiceChip 重复点击不写盘；`didUpdateWidget` 换 appearance/320dp 滚动点击测试；合并共享外观加载/冷启重试已有修复。

### 完成

1. 服务/绘制器：新 `lib/services/music_spectrum_style.dart`、`lib/widgets/spectrum_visualizer.dart`；`lib/services/music_appearance.dart`（spectrumStyle）、`lib/services/music_library_store.dart`（state:spectrum_style）。
2. UI：`lib/pages/music_equalizer_sheet.dart`（选择器/新画布/封面取色/ClipRRect）、`lib/pages/music_library_page.dart`（传入 appearance/player、封面取色、迷你条新绘制器）、`lib/pages/music_now_playing_page.dart`（环境频谱层/样式监听/封面取色）。
3. l10n：三份 ARB + `app_localizations.dart`（+12 key，共 171 message keys）。
4. 测试：新 `test/music_spectrum_style_test.dart`（**43**）；`music_appearance_test` 61→**69**、`music_library_store_test` 99→**101**、`music_lyrics_store_test` 桩；`music_equalizer_sheet_test` 49→**54**、`music_library_page_test` 46→**48**、`music_now_playing_page_test` 75→**78**；合并 **28 文件 985 项全过**。
5. 文档：`../后续功能详细计划-2026-12-22.md` §12 与执行状态/交付；新 `../交接文档-2026-12-23-多彩频谱.md`；`D:/flutter-install/verify/RUNBOOK.md` §18。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动/新增 Dart 文件 `dart format` 0 changed、新文件 LF、`git diff --check` 干净；全量 **28 测试文件 985 项全过**。
- APK（`D:/flutter-install/apk/`）：
  - 最终修复包 `spectrumstyle2`（纯色绘制器版）：普通 `novel-sound-music-debug-arm64-1.0.207-spectrumstyle2-20261223.apk`（109,287,391 B，sha1 `c28cf2da8e169565dc0dc4b42ac3c2603332da4c`，`com.fqapp.fqapp`/什锦铺）；共存 `novel-sound-music-coexist-debug-arm64-1.0.207-spectrumstyle2-20261223.apk`（109,287,395 B，sha1 `d7e209770b91ccf6ff3299ca88b662047b07aeb1`，`com.fqapp.fqapp.mod`/什锦铺·改，`FQAPP_COEXIST=true`）。
  - 历史对照（保留）：`spectrumstyle-20261223` 普通 109,311,463 B `2fb33180…`、共存 109,312,431 B `6c10e782…`；首版 `spectrumstyle2`（blur 后去 blur 版）`dab15356…`/`96aaedd8…`（均有模拟器崩溃风险，弃用）。
- 模拟器首轮/前两版（`ss_*`/`ss2_*`）：默认多样配色/形态渲染正常，但 flowWave（blur+shader 版）多次导致宿主 qemu SIGSEGV（exit 139）；定位 flowWave 相关后，最终版彻底移除 Shader/MaskFilter 稳定。
- 模拟器最终修复包定向复验（`ss3_*`，11:52–12:09，8/8 PASS）：安装保留 13 曲/4 lrc/1 背景/1 封面；EQ 面板默认多彩（6 色相族、帧间变化 3.6–8.7%），两行 5 形态/5 配色 chips；5 形态像素验证（霓虹柱状/经典镜像上下对称/圆点矩阵/流光曲线≥75s 含横滑稳定/环形极光环+放射柱 16s+）；5 配色像素差异（跟随主题单一红橙 1 族、霓虹 6 族青紫粉、彩虹 11 族 0–330°、极光 4 族绿青蓝紫、封面取色：无封面回退霓虹 / `测试歌曲A` 封面取金橙 30–60° 1 族）；持久化（环形极光+彩虹关面板重开、冷启仍保留，Hive `state:spectrum_style`）；全屏页环境频谱（环形彩虹环/霓虹柱状同步，on/off 底部 diff 24.6%，不拦截返回/播放/样式/桌面歌词按钮）；迷你条半透明多彩（on/off diff 6.9%，不拦截）；回归（逐字卡拉OK、桌面歌词悬浮窗、EQ 摇滚/重置、歌单 1/1/0、TAB 顺序、切歌 session 重建）；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled（系统 MediaControlProfile 2 条 W 非 app）、app.log `[E]` 0、Native Heap 18,676–18,728 KB、TOTAL PSS 798–806 MB；共存 `.mod` 安装两包并存/冷启首页+音乐页空曲库/force-stop 后普通包数据完好；连续运行 ~17.5 分钟零崩溃。无新增功能性 bug。

### 遗留 / 注意

- 绘制器最终为纯色分段/圆弧/矩形实现（为规避 SwiftShader 崩溃与降低分配）：无模糊辉光/平滑渐变，视觉为多层半透明叠加与频段纯色渐变；如未来真机验证可恢复渐变 shader（需真机/其他渲染后端验证，不建议在 emulator SwiftShader 上使用）。
- 模拟器无音频输出，频谱形状数据有限；5 形态 × 5 配色未做 25 组全交叉（覆盖 5 形态×霓虹、霓虹柱状×5 配色、环形×彩虹、封面×有封面曲目、全屏/迷你条 2 组同步）；eink 黑白为 widget 像素测试覆盖（设备未实测）；封面取色对低饱和封面可能提取为空→回退霓虹。
- 形态/配色 chips 横向滚动（390dp 下形态第 5 个需横滑）；封面解码/提取为本地异步（≤32px），不联网。

---

## 2026-12-23 逐字卡拉 OK 时间标签 + 桌面歌词（候选功能，计划 §11）

### 结论 / 决策

- 用户选定先做两项候选功能：**K（逐字卡拉 OK 时间标签）** 与 **D（Android 系统悬浮桌面歌词）**；均按契约 `D:/flutter-install/verify/karaoke-desktop-lyrics-contract.md` 完成，并更新计划 §11/状态表/交付摘要。
- **K1 增强 LRC 逐字解析**：`lib/services/music_lyrics.dart` 新增 `LrcWord`、扩展 `LrcLine`（`words`/`wordEnd`/`hasWordTimings`/相等性/toString）；内联 `<mm:ss.xx>` / `<mm:ss:xx>` / `<mm:ss.xxx>` / `<m:ss>` 解析为逐词时间：词/行/wordEnd 统一应用 `[offset:]`，`words` 拼接严格等于 `text`（首词去前导、末词去尾随、内部空白保留）、空白块并入前词、连续空标签后者生效、尾标签作 `wordEnd`、多行时间展开共享不可变 `words`/`wordEnd`、空/仅标签行保留占位；无标签行保持旧行为（纯文本 `synced=false`、稳定排序、旧测试全兼容）。新增 fixture `test/fixtures/music/lyrics/karaoke.lrc`（中文逐字/英文按词/尾标签/offset/多行/空白/无标签）。
- **K2 高频位置 ticker**：`MusicPlayer.positionTick`（`ValueNotifier<Duration>`）在每个原生 position 事件（约 200ms）立即更新，不改变既有 1s `notifyListeners` 节流；`restore`/`_load`/`seek`（含无 player）/`stop`/`_haltPlayer`/`_releasePlayer`/队列清空/完成回零等位置变化处同步；4 个 `implements MusicPlayer` 测试 fake 补 `positionTick`。`lib/services/music_appearance.dart` 新增 `karaokeLineEnd`（`lineEnd > lineStart` → `trackDuration > lineStart` → `lineStart + max(1200ms, chars*220ms)`）、`karaokeRangeProgress`（微秒精度、clamp 0..1、`end<=start` 语义）与 `MusicAppearanceStore.instance` 共享实例。
- **K UI**：`lib/pages/music_now_playing_page.dart` 活动同步行 `AnimatedBuilder` 改监听 `player.positionTick`；活动行且 `!eink && karaokeGradient && line.words.isNotEmpty` 按词渲染：每词 `start=word.timestamp`、`end=下一词/line.wordEnd/karaokeLineEnd`，`progress<=0` 基础色、`>=1` 高亮色、中间 `ShaderMask(BlendMode.srcIn)` 左→右渐变；每词 `Text` 显式 `textScaler: TextScaler.noScaling`（修复 `WidgetSpan` 二次缩放），`Text.rich` + baseline `WidgetSpan` 正常换行居中（不再 `FittedBox` 整行缩小），外层 key `music-now-playing-gradient-$index`、每词 key `music-now-playing-word-$index-$wi`、渐变 key `music-now-playing-word-gradient-$index-$wi`；无词行/渐变关/墨水屏走既有整行逻辑。
- **D1 原生悬浮歌词**：新 `android/app/src/main/kotlin/com/fqapp/fqapp/MusicDesktopLyricsPlugin.kt`（插件 + `OverlayLyricsView` + 缓存 `OverlayPlan`）；MethodChannel `fqapp/music_desktop_lyrics`：`isSupported`/`hasPermission`/`requestPermission`（`ACTION_MANAGE_OVERLAY_PERMISSION` + package Uri + NEW_TASK）/`show`/`update`/`hide`/`isShowing`；EventChannel `fqapp/music_desktop_lyrics/events` 发 `{type:"closed"}`；`TYPE_APPLICATION_OVERLAY`（API<26 `TYPE_PHONE`）`FLAG_NOT_FOCUSABLE|FLAG_LAYOUT_IN_SCREEN`；自绘半透明圆角面板：当前行大字（自动缩字）+下一行小字、按 `words[].startMs/endMs` 逐词 `clipRect` 高亮/无词整行进度/`karaokeGradient=false` 整行高亮、fallback 标题/副标题、文字阴影、`basePosition + elapsedRealtime` 按帧平滑（30fps 缓存计划）、**独立右侧 40dp 关闭列**（文本裁在内容区、× 热区只在关闭列，不再与歌词重叠）、`OverlaySafeArea`（API30+ `maximumWindowMetrics` + systemBars/displayCutout insets；低版本 displayMetrics + status/nav 资源）clamp 初始/拖动/旋转、失效 view 重建与权限收回清理、`fontSize` clamp 8–48、面板高 ≤ 安全高 60%、未拖动非关闭才 `performClick`、`contentDescription` 随当前行、全路径 try/catch 日志 Tag `MusicDesktopLyrics`；`MainActivity` 注册一行；Manifest 新增 `SYSTEM_ALERT_WINDOW`（带注释）、README 隐私第 5 条。
- **D2 Dart 控制**：新 `lib/services/music_desktop_lyrics.dart`：`MusicDesktopLyrics` 抽象接口 + `MusicDesktopLyricsOutcome{enabled,disabled,permissionRequired,permissionDenied,unsupported,failed}` + `MusicDesktopLyricsController`（`instance` 共享单例；`enabled` notifier；**单 Future 链串行队列**串行化 `toggle`/`enableAfterPermission`/`disable`/`attach` 监听回调/`_activate`/`_syncTrack`；show 返回后复核 disposed/无当前曲目/切歌，stale 不误 hide 新窗口、dispose 强制最终 hide；`attach` 先查支持再订阅事件避免缺插件异常；恢复持久化开启并检查权限；`closed` 事件回写关闭；曲目/歌词/样式/播放变化驱动 `show`/`update`/`hide`；payload 纯函数 `buildDesktopLyricsPayload/buildDesktopLyricsStyle/buildDesktopLyricsUpdate` 与颜色/字号映射（auto/白/粉/红/橙/黄/绿/青/蓝/紫与全屏页一致，字号 17/20/24））；`MusicLibraryStore` 新增同箱 `state:desktop_lyrics`（`desktopLyricsConfig/saveDesktopLyricsConfig` 容错/`_serialize`/不 bump changes/schema 不变）。
- **D UI**：`MusicLibraryPage` 可选 `desktopLyrics`；生产默认单例（默认 player/store/lyricsStore/appearance 相同）走 `useShared`：共享 `MusicLyricsStore.instance`、`MusicAppearanceStore.instance`（**并在 `.load()` 未就绪时随 `_reload` warmUp 后重试**）、`MusicDesktopLyricsController.instance`；非共享自建 controller 并 `attach`，仅 owned 时 dispose；`NowPlayingPage` 顶栏背景按钮左侧新增 `music-now-playing-desktop-lyrics`（`LucideIcons.captions`，`ValueListenableBuilder` 驱动 on 高亮，`MergeSemantics`+`Semantics(button/toggled/label)`），按 outcome 显示 6 种 l10n 反馈；页面混入 `WidgetsBindingObserver`，`permissionRequired` 后 `resumed` 自动 `enableAfterPermission` 并反馈（成功/拒绝/不支持/失败），await 后 `mounted && identical` 守卫、换 controller 复位。
- **l10n**：新增 7 个三语 key（`musicDesktopLyricsTitle/Enabled/Disabled/PermissionNeeded/PermissionDenied/Unsupported/Failed`），三份 ARB 各 **159 message keys**。
- **独立审查（3 个只读代理：原生 / Dart 解析与控制 / UI 契约）修复**：`MusicAppearanceStore.instance` 从未 `load()`（生产共享路径持久化样式/背景重启丢失）→ 共享路径 `load()` + `_reload` warmUp 后重试；控制器并发/代际误隐藏幽灵窗 → 单 Future 链串行队列 + show 后复核 + dispose 无条件 hide（+8 项 showGate 竞态测试）；`WidgetSpan` 内 Text 二次缩放 → `TextScaler.noScaling`；整行 `FittedBox` 不换行/行高跳变 → 直接 `Text.rich` 换行居中；`useShared` 补 `widget.lyricsStore == null`；原生 × 热区压字/误关闭、无安全区 clamp、失效 view 复用/权限收回清理、拉丁字距基础/高亮两层坐标、逐帧重建排版、字号上限、performClick/无障碍、clamp try/catch；补 `karaokeLineEnd/karaokeRangeProgress` 直接测试 12 项、解析边界 5 项、`useShared` 回归测试。

### 完成

1. 服务：`lib/services/music_lyrics.dart`（LrcWord/words/wordEnd）；`music_player.dart`（positionTick）；`music_appearance.dart`（karaokeLineEnd/karaokeRangeProgress/instance）；`music_desktop_lyrics.dart`（新）；`music_library_store.dart`（state:desktop_lyrics）。
2. 原生/权限：新 `MusicDesktopLyricsPlugin.kt`；`MainActivity.kt` 注册；`AndroidManifest.xml` +`SYSTEM_ALERT_WINDOW`；`README.md` 隐私第 5 条。
3. UI：`lib/pages/music_now_playing_page.dart`（逐词渲染/ticker/桌面歌词按钮+生命周期）；`lib/pages/music_library_page.dart`（controller 共享/自建/attach/透传、shared 外观加载与 warmUp 重试）。
4. l10n：三份 ARB + `app_localizations.dart`（+7 key，共 159 message keys）。
5. 测试：新 `music_desktop_lyrics_test.dart`（**52**）、`test/fixtures/music/lyrics/karaoke.lrc`；`music_lyrics_test` 48→**53**；`music_player_test` 16→**19**；`music_now_playing_page_test` 66→**75**（另 4 测试文件 fake 补 `positionTick`）；`music_appearance_test` 49→**61**；`music_library_store_test` 97→**99**；`music_library_page_test` 44→**46**；`music_lyrics_store_test` 桩补 `desktopLyricsConfig`；CI 清单 26→**27**。
6. 文档：`../后续功能详细计划-2026-12-22.md` §11 与执行状态/交付；新 `../交接文档-2026-12-23-卡拉OK与桌面歌词.md`；`D:/flutter-install/verify/RUNBOOK.md` §17。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动/新增 Dart 文件 `dart format --output=none --set-exit-if-changed` **0 changed**；`git diff --check` 干净；新文件 LF。
- 合并 **27 个测试文件 922 项全过**（`music_desktop_lyrics_test` 52、`music_now_playing_page_test` 75、`music_library_page_test` 46、`music_appearance_test` 61、`music_lyrics_test` 53、`music_player_test` 19、`music_library_store_test` 99 等）；Android `:app:compileDebugKotlin` BUILD SUCCESSFUL。
- APK（`D:/flutter-install/apk/`）：
  - 首轮验证包 `karaoke-20261223`：普通 109,244,675 B sha1 `769a3df75cdbfe46c0367de56806a80a996a052b`；共存 109,247,275 B sha1 `6e2d893f988d00059b1b41ca697daf35211a41bf`。
  - 最终修复包 `karaoke2-20261223`：普通 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-karaoke2-20261223.apk`（109,229,955 B，sha1 `f5c17697fca7c96486a1ab95d98a19fab70afefc`，`com.fqapp.fqapp`/什锦铺）；共存 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-karaoke2-20261223.apk`（109,229,955 B，sha1 `04b6c658e2d3ab1c4b75686edaa86cab8f02db37`，`com.fqapp.fqapp.mod`/什锦铺·改，`FQAPP_COEXIST=true` 构建）。
- 模拟器首轮（`karaoke-20261223`，`kd_*` 证据）：逐字全屏页 5 行新歌词正常；像素探针 0.72/0.81/0.96/1.23/1.40/1.53/1.73s 中文按词边界推进（OK 分割点匹配）；英文 2.49/2.82/3.33s 按词；末行 1.7/7.0/7.4/7.7s 逐字；无标签行 6.50/6.55s 整行左粉右黄；渐变关整行纯粉；权限流程：按钮→系统「Display over other apps」→ BACK 拒绝提示「未获得悬浮窗权限，桌面歌词未开启」、无悬浮窗、按钮 off；再次进入设置开启→返回自动续开「桌面歌词已开启」+ `TYPE_APPLICATION_OVERLAY` 出现；HOME 跨应用逐帧像素证实逐字/整行进度实时推进；拖动 `[42,315]→[443,666]→[45,238]`；样式联动（白/青/大）生效；× 关闭→overlay 移除+按钮 off+持久化 false；重开恢复上次位置；`force-stop` 冷启→附着后打开音乐 tab 自动恢复 overlay（`lines=5 positionMs=628`）；无歌词 `large 60m` fallback「large 60m」不崩；回归/日志无异常（`kd_logcat_full.txt`/`kd_applog.txt`）。发现：冷启后样式面板回默认（初始包未含共享外观加载与就绪重试）；6.29s 处 ticker 有 ~0.3s 滞后（调试模拟器卡顿观察）。
- 模拟器二轮（`karaoke2` 修复包，`kd2_*` 证据）：安装保留 13 曲/4 lrc/1 背景；强杀冷启后歌词样式面板保持持久化「标准/绿色/青色/逐字渐变开」；开启桌面歌词→HOME 显示悬浮窗（持久化绿/青样式、`large 60m`+本地音乐 fallback、× 位于独立右列不压字），窗口 `TYPE_APPLICATION_OVERLAY` `appop=SYSTEM_ALERT_WINDOW`；拖到左上角被 clamp 至 `(0,128)`（状态栏安全区内）；切逐字曲 `lyrics demo track` 悬浮窗 `lines=5` 显示逐词高亮（截屏 `kd2_ov_k1.png`）；点 × → 窗口移除、按钮 `checked=false`、日志 `native close`；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled、app.log `[E]` 0；共存 `karaoke2` 安装 `.mod`/什锦铺·改、两包并存（冷启共存包出现既有共存环境启动加载慢/超时，普通包数据 4 lrc/1 背景完好）。无新增功能性 bug。

### 遗留 / 注意

- 桌面歌词仅 Android（系统悬浮窗 `SYSTEM_ALERT_WINDOW` 特殊权限，需用户主动开启并在系统设置授权）；iOS/桌面/iPad 不显示该功能（`isSupported=false` 安全降级）；OEM（MIUI/HyperOS/ColorOS 等）可能有独立悬浮窗开关或受限设置，权限页跳转失败/无法授权时安全返回 failed，未在真机验证。
- 锁屏/系统敏感界面下 `TYPE_APPLICATION_OVERLAY` 可能被系统隐藏（平台行为）；息屏深睡依赖 Dart 每秒 update 对齐；悬浮窗随应用进程结束消失（前台服务保活期间跨应用显示）。
- 无原生 Kotlin 单测（悬浮窗与 Canvas 绘制靠编译 + 模拟器实测）；渐细 `FittedBox` 已移除，极长无空格词由内部 Text 换行；桌面歌词 `contentDescription` 仅作基础无障碍，未实现 ExploreByTouchHelper。
- 逐字渐变更新节拍约 200ms（原生 position 事件），调试模拟器偶有 ~0.3s 卡顿观察；旧 `MusicLyricsSheet` 仍不渲染逐字（全屏播放页与桌面歌词支持）。
- 共存包冷启动偶发启动超时/加载慢为既有共存环境问题（后端端口 18921 占用回退 18922），非本轮改动引入。

---

## 2026-12-22（夜·改进）音乐体验 5 项：全屏播放页/背景 + 控制栏沉底与播放条频谱 + TAB 调序 + 频谱保持 + 歌词样式

### 结论 / 决策

- 用户对本地音乐模块提出 5 项改进，全部纳入 `../后续功能详细计划-2026-12-22.md` §10 并完成：**I1** 点播放条打开全屏播放页（背景图/歌词/控制/空态大号导入）；**I2** dock 自动隐藏时控制栏自动沉底（保留系统安全区）+ 播放条半透明频谱；**I3** TAB 顺序改为 `首页 / 短剧 / 书架 / 音乐 / 我的`（无短剧时 `首页 / 书架 / 音乐 / 我的`；逻辑索引 Music=3、Mine=4）；**I4** 关闭均衡器面板后频谱保持并继续显示在播放条，重开面板仍 on+画布；**I5** 歌词自定义（字号 3 档、基础/高亮各 10 色、当前行从左到右逐字渐变）。
- **隐私/权限**：不改 `AndroidManifest.xml`、不新增权限；自定义背景复用系统选图（原生 `DocumentPickerBridge.buildImagePickerIntents()` → Android Photo Picker/DocumentsUI），仅读取图片字节（≤ 8 MiB）写入应用私有目录 `music/backgrounds/bg_<micros>_<rand>.<ext>`；频谱开关不持久化，App 切后台（`paused/hidden/detached`）立即 `stop()`（`MusicLibraryPage` 与独立挂载的 `_SpectrumSection` 双重保险）；墨水屏隐藏背景图/背景按钮、不启用渐变与自定义色。
- **内置背景**：3 张原创抽象渐变星空图 `assets/music/backgrounds/{aurora,dusk,ocean}.jpg`（PIL 程序生成，约 55–60 KB/张，无第三方版权）；`pubspec.yaml` 注册 `assets/music/backgrounds/`。
- **`lib/services/music_appearance.dart`**（新，440 行）：`MusicLyricFontSize`/`MusicLyricColor`/`MusicLyricsStyle`（容错 `fromMap`/`toMap`/`copyWith`/相等性）、`MusicBackgroundKind`/`MusicBackground`（`presetIds=[aurora,dusk,ocean]`、默认 aurora，非法/缺失值回退）、`karaokeLineProgress`（毫秒整数、`lineEnd`/`trackDuration`/`charCount` 回退、clamp 0..1）、`MusicAppearanceStore`（`lyricsStyle/background` ValueNotifier、`load` 幂等且 store 未就绪不锁死可重试、`set*` 先更新 notifier 再持久化并吞错、dispose 后写操作为 no-op、dispose 幂等、`importCustomBackground` 扩展名白名单 `jpg/jpeg/png/webp/gif/bmp` 缺失/未知时按魔数嗅探 JPEG/PNG/WebP/GIF/BMP、切换背景后 fire-and-forget 清理旧自定义图）。
- **`lib/services/music_library_store.dart`**：同箱新增 `state:lyrics_style`、`state:player_background`（`lyricsStyleConfig/saveLyricsStyleConfig/playerBackgroundConfig/savePlayerBackgroundConfig`，容错读取+独立副本+`_serialize`、不 bump `changes`、不触碰 schema）；`saveBackgroundImage`（校验扩展名/1..8MiB、`_serialize` 串行、写 `music/backgrounds/bg_*`、失败 best-effort 删除半成品后抛出）；`deleteBackgroundImage`（仅允许 `music/backgrounds/bg_*` 内文件，永不抛）。
- **选图**：`lib/services/music_picker.dart` 新增 `kMaxMusicImageBytes=8MiB`、`MusicImagePick`、`MusicImagePicker`（`AndroidMusicImagePicker` 通道 `fqapp/music_library` 方法 `pickImage`；`FileSelectorMusicImagePicker` 桌面/iOS 用 `file_selector` `jpg/jpeg/png/webp`），不改既有 `MusicPicker` 抽象类；`MusicPickerPlugin.kt` 新增 `pickImage`（`ActiveImagePick`，与 audio/lyrics 三态互斥 `PICKER_BUSY`，复用 `buildImagePickerIntents()`，`MAX_IMAGE_BYTES=8MiB` 超限 `IMAGE_TOO_LARGE`，取消 null，`NO_ACTIVITY`/`PICKER_UNAVAILABLE`/`READ_FAILED`，`onDetachedFromActivity`/`onDetachedFromEngine` 清理 pending；`queryLyricsName` 抽象为共享 `queryDisplayName` 语义不变）；Gradle `:app:compileDebugKotlin` 成功。
- **全屏播放页 `lib/pages/music_now_playing_page.dart`**（新，2040 行）：由曲库页 `PageRouteBuilder`（fade + 0.04 上滑 240ms/200ms；墨水屏或 `disableAnimations` 零动效）打开；背景层（非墨水屏：preset 资源图 / 当前曲目封面 / 自定义文件，`errorBuilder` 与缺失回退当前 preset，叠 0.28/0.30/0.78 黑 scrim；墨水屏纯白无图无色无渐变）；顶栏（返回 `music-now-playing-close`、标题「正在播放」、`music-now-playing-background`（墨水屏隐藏）、`music-now-playing-style`）；中部全屏歌词（同步高亮/`ensureVisible` 居中/点击 seek/纯文本静态/空态 `暂无歌词`+说明+大号 `music-now-playing-import`；导入流程与 `MusicLyricsSheet` 同语义：唯一命中自动绑定/多首或全量选曲/全部错误映射/导入中禁用/`music-now-playing-feedback` 4s；generation 防过期）；样式应用（字号小/标准/大 = 基础 14/16/18、高亮 15/18/22；基础 auto 白 0.56、高亮 auto 白；固定 9 色板；同步 active 行且渐变开且 0<p<1 时 `ShaderMask(BlendMode.srcIn)` + 0→p 高亮/p→1 基础 `music-now-playing-gradient-$index`，≤0 基础色 ≥1 高亮色；仅同步 active 行）；样式底部面板 `music-lyrics-style-sheet`（字号 chips `music-style-size-*`、基础/高亮色块 `music-style-base-*`/`music-style-highlight-*` 含 `Semantics(onTap/selected)`、`music-style-karaoke-toggle`、`music-style-reset`，即时保存并共享 notifier 实时刷新）；背景底部面板 `music-background-sheet`（三预设缩略图 `music-background-preset-*`、`music-background-cover`、`music-background-custom`，选中语义+check；自定义选图取消无变化/`IMAGE_TOO_LARGE`→`musicNowPlayingBackgroundTooLarge`/其他→`musicNowPlayingBackgroundPickFailed`/成功落盘并弹回）；底部控制（封面+曲名/副标题、Slider `music-now-playing-progress` 拖动本地 `_dragValue` 保持至 seek 完成（禁止回弹）、时间、上一首/`music-now-playing-play-toggle`/下一首，禁用色显式）；无当前曲目安全空态占位；**tick 性能**：外层仅当前曲目/活动行/playing 变化时 setState，活动行文本与底部控制各包 `AnimatedBuilder(player)` 局部刷新（非活动行不重建）；注入 `appearance` 不调用 `load()`（仅自建时 load/dispose）。
- **曲库页/迷你条**：`MusicLibraryPage` 新可选 `appearance/imagePicker/dockHidden`；点击播放条标题区 `music-open-now-playing` 打开全屏页（不再弹 `MusicLyricsSheet`，旧组件与单测保留）；播放条 `_MusicPlayerBar` 在 `music-player-spectrum` 层用 `ValueListenableBuilder<MusicSpectrumState>` + `SpectrumBarsPainter`（颜色 `accentFill` alpha 0.16、基线透明、`IgnorePointer`/`RepaintBoundary`）仅在 `!eink && active && bars 非空` 显示；embedded 时 `music-dock-clearance` 用 `AnimatedContainer` 220ms（eink/禁用动画零时长）在 `dockFootprint+8` 与系统底部安全区间切换（`_systemBottomInsetOf` 在 `removePadding` 前取 `MediaQuery.viewPadding.bottom` 与 `View.of(context).viewPadding.bottom/dpr` 的较大值，避免壳层 `removePadding(removeBottom)` 归零）；`_dockHidden` 为 getter 响应 `didUpdateWidget`；`WidgetsBindingObserver` 在 paused/hidden/detached 与 dispose 停止频谱（dispose 仅 embedded 或注入非单例实例时 stop，避免 Settings 等 pushed 曲库页误停根壳层采集）；自建 `MusicAppearanceStore` 加载/释放，注入不加载/不释放。
- **均衡器面板频谱保持**：`_SpectrumSection` 移除 dispose/didUpdateWidget 的 `stop()`，保留 `WidgetsBindingObserver` 仅在 paused/hidden/detached `stop()`；关闭面板/重开由 `MusicSpectrum.state` 驱动显示 on+画布，显式关开关仍 stop；`MusicLibraryPage` 仍后台停采；`music_open-lyrics` 键改为 `music-open-now-playing`。
- **TAB 顺序（I3）**：`ShellDock`、`ClassicShellDock`、`MinimalShellDock`、`ThemePackageDock`、`TabletNavigation`、`DesktopAppFrame._destinations` 全部改为 `首页/短剧/书架/音乐/我的`；`main.dart` `_currentPage()` case 3=音乐、case 4=我的，Windows `LazyIndexedStack` 同步；`AudioFloatingRouteScope.configure(hidden: _index == 1 || _index == 3)`（桌面/手机）；`RootShell` 监听 `_dockAutoHide` → `shellDockHidden`（init 同步/回调/dispose 复位）。
- **l10n**：新增 33 个三语 key（Now Playing 标题/返回/背景与 3 预设/封面/自选/错误、样式面板字号/颜色名 10 色/逐字渐变/重置、无歌词空态说明），三份 ARB 各 **152 message keys** 一致，`app_localizations.dart` 三套 map/getter 同步；l10n 测试通过。
- **独立审查（4 个只读代理：原生选图 / 外观服务 / 全屏页 / 壳层）修复**：`_ColorSwatch` 与背景选项补 `Semantics(onTap/selected)`（读屏可激活颜色/背景）；Slider 松手保留拖动值至 seek 完成；仅自建 appearance 调 `load()`；播放 tick 局部重建；pushed 曲库页不误停共享频谱；墨水屏全屏路由零动效；`_SpectrumSection` 保留后台停采；`_dockHidden` 响应替换；`MusicAppearanceStore.load` 未就绪可重试、dispose 后写 no-op、`saveBackgroundImage` 串行+半成品清理、旧背景文件清理、gif/bmp+魔数嗅探（修复 Android 可选 gif/heic 与白名单错位）；`MusicPickerPlugin` 弱测试加强。

### 完成

1. 资源/配置：`assets/music/backgrounds/{aurora,dusk,ocean}.jpg`；`pubspec.yaml` 注册；`lib/services/shell_dock_state.dart`。
2. 服务：`lib/services/music_appearance.dart`；`lib/services/music_library_store.dart`（外观配置/背景图落盘/清理）；`lib/services/music_picker.dart`（`MusicImagePicker` + 原生/Dart）；`android/.../MusicPickerPlugin.kt`（`pickImage`）。
3. UI：`lib/pages/music_now_playing_page.dart`（新）；`lib/pages/music_library_page.dart`（全屏入口/播放条频谱/沉底/生命周期/外观注入）；`lib/pages/music_equalizer_sheet.dart`（频谱区块生命周期）；`lib/main.dart` + 6 个壳层/导航文件（TAB 顺序 + `shellDockHidden`）。
4. l10n：三份 ARB + `app_localizations.dart`（+33 key，共 152 message keys）。
5. 测试：新 `test/music_appearance_test.dart`（**49**）、新 `test/music_now_playing_page_test.dart`（**56**）；`test/music_picker_test.dart` 61→**85**；`test/music_library_store_test.dart` 82→**97**；`test/music_library_page_test.dart` 36→**44**；`test/music_equalizer_sheet_test.dart` 49 保持；`test/music_tab_navigation_test.dart` 等 TAB 相关 13 文件更新（108 项通过）；`test/music_lyrics_store_test.dart` fake 补新 store 桩；CI 清单 24→**26** 文件。
6. 文档：`../后续功能详细计划-2026-12-22.md` §10；新 `../交接文档-2026-12-22-改进.md`；`D:/flutter-install/verify/RUNBOOK.md` §16。

### 验证结果

- `flutter analyze --no-pub`：**No issues found**；改动/新增 Dart 文件 `dart format --output=none --set-exit-if-changed` **0 changed**；新文件 LF、`git diff --check` 干净。
- 合并 26 个测试文件 **812 项全过**（`music_appearance_test` 49、`music_now_playing_page_test` 56、`music_picker_test` 85、`music_library_page_test` 44、`music_library_store_test` 97、`music_equalizer_sheet_test` 49、`music_spectrum_test` 69 等）；Android `:app:compileDebugKotlin` BUILD SUCCESSFUL（APK 构建）。
- APK（`D:/flutter-install/apk/`）：
  - 普通包最终 `novel-sound-music-debug-arm64-1.0.207-improve2-20261222.apk`（109,172,371 B，sha1 `645faa9ac9d07b77771681c2bc9285a11393331a`，`com.fqapp.fqapp` / 什锦铺）
  - 共存包最终 `novel-sound-music-coexist-debug-arm64-1.0.207-improve2-20261222.apk`（109,157,483 B，sha1 `917fe240c5608d28bf40ddcd49895ab5f903fe4b`，`com.fqapp.fqapp.mod` / 什锦铺·改；须以 `FQAPP_COEXIST=true` 构建）
  - 首轮验证包 `improve-20261222` 普通 109,172,371 B sha1 `e1d96368beea8a59ee3f2755c8f2527b200de12`（共存包构建漏 `FQAPP_COEXIST=true` 包名错误，已弃用）。
- 模拟器实机首轮（`improve` 包，22:50–23:22，证据 `D:/flutter-install/verify/{shots,dumps}/imp_*`）：TAB 顺序（首页/短剧/书架/音乐/我的 x=53/248/443/638/833）PASS；dock 隐藏/恢复 PASS 但**系统安全区缺口**（隐藏 clearance 0px，侵入导航区）；EQ 频谱保持（关闭面板无 stop、播放条半透明频谱、重开 on+画布、关开关/HOME stop）PASS；全屏页（极光背景/歌词高亮/暂停恢复/返回/无歌词空态+导入选择器）PASS；背景（暮色/歌曲封面无封面回退当前预设/Photo Picker 自选 JPEG 落盘 `bg_*.jpg`/强杀冷启动保留）PASS；歌词样式（大字、黄/粉、渐变 on 活跃行左粉右黄分界、off 纯粉、强杀冷启动保留、恢复默认）PASS；回归（EQ 摇滚/重置、歌单 0/1/0、切歌 session 201→209 频谱/EQ 自动重挂）PASS；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled、app.log `[E]` 0；共存包因漏 `FQAPP_COEXIST` 打包错误 FAIL（已修复重建）。
- 模拟器实机二轮（`improve2` 修复包定向复验，证据前缀 `imp2_*`）：（23:24–23:36，证据前缀 `imp2_*`）6/6 PASS：安装保留 13 曲/4 `.lrc`/1 自定义背景/歌单 0-1-0；**dock 隐藏沉底安全区修复**（标题 `[42,2082][671,2203]`、时钟 `[42,2269][120,2311]`，白底像素止于 y=2336 ≤ 2337 系统 nav inset 63px、手势条 2364–2373 不再接触，clearance 实测 63px；下滑恢复标题 `[42,1893][671,2014]`、dock 2180–2306）；**EQ 频谱保持**（开开关 `checked=true`+画布、session 225、关闭面板无 stop、播放条频谱两帧 diff 4934px、重开 on+画布、HOME `stop`）；**全屏页**（同步高亮随播放移动、大/黄/粉渐变 on 活跃行粉 281–487/黄 488–799 分界、off 纯粉 4928px 0 黄、SeekBar 拖动 0%→50% `00:04/00:08` 不闪回、返回正常）；**共存 improve2**（`aapt2` `com.fqapp.fqapp.mod`/什锦铺·改、与普通包并存、mod 冷启新 TAB 顺序/空曲库不崩、force-stop 后普通包 13 曲/4 lrc/1 背景/歌单 0-1-0 完好）；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled、app.log 8882 行 `[E]` 0、Native Heap 23,236 KB / TOTAL PSS 822,389 KB。无功能性 bug。

### 遗留 / 注意

- 真机待验证：全屏页在真实音频/真实封面/相册选图（HEIC 会被拒绝并提示 `musicNowPlayingBackgroundPickFailed`，仅支持 jpg/jpeg/png/webp/gif/bmp）、墨水屏整机效果、真实触摸手势与上划阈值、主观听感。
- 频谱开关不持久化（关闭面板/切 tab 保持，App 切后台或卸载停采）；播放条频谱为 16% 透明度。
- 背景图只保留单个自定义文件（切换时清理旧 `bg_*`）；`cover` 模式当前曲目无封面时回退当前预设；内置背景图为原创程序生成抽象图。
- 只有单 RootShell 生产实例，`shellDockHidden` 为进程级单例；未来若并存多 RootShell 需改 Inherited/注入。
- 独立桌面/iOS 选图路径仅 Dart 单测（`FileSelectorMusicImagePicker`），未在桌面实机运行；`MusicNowPlayingPage.spectrum` 参数预留暂未展示频谱。

---

## 2026-12-22（夜·频谱）频谱可视化（计划 §4.6 方案 C：系统 Visualizer + RECORD_AUDIO）

### 结论 / 决策

- 用户选定 **方案 C（`android.media.audiofx.Visualizer` + 运行时 `RECORD_AUDIO`）**，按计划 §4.6.1 排期完成：T+0 权限/契约/l10n → S1 原生 → S2 Dart 服务 → S3 面板 UI → S4 合并门禁/构建/实机 → 4 维独立审查与修复。
- **权限与隐私**：`AndroidManifest.xml` 仅新增 `android.permission.RECORD_AUDIO`（带注释）；**只在用户于均衡器面板主动打开「显示频谱」时**经 `ActivityCompat.requestPermissions`（请求码 `7414`，避开 7412/7413）运行时申请；不默认/不后台申请；仅用于分析当前音乐播放器会话（`audioOnly && musicFx` 的 ExoPlayer `audioSessionId`）；不录制、不保存、不上传；关闭面板/关闭开关/切后台（`paused/hidden/detached`）/引擎 detach/`onCancel` 立即释放 `Visualizer`；墨水屏隐藏整个频谱区块且不采集；面板常驻说明与 `README.md` 隐私条款第 4 条同步。
- **原生 `MusicSpectrumPlugin.kt`**（~950 行）：MethodChannel `fqapp/music_spectrum`（`start`/`stop`，`start` 返回 `{started,granted,reason}`，`START_BUSY`）；EventChannel `fqapp/music_spectrum/frames`（`{"type":"frame","fft":List<Int>(0..255),"samplingRate":Hz}` 与 `{"type":"stopped","reason":"session"}`）；`MusicSpectrumController`（`@Synchronized`）：`wanted`/`authorized`/`activeSessionId`/`capturing`、`Visualizer(session)` 单参（android-36 SDK 仅公开单参，等价 priority 0）、`captureSize=512`、`rateMilliHz=min(30_000, getMaxCaptureRate())`（模拟器 20000）、FFT 交错复数对 `hypot(re,im)/181*255` 归一化、33ms（≤30fps）节流、主线程投递、`stopped(session)` 仅 `hadCapture` 时发、`onRequestPermissionsResult` 异常兜底回 `unavailable`、`onDetachedFromEngine`/Activity detach 清理 pending；**`samplingRate` 归一化为 Hz**（回调为 milliHertz：`>384_000` 则 `/1000`；首帧日志 `first frame fftBins=... rawSamplingRate=... rateHz=...` 取证）；`NativePlayerPlugin.kt` 仅在 `audioOnly && musicFx` 钩子块追加 5 处调用（`onPlayerCreated`、创建失败归还 `onPlayerReleased`、`disposePlayer` `onPlayerReleased`、`onDetachedFromEngine` `onEngineDetached`、`prepare+created` 后 `onPlayerPrepared` 二次挂载）；`MainActivity.kt` 注册 `MusicSpectrumPlugin()` 一行。Gradle `:app:compileDebugKotlin` 成功、`:app:testDebugUnitTest` **25 套件 / 157 项全绿**。
- **Dart `lib/services/music_spectrum.dart`**：`kMusicSpectrumChannel`/`kMusicSpectrumFramesChannel`/`kSpectrumBarCount=32`；`MusicSpectrumState{active, requesting, permissionDenied, unavailable, bars(32 条 0..1 不可变), samplingRate}`；`MusicSpectrumStartOutcome{started, permissionDenied, unavailable, busy, failed}`；`MusicSpectrum{state/start/stop/dispose}`：先订阅事件再调 `start`，解析 `{started,granted,reason}`（`reason` 为 `unavailable/no_activity` → unavailable；`granted:false` 其余 → permissionDenied；`START_BUSY` → busy；任意异常 → unavailable/failed 永不抛）；`_generation` 防迟到结果；`stop` 先复位 state + 发通道 stop + 取消订阅，幂等；`_failStart/stop/非 session stopped` 先 `_cancelEvents()` 再通知（监听者同步重入 `start()` 安全）；`stopped(session)` 仅 `active/requesting` 时保持 active 并零化 bars，空闲忽略；`dispose` 幂等；`aggregateBars`（32 条 log 频率 40Hz..min(16k,sr/2)、跳过 DC、取夹紧 0..255 平均/255、无 bin 时最近 bin 仅限带内合法 bin 区间、空区间全 0）；`smoothBars`（`max(next, prev*0.78)`、clamp）；Dart 侧对 `samplingRate>384000` 防御性 `/1000`；`<=0` 回退 44100。
- **UI**：`MusicEqualizerSheet` 增加可选 `MusicSpectrum? spectrum`（默认 `MusicSpectrum.instance`）；`MusicLibraryPage` 增加可选 `MusicSpectrum? spectrum` 传入面板。面板可用态且非墨水屏时在「启用均衡器」与预设之间渲染 `_SpectrumSection`：标题行（`LucideIcons.audio_lines`+`musicSpectrumTitle`+`Switch(key: 'music-eq-spectrum-toggle')`，`MergeSemantics`+`Semantics(label: musicSpectrumEnable, excludeSemantics: true)`；图标+标题区另包 `GestureDetector(key: 'music-eq-spectrum-title-toggle', excludeFromSemantics: true)` 可点击切换，请求中不触发）；常驻权限说明 `musicSpectrumPermissionNote`（不限行完整换行）；状态文案 `key: music-eq-spectrum-status`（`musicSpectrumRequesting`/`musicSpectrumPermissionDenied`/`musicSpectrumUnavailable`）；画布 `key: music-eq-spectrum-canvas`（高 120dp、`palette.soft`/`palette.line`、圆角 10、`RepaintBoundary` + 内层 `ValueListenableBuilder` 仅重建 `CustomPaint(SpectrumBarsPainter)`：32 柱、`palette.accentFill`、最小高 2、基线、`shouldRepaint` 用 `listEquals`）；section 监听 state 仅在 active/requesting/errors 变化时 `setState`、bars 帧不重建整个 sheet；`dispose` 移除 observer/listener 并 `unawaited(spectrum.stop())`；`WidgetsBindingObserver` `paused/hidden/detached` → `stop()`（resumed 不自动重启）；`didUpdateWidget` 换 spectrum 时停旧换监听；`busy` 兜底不置 requesting（开关 off 可重试）；`_toggleSpectrum` 保存 `spectrum` 实例并在 await 后 `mounted && identical` 守卫。
- **l10n**：6 个三语 key（`musicSpectrumTitle/Enable/PermissionNote/Requesting/PermissionDenied/Unavailable`），三份 ARB 各 **119 message keys** 一致；`app_localizations.dart` 三套 map+getter 同步。
- **对抗审查（4 个只读代理：原生 / Dart / UI / 契约）修复**：`samplingRate` mHz→Hz（原生归一化 + Dart 防御 + 首帧日志）；`reason:'unavailable'` 不再误报权限拒绝；`authorized` 纵深防御（授权前不尝试建 Visualizer）；`stopped(session)` 仅实际采集过才发；权限回调异常兜底回包；`onPlayerPrepared` 二次挂载；`aggregateBars` 带外 bin 兜底修正；`_failStart/stop/stopped` 重入安全；空闲 `stopped(session)` 守卫；`busy` 不再锁死「等待授权…」；`didUpdateWidget` 在途 start 续体守卫；权限说明去 `maxLines`（英文 320dp/1.5 不截断隐私句）；标题行可点切换；fake 对齐 + 真实 `MusicSpectrum` + fake 通道的 sheet 集成测试。
- 已知限制/观察：模拟器 `-no-audio` 下首版包 32 柱等高（`samplingRate` 按 mHz 误当 Hz 导致全柱回退同一 bin；修复后复验结果见下）；真机频段响应/权限「不再询问」/系统设置重新授权/旋转期间授权（按契约放弃本次请求）/10 分钟长时 CPU 发热未在模拟器覆盖；无 Visualizer Kotlin 单测（Android 依赖，靠 Gradle 编译 + 157 项既有 JVM 单测 + 模拟器实测）；30fps 主线程事件无背压；频谱开关不持久化（关闭面板/切后台即停止，重新打开默认关）；`onPlayerCreated` 在新播放器 `prepare` 前切换会话（与 EQ 同型固有钩子时序）；CI `paths` 不含 `android/**`（既有设计）。

### 完成

1. 权限/文档：`AndroidManifest.xml` +`RECORD_AUDIO`；`README.md` 隐私条款第 4 条；计划 §4.6.1 排期与状态。
2. 原生：新 `MusicSpectrumPlugin.kt`；`NativePlayerPlugin.kt`（5 处 `audioOnly && musicFx` 钩子）；`MainActivity.kt` 注册。
3. Dart：新 `lib/services/music_spectrum.dart`；新 `test/music_spectrum_test.dart`（**69** 项）。
4. UI：`lib/pages/music_equalizer_sheet.dart`（`_SpectrumSection`/`SpectrumBarsPainter`/生命周期/注入）；`lib/pages/music_library_page.dart`（`spectrum` 注入）；`test/music_equalizer_sheet_test.dart` 44→**49**、`test/music_library_page_test.dart` 36 保持。
5. l10n：三份 ARB + `app_localizations.dart` 新增 6 key（共 119 message keys）。
6. CI：`.github/workflows/music-verify.yml` 23→24 文件（加 `test/music_spectrum_test.dart`）。
7. 文档：`../后续功能详细计划-2026-12-22.md` §4.6.1/顶部状态/§4.7/§4.9 更新；新 `../交接文档-2026-12-22-频谱.md`；`RUNBOOK.md` §15。

### 验证结果

- `flutter analyze --no-pub`：No issues found；改动/新增 Dart 文件 `dart format --output=none --set-exit-if-changed` 0 changed（新文件 LF）；`git diff --check` 干净。
- 合并 24 个测试文件 **659 项全过**（`music_spectrum_test` 69、`music_equalizer_sheet_test` 49、`music_library_page_test` 36、`music_audio_fx_test` 77、`music_library_store_test` 82、`music_player_test` 16、`native_player_test` 36 等）；Android JVM 单测 25 套件/157 项全绿。
- APK：
  - 首轮 `spectrum-20261222`：普通 108,937,401 B sha1 `fa6aab75b6298fece5386b5c27291500c6979e63`；共存 108,938,673 B sha1 `f3dd78263df6d67e361616d66de3e1c878ae0853`。
  - 最终修复包 `spectrum2-20261222`：普通 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-spectrum2-20261222.apk`（108,918,065 B，sha1 `49b2e41bb398c4dc0a49b62db061328e2bdd9746`）；共存 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-spectrum2-20261222.apk`（108,918,073 B，sha1 `3bdf33415849206b34403f83933ea3327761af0e`）。
- 模拟器实机首轮（`spectrum` 包，20:31–20:58，证据 `D:/flutter-install/verify/{shots,dumps}/sp_*`，1–9 全 PASS）：安装保留旧数据（13 音频/4 `.lrc`/歌单 0/1/0）；权限弹窗出现 2 次——「Don't allow」→ 开关 off +「未获得麦克风权限…」无画布不崩；第二次「While using the app」→ `visualizer created session=97 captureSize=512 rateMilliHz=20000`、`active`，画布 32 柱且帧持续变化；停用/重开/关面板/切后台 HOME 均 `stop/release` 日志；换歌 session 97→105→…自动重挂；EQ 摇滚/歌词/歌单/暂停恢复回归正常；共存包安装/冷启动/面板频谱区块/两包并存；日志零异常、app.log `[E]` 0、Native Heap ~25MB、CPU ~14%。发现：标题行不可点（已修）；首版柱状 32 柱等高（含 440Hz 纯音）——`samplingRate` mHz 误当 Hz 预测成立，修复后复验见下。
- 模拟器实机二轮（`spectrum2` 修复包定向复验，（21:02–21:10，证据前缀 `sp2_*`）6/6 PASS：安装保留数据与 `RECORD_AUDIO` 授权；首帧日志 `first frame fftBins=256 rawSamplingRate=48000000 rateHz=48000`（确认回调为 mHz→Hz 归一化，每次 start/重建均打印）；点击「频谱」标题文本区直接 start、active 时点标题 stop（Switch 本体同样有效，单次点击一次状态迁移）；440Hz 纯音测试歌曲A 下柱高按频段分布（tone_2 峰值 idx13≈222px：`141/141/222/125`，tone_3 峰 idx11–12≈195px，高频衰减至 2px）；`large 60m`/`cancel 61m` 低频柱高集中 ~112–143px；停用/重开/关面板/HOME/`dispatch next`（session 177→185 自动重挂）/EQ 摇滚（flinger 1 Equalizer chain）/重置/歌词面板/歌单 0-1-0 回归正常；共存 `spectrum2` 安装/面板/force-stop/两包并存/普通包 13 曲 4 lrc 1 封面完好；logcat 0 FATAL/ANR/E flutter/overflow/Unhandled、app.log `[E]` 0、meminfo Native Heap 14,512 KB / TOTAL PSS 758,430 KB。无功能性 bug）。

### 遗留 / 注意

- 真机验证：真实音频的频段响应形状/听感、权限「不再询问」与系统设置重新授权、旋转/配置变更期间授权弹窗、蓝牙/长时 CPU/发热未在模拟器覆盖；请把 `spectrum2` 共存包装到真机实测（允许录音 → 播放音乐 → 面板开频谱）。
- 模拟器 `-no-audio` 上 `Visualizer` 可创建并出帧，但 FFT 内容可能不代表真实频谱（修复后复验结论见上）；若真机柱状仍无频段区分，需进一步核对 Visualizer captureSize/FFT 解析或改方案 D。
- 无频谱 Kotlin 单测（Android framework 依赖）；权限「永久拒绝」后无「去系统设置」跳转按钮，用户需手动在系统设置开启（提示文案已说明）。
- 频谱区块仅 EQ 面板可用态且非墨水屏显示；不持久化开关；关闭面板/切后台立即停采。
- 其余同 EQ：未知 OEM `Visualizer` 不可用/权限策略差异 → 安全降级不可用；`onPlayerCreated`/`prepare` 时序边界与 EQ 同型。

---

## 2026-12-22（夜·EQ）均衡器 MVP（计划 §4 P4.1–P4.5）：原生 Equalizer 会话 + Dart 服务/持久化 + 面板

### 结论 / 决策

- **P4.1 可用性 spike 实测结论**：Android 16（API 36）模拟器 `music_verify2` 上 `android.media.audiofx.Equalizer` **可用**——`probe available=true`，**5 频段 60 / 230 / 910 / 3600 / 14000 Hz**，增益档位实测 50%→0 dB、100%→+12 dB（±12 dB，0.5 dB 步进/48 档）；播放中启用后 `dumpsys media.audio_flinger` 出现 `1 Effect Chains`（`Equalizer`，implementor `NXP Software Ltd.`，session 随播放器变化 89→97→113）；重置禁用后链保留但 `Enabled=n`，换歌/释放后归 0。模拟器无真实音频输出（`-no-audio`），**主观听感未验证**（真机听感待用户；无音效 HAL 设备降级路径由通道 mock 单测覆盖）。
- **方案 A 落地**：`android.media.audiofx.Equalizer(0, sessionId)` 挂到 ExoPlayer 会话，不改 `buildPlayer` 解码/变速链、不改 AndroidManifest（无新权限；session>0 不需要 `MODIFY_AUDIO_SETTINGS`，仅全局 session 0 需要，若个别 ROM 强制拒绝则 probe/apply 失败安全降级 `available:false`）。Media3 1.4.1 无 `AudioOffloadPreferences` 类、默认不启用 offload；`ExoPlayerImpl` 构造期已生成正数 `audioSessionId` 并经 `DefaultAudioSink` 传给 `AudioTrack`（API 24–36 生效），`ensureSessionId` 正常路径直接复用，仅在 `<=0` fallback 生成并 `setAudioSessionId`（失败返回 0，不记录未生效会话）。
- **EQ 会话仅限音乐播放器**（审查确认的跨功能风险修复）：`NativePlayerPlugin.create` 读 `musicFx` 参数，`PlayerBuildOptions.musicFx` 默认 false，仅 `options.audioOnly && options.musicFx` 才 `ensureSessionId`/`onPlayerCreated`；`NativePlayer` 新增可选 `musicFx`（默认 false 不下发 key），`MusicPlayer._load` 传 `NativePlayer(audioOnly: true, musicFx: true)`。听书/朗读/悬浮胶囊等 `audioOnly` 播放器不再抢占/清空音乐 EQ 会话；`music_player_test` 覆盖启用 EQ 后 `create→apply`、切歌 `dispose→release→create→apply`、失败路径（`create`/`play` 失败无泄漏）、禁用零通道调用。
- **原生插件**：新 `MusicAudioFxPlugin.kt`（~600 行，通道 `fqapp/music_audio_fx`）：`probe`（`{available, bands:[{index, centerHz(Hz double), minMb, maxMb}]}`，无活动会话时用 `AudioManager.generateAudioSessionId()` 临时会话探测后释放；不可用/异常返回 `available=false,bands=[]`）、`apply`（可选 `sessionId`，有活动会话则创建/复用 `Equalizer(0,session)`、按 band 逐项 clamp `setBandLevel`、`setEnabled`、返回是否可用/接受）、`setEnabled`、`release`；`MusicAudioFxController` 维护 `activeSessionId`/Equalizer 生命周期（`onPlayerCreated/onPlayerReleased/onEngineDetached`，`@Synchronized`，异常只记日志 `MusicAudioFx` Tag，不崩溃）；`NativePlayerPlugin` 创建/释放钩子与 `MainActivity` 注册一行。既有 Android JVM 单测未改（`audioOnly` 默认 false 不进入钩子）。
- **Dart 服务**：新 `lib/services/music_audio_fx.dart`：`EqualizerBand/EqualizerConfig/EqualizerState/EqualizerPreset`；预设 `flat/pop/rock/classical/vocal/bass/custom`（10 锚点 31..16000 Hz，±12 dB 内；`levelsFor` 按实际 band `centerHz` 分段线性插值→mB→clamp）；`MusicAudioFx`（`state` ValueNotifier、`load/applyPreset/setBandLevel/setEnabled/reset/attachSession/detach/dispose`；全方法永不抛、通道 `MissingPluginException`/`PlatformException`/存储失败降级；**写操作经 `_enqueue` 串行**基于最新配置 apply→persist→state；`load` 等长 levels 也 clamp 并回写；probe band index 严格要求非负整数且连续（`bands[i].index == i`）；`dispose` 幂等+在途保护；`attachSession/detach` 用 epoch 防竞态；配置首次加载失败不锁定、可重试；禁用配置下零通道调用）；持久化 `MusicLibraryStore.equalizerConfig()/saveEqualizerConfig()` 写同箱 `state:equalizer`（`_serialize`、不 bump `changes`、不触碰 schema/曲目/歌单/播放态）；`MusicPlayer._load` create 成功后、play 前 `unawaited(attachSession())`，`_releasePlayer` 末尾 `await detach()`。
- **UI**：新 `lib/pages/music_equalizer_sheet.dart`（底部卡片 `maxWidth 640`/`maxHeight min(0.85h,720)`、把手/标题「均衡器」/关闭、加载静态文案无 spinner、不可用态 `当前设备不支持均衡器`；可用态：`启用均衡器` Switch + 7 个预设 ChoiceChip 横向滚动 + 每频段频率 `{hz} Hz`/当前 `{db} dB` + Slider（±12 dB 裁剪到 band 范围、0.5 dB 档、`label: hz` + `semanticFormatterCallback` 输出 dB、`MergeSemantics` 开关语义）+ 重置；每频段独立 pending/timer（120ms 防抖，`onChangeEnd` 立即 flush 且同值去重，generation 防旧回调清预览，预设/重置取消防抖并清预览）；e-ink 显式高对比（Switch 关=白轨黑描边黑滑块/开=黑轨白滑块；Slider active 黑/inactive 灰 `#BDBDBD`）；`_formatDb` 规范 `-0`→`0`；`-1..-4 mB` 不再显示 `-0 dB`）。`MusicLibraryPage` 可选注入 `MusicAudioFx? audioFx`，AppBar 导入按钮左侧新增 `IconButton(key: 'music-eq-open', tooltip: 均衡器, icon: LucideIcons.sliders_horizontal)` → `showModalBottomSheet` 打开面板，不改变导入/播放/歌词/歌单/分段行为。
- **l10n**：15 个新 key（`musicEqualizerTitle/Enable/Unavailable/Loading/Reset/Close/PresetFlat,Pop,Rock,Classical,Vocal,Bass,Custom/BandHz(hz)/Db(value)`），三份 ARB 共 **113 message keys** 一致+手写映射/getter 同步。
- **对抗审查（4 个只读子代理：原生 / Dart 服务 / UI / 契约）确认问题全部修复并补测**：原生 `ensureSessionId` 失败返回 0 + `musicFx` 限定音乐播放器（修复听书等抢占/清空音乐 EQ 会话）；Dart 等长 levels clamp/回写、probe 非连续 index 防御、dispose 幂等与在途保护、attach/detach epoch、配置加载失败重试+去重、并发写串行队列、`music_player_test` 启用/失败路径 3 项新测；UI 墨水屏可辨识度、Switch/Slider 无障碍语义、停顿后松手重复提交、按频段预览/并发竞态、`-0 dB`、fake 对齐 + 11 新测；工作区 4 个新 Dart 文件已确认 LF、空 `android/.kotlin/` 已清理。权限核实：session>0 不需要 `MODIFY_AUDIO_SETTINGS`，Manifest 未改。
- 已知限制/观察（非阻塞）：无频谱可视化（§4.6 二期未排）；固定 10 段不可行，频段数以设备 `Equalizer.getNumberOfBands()` 为准、预设插值；主观听感未在无音频模拟器验证；真机/OEM 频段数、增益范围与 session 行为有差异（不支持的设备显示不可用态，不崩溃）；自定义 chip 选中后位于横向滚动行末尾（不自动滚动）；`adb input swipe` 合成事件间隔稀疏会触发防抖多次 apply（真实手指 ~8–16ms 正常合并为一次）；probe/apply 原生日志目前只打印频段数量与 levels 数量（未打印各频段频率/增益明细，可后续补）；无每曲目 EQ / iOS/桌面 EQ。

### 完成

1. 原生：新 `android/app/src/main/kotlin/com/fqapp/fqapp/MusicAudioFxPlugin.kt`；`NativePlayerPlugin.kt`（`PlayerInstance.audioFxSessionId`、`musicFx` 参数/`PlayerBuildOptions.musicFx`、createPlayer/disposePlayer/onDetachedFromEngine 钩子）；`MainActivity.kt` 注册 `MusicAudioFxPlugin()`；`lib/services/native_player.dart`（`musicFx` 参数/`'musicFx': true` 下发）；`lib/services/music_player.dart`（`musicFx: true` + attach/detach 钩子）。
2. Dart 服务：新 `lib/services/music_audio_fx.dart`；`lib/services/music_library_store.dart` 的 `state:equalizer` 读写。
3. UI：新 `lib/pages/music_equalizer_sheet.dart`；`lib/pages/music_library_page.dart` 注入 + AppBar `music-eq-open` + `_openEqualizer`。
4. l10n：三份 ARB + `app_localizations.dart` 新增 15 key（共 113 message keys）。
5. 测试：新 `test/music_audio_fx_test.dart`（**77** 项）、新 `test/music_equalizer_sheet_test.dart`（**31** 项）；`test/music_library_store_test.dart` 78→**82**；`test/music_library_page_test.dart` 30→**34**；`test/music_player_test.dart` 13→**16**；`test/native_player_test.dart` 34→**36**；`test/music_lyrics_store_test.dart` 替身补 `equalizerConfig/saveEqualizerConfig` 最小桩。
6. CI：`.github/workflows/music-verify.yml` 清单 21→23 文件（加 `music_audio_fx_test.dart`、`music_equalizer_sheet_test.dart`）。
7. 文档：`../后续功能详细计划-2026-12-22.md` EQ 状态更新；`../交接文档-2026-12-22-EQ.md` 新建；`D:/flutter-install/verify/RUNBOOK.md` 追加 §14；工作区无 `android/.kotlin` 残留。

### 验证结果

- `flutter analyze --no-pub`：No issues found；14 个改动/新增 Dart 文件 `dart format --output=none --set-exit-if-changed` 0 changed；`git diff --check` 干净；新增 Dart 文件 LF。
- 合并 23 个测试文件 **570 项全过**（61s；audio_fx 77、equalizer_sheet 31、library page 34、library_store 82、player 16、native_player 36、lyrics_store 30、lyrics_sheet 29、picker 61、playlist_page 23、metadata_fixtures 11、app l10n 6 等）。
- APK（本地镜像 env，Kotlin 编译通过）：
  - 首轮验证包 `eq-20261222`：普通包 108,890,021 B sha1 `0cdd81168764d3b2d2f461c0fe40c2a1905385e1`；共存包 108,889,809 B sha1 `34cfa30892bf950f6ecb8663df4958c179d9b780`。
  - 最终修复包 `eq2-20261222`：普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-eq2-20261222.apk`（108,891,697 B，sha1 `8bdb9f6b7a77a9544eb210dee3dab3ae07fca8b6`）；共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-eq2-20261222.apk`（108,891,701 B，sha1 `b1642bb3e759a7b0a64f3563f380fb4c740d1a18`）。
- 模拟器实机首轮（`eq` 包，19:05–19:21，证据 `D:/flutter-install/verify/{shots,dumps}/eq_*`，7/7 PASS）：安装成功旧数据 13 音频/4 lrc/歌单 0/1/0 保留；面板 5 频段 60/230/910/3600/14000 Hz；播放中启用 → flinger `1 Effect Chains`（`Equalizer` NXP session 89）；「摇滚」→ +5.1/+0.5/+0.6/+4.6/+5.3 dB；拖 60Hz 滑块 → +4 dB 切「自定义」单次 apply；重置 → disabled/平直；`dispatch next` → session 89 release→97 create+apply、flinger 会话切换；`force-stop` 重启 → 配置保留、点播自动 apply session 113；重置后播放/切歌不再建 Equalizer（flinger 0 chains），歌词面板/歌单计数回归正常；共存包安装/启动/面板可用/两包并存；无 FATAL/ANR/E flutter/overflow/Unhandled、app.log `[E]` 0。
- 模拟器实机二轮（`eq2` 修复包定向复验，（19:32–19:42，证据前缀 `eq2_*`）全部 PASS：安装成功旧数据保留；播放中面板 `probe` 可用 5 频段（Switch 语义 `启用均衡器`、Slider 语义 `0 dB, 60 Hz`/`+5 dB, 60 Hz`）→ 启用后 session 225 `apply accepted`、flinger `1 Effect Chains`（Equalizer NXP `Enabled=y`）；摇滚 +5.1/+0.5/+0.6/+4.6/+5.3 dB；拖 60Hz → +2.5 dB、`自定义` selected、合成稀疏 swipe 2 次 apply（真实触摸合并一次）；重置 disabled/平直；换歌 session 225→233 自动重挂、停用后 0 chains；强杀重启配置保留、点播 session 297 自动 apply & flinger 链；重置后回归歌词面板 9 行/歌单计数正常；共存包 eq2 安装/启动/面板可用/两包并存/普通包正常；logcat crash 0、无 FATAL/ANR/E flutter/overflow/Unhandled、app.log 5020 行 `[E]` 0/exception 0、meminfo Native Heap 29,092 KB、TOTAL PSS 799,964 KB。无功能性 bug）。

### 遗留 / 注意

- 频谱可视化二期（计划 §4.6，方案 D 自写 AudioProcessor+FFT 或方案 C `Visualizer`+权限）未做，待用户确认再排。
- 主观听感需真机/有音频输出环境验证（模拟器无音频后端）；真机差异（频段数/增益范围/个别 ROM 权限策略）会自然走不可用/按实际 band 适配路径。
- 计划 §4 其余非目标不变（无固定 10 段、无 iOS/桌面 EQ、无每曲目 EQ、无 `RECORD_AUDIO`、无 ReplayGain/环绕/前置放大）。
- 可选后续：原生 probe/apply 日志补各频段频率/增益明细；自定义 chip 选中自动滚入视口；真机验证 `eq2` 共存包（`com.fqapp.fqapp.mod`）。
- 二轮实机观察：`MergeSemantics` 合并后 Switch 语义节点 bounds 为整行，点行文本处不切换（需点右侧开关本体，功能正常）；Slider 语义值按 0.5 dB 档位量化（可见 +5.1 dB → 读屏 +5 dB）；非音乐 `audioOnly` 播放器不抢占 EQ 的反面路径由单测/代码门控覆盖，未在设备上触发（无听书播放场景）；模拟器已在收尾时关闭（`adb devices` 为空），AVD 内保留 eq2 普通包（13 首/4 `.lrc`/歌单 0/1/0）与共存包（stopped）。

---

## 2026-12-22（深夜）歌单 / 收藏：schema 迁移 + 曲库页分段/收藏 + 歌单详情页

### 结论 / 决策

- 按 `../后续功能详细计划-2026-12-22.md` §3 完成「歌单 / 收藏（P1）」：同箱 `music_library_v1` 新增 `playlist:<id>` 与 `meta:schemaVersion=2`；favorites 作为内置歌单固定第一（`name=''`、`builtIn=true`，名称走 l10n），用户歌单按 `createdAt`→`id` 升序。
- 先冻结跨模块契约（`D:/flutter-install/verify/playlist-integration-contract.md`），主会话补 22 个三语 l10n key（三份 ARB 各 98 message keys/99 条目、`app_localizations.dart` 三套 map + getter，`app_localization(s)_test` 通过），3 个实现子代理按文件所有权并行（Store / 曲库页 / 歌单详情页，各限时并定期回报）。
- Store：新 `MusicPlaylist`（容错 `fromMap` 跳过 `null`/空白/去重保序、`copyWith`/`toMap`）；名称按 **grapheme clusters（`characters.length`）1..40**，与 `TextField maxLength: 40` 口径一致；`warmUp` 迁移——旧箱/损坏版本（非 int、bool、double、负/0/1 等）确保 favorites 有效并写 `meta:schemaVersion=2`，**未来版本（int > 2）不做任何写**（版本只增不减），损坏 favorites 记录自愈；不触碰 `track:`/`state:playback`。
- Store 读写：`playlists()`/`playlistById()`/`isFavorite()`（box 未就绪降级：favorites 合成/空）；写 API 全部经 `_serialize` 串行（`createPlaylist`/`renamePlaylist`/`deletePlaylist`/`addTracksToPlaylist`/`removeTrackFromPlaylist`/`reorderPlaylist`/`toggleFavorite`），参数/缺失/空操作**不写不 bump**，成功后 `changes.value++`；favorites 拒绝 rename/delete，可加/移/重排/取消收藏；`remove(track)` 在 `box.delete(track)` 之后、`changes++` 之前 `_purgeTrackFromPlaylists` 级联清理所有歌单引用（单条清理失败只记日志，音频删除失败时保留引用）。
- 曲库页：AppBar 下新增「歌曲 / 歌单」分段（`ChoiceChip`，`music-section-songs`/`music-section-playlists`，选中 `accentFill`/`onAccent`，`SingleChildScrollView` 横向防溢出）；歌曲行尾心形收藏按钮（`music-favorite-<id>`，`Icons.favorite`/`favorite_border`，40×40，tooltip 收藏/取消收藏，320dp 不溢出；时长文字字号上限 1.5× 防 3.0 大字溢出）；长按歌曲打开「加入歌单」面板（`ValueListenableBuilder` 实时读 store；favorites+用户歌单+新建歌单；先 pop 再 SnackBar `已加入 N 首`/`已在歌单中`/失败；删除歌单后点旧行提示「歌单不存在」）；歌单 tab：新建入口、我的收藏第一、用户歌单计数、空提示（仅无用户歌单时）、push `MusicPlaylistPage`；新建对话框（`maxLength: 40` 按字素，空名禁用确定、键盘 done 提交、失败提示）。
- 新 `lib/pages/music_playlist_page.dart`：`_reload` generation + 整体 try/catch（读异常降级 NotFound 不抛未处理错误）；按 `trackIds` 顺序匹配曲库、跳过失效记录、`File.existsSync` 计算缺失文件（不可用行 `Opacity 0.8` + 「文件不可用」用 `palette.ink`/移除与手柄 `ink`，不可点、不进队列、索引重映射；播放全部在无可播项时隐藏）；AppBar 添加歌曲/播放全部/菜单（favorites 无菜单）；`ReorderableListView` 拖拽手柄（`ReorderableDragStartListener`）+ ghost trackId 时 visible→完整 `trackIds` 索引映射（无 ghost 直传原索引）；列表底部 padding 加系统导航栏 inset；移除/重命名/删除确认对话框（删除成功 `maybePop`）；添加歌曲面板按勾选顺序返回、已在歌单禁用、按 store 最新值算新增数（≤0 提示「已在歌单中」）；`playQueue` 异常 SnackBar；`didUpdateWidget` 重绑 store/player；播放监听仅在 current/playing 变化时重建。
- 已知说明：`ReorderableListView.onReorder` 在 material_ui 1.11.0 / Flutter 3.50 已 deprecated（推荐 `onReorderItem`，其 newIndex 已减去移除偏移），本轮保留 `onReorder` 语义并局部 `ignore`；未来切换 `onReorderItem` 时需同步去掉 `reorderPlaylist` 的 `newI > oldI → newI -= 1` 调整。`embeddedInShell` 参数按契约保留但详情页为全屏 push 路由未使用；缺失文件仅在 `_reload`（进入/`store.changes`）同步检查，外部删文件且无 store 变更时需重新进入或触发重载。
- 独立对抗审查（4 个只读子代理：Store / 曲库页 / 详情页 / 契约）确认问题全部修复并补测：名称 UTF-16 vs 字素不一致、未来 schema 版本被降写、损坏 favorites 未自愈、ghost trackId 重排错位、详情页底部 inset、缺失行对比度不足、`_reload`/`playQueue` 异常兜底、`didUpdateWidget` 缺失、添加面板选序与计数、加入歌单面板快照过期、分段栏窄屏大字号溢出、`fromMap` null 项、英文计数 `song(s)` 等。
- 最终包 `playlist2`（含全部修复）已构建并实机复验；首轮 `playlist` 包 12/12 项实机 PASS（无功能性 bug）。

### 完成

1. Store：`lib/services/music_library_store.dart`（+439 行：`MusicPlaylist`、常量、迁移、读写 API、级联清理）、`test/music_library_store_test.dart`（54→**78** 项）。
2. 曲库页：`lib/pages/music_library_page.dart`（+518 行：分段、收藏、加入面板、歌单 tab、新建对话框）、`test/music_library_page_test.dart`（19→**30** 项，`_FakeStore` 补齐全部歌单/收藏内存实现）。
3. 歌单详情页：新 `lib/pages/music_playlist_page.dart`（~32 KB）、新 `test/music_playlist_page_test.dart`（**23** 项：加载/缺失/ghost 重排/播放队列/移除/重命名/删除/favorites 限制/添加面板/异常/320-1280dp/墨水屏/`didUpdateWidget`）。
4. l10n：三份 ARB + `app_localizations.dart` 新增 22 key（共 98 message keys，三语一致）。
5. 测试/CI：`test/music_lyrics_store_test.dart` 的 `implements MusicLibraryStore` 替身补 10 个歌单 API 最小桩；`.github/workflows/music-verify.yml` 清单 20→21 文件（加 `test/music_playlist_page_test.dart`）。
6. 文档：`../后续功能详细计划-2026-12-22.md` P1 歌单/收藏 → 已完成；`../交接文档-2026-12-22-深夜.md` 新建；`D:/flutter-install/verify/RUNBOOK.md` 追加 §13。

### 验证结果

- `flutter analyze --no-pub`：No issues found；改动 Dart 文件 `dart format --output=none --set-exit-if-changed` 0 changed；`git diff --check` 干净。
- 合并 21 个测试文件 **449 项全过**（58s；含 store 78、library page 30、playlist page 23、lyrics store 30、lyrics sheet 29、picker 61、metadata fixtures 11、app l10n 6 等）。
- APK（本地镜像 env，Kotlin 编译通过）：
  - 最终 `playlist2` 普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-playlist2-20261222.apk`（108,842,545 B，sha1 `32d6272e009152b9705b14e30b9347f553a0a213`）
  - 最终 `playlist2` 共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-playlist2-20261222.apk`（108,842,553 B，sha1 `43d449d1810aa380ca5a0f649a97c6c4b02d9786`）
  - 首轮 `playlist` 包：普通 108,840,193 B sha1 `e7d5c379709fbbc7b6394f65c221b2d2ecc46ed0`；共存 108,840,829 B sha1 `b6171f713df0918e868350207fd5bca3c215c1b0`（保留作对照）。
- 模拟器实机（`emulator-5554`，`music_verify2`）第一轮 `playlist` 包 12/12 PASS（证据 `lyrics?` 无，前缀 `pl_*`）：安装 `-r` 旧 15 首/4 lrc/播放条保留；歌单空态；收藏（心形↔取消、计数、详情播放、无菜单、移除）；新建 `Commute`/`Night`（空名禁用确定）；长按加入（已加入 1 首 / 已在歌单中）；新建 `Work` 并自动加入；添加歌曲面板（已在歌单禁用、多选加入 2 首 → 3 首、移除）；播放全部与 `dispatch next` 顺序；拖拽重排 → `force-stop` 重启后顺序保持且播放队列按重排后歌单顺序（ogg meta→测试歌曲A）；重命名 `Commute→Commute2`、删除确认取消/确认后返回列表；删除曲目级联从收藏/歌单清理并删音频文件；内嵌歌词面板回归正常；共存包冒烟 + 两包并存；logcat/app.log 无异常。无功能性 bug。
- 第二轮 `playlist2` 包针对性复验（证据前缀 `pl2_*`）：1–4 PASS——安装 Success、旧数据（我的收藏 0/Night/Work 1、14 首）保留、歌词面板正常；`Work` 详情移走 aac 文件后行不可点/「文件不可用」清晰可读/播放全部隐藏/还原恢复，底部 inset 实测最后一行移除钮距屏底 126px 在手势条上方；`Night` 添加歌曲先勾 aac 后勾测试歌曲A → 详情顺序 `[aac tone, 测试歌曲A]`（按勾选顺序）；拖拽重排 → 强杀重启保持 → 播放全部/next 按歌单顺序。5–7 PASS——删曲级联（歌曲 tab 删 aac tone → Work/Night 中消失、aac 文件删除，`files/music` 13 个音频）；共存包 playlist2 冒烟（安装/启动/音乐与歌单页/force-stop 后两包并存/普通包正常）；日志（logcat 34,248 行无 FATAL/ANR/E flutter/RenderFlex overflow/Unhandled；app.log 无 `[E]`/Exception；Native Heap 15,164 KB、TOTAL PSS 760,214 KB）。

### 遗留 / 注意

- 计划 §4（EQ / 频谱）尚未开始。
- 已知限制：详情页缺失文件仅进入/`store.changes` 时同步 `existsSync` 检查（大歌单在 UI 线程，后续可异步/回前台刷新）；`onReorder` deprecated 迁移注意；详情页四主题×亮暗矩阵未单独跑（颜色均取 `HomePalette`，已测 320/768/1280 宽度与墨水屏）；`embeddedInShell` 未用；英文计数用 `song(s)`。
- 模拟器已在收尾时关闭（`adb devices` 为空）；AVD 数据保留：playlist2 普通包（曲库 13 首、4 个 `.lrc`；歌单 我的收藏 0 / Night 1（测试歌曲A）/ Work 0）、共存包 `playlist2` 已安装 stopped。重启命令见交接文档 §4 / RUNBOOK。

---

## 2026-12-22（晚）P1 歌词接入：LRC 面板 + 内嵌/外挂歌词导入 + 数据层与选择器加固

### 结论 / 决策

- 按 `../后续功能详细计划-2026-12-22.md` §2 把已落地的 LRC 解析器（`music_lyrics.dart`）与 `MusicTags.lyrics` 接入完整链路：**导入写盘 → 数据层加载 → 歌词底部面板高亮/自动滚动/点击跳转 → 原生/跨平台导入外挂 `.lrc` → 删除清理**。
- 先冻结跨模块契约（`D:/flutter-install/verify/lyrics-integration-contract.md`），4 个子代理按文件所有权并行（数据层 / 原生+Dart 选择器 / 歌词面板+页面+l10n / fixtures），各自限时并每 ~10 分钟回报进度，主会话合并门禁 + 构建 + 实机验证 + 独立对抗审查（4 个只读审查子代理）。
- 数据层：`MusicTrack` 新增 `lyricsPath`（默认 `''`，旧记录 `fromMap` 兼容）；导入内嵌歌词写 `music/lyrics/<id>.lrc`（UTF-8 ≤512 KiB，失败只记日志、清理半成品，不阻断导入）；`remove` 防越界删除歌词并一并清理；新增 `MusicLibraryStore.attachLyricsText`（安全覆盖：临时文件+备份回滚，`box.put` 失败恢复旧歌词）；`importSources`/`attachLyricsText`/`remove`/`updateDuration` 统一 `_serialize` 串行队列（`remove`/`updateDuration` 队列内重读最新记录，避免幽灵曲目/孤儿歌词/丢 `lyricsPath`）。
- 新 `MusicLyricsStore`：LRU 8 条加载缓存（优先库中最新记录）、`attachBytes`/`attachText`/`importSidecar`、`invalidate` + `changes`；`normalizeLyricsMatchKey`/`matchLyricsTracks` 匹配规则：歌词键只归一一次，sourceName 只去扩展名一次、标题不去扩展名/不切目录，避免 `Dr.lrc`↔`Dr. Dre`、`01.lrc`↔`01.晴天.mp3`、`DC.lrc`↔`AC/DC` 等假阳性；文件名命中优先，其次标题，唯一命中自动绑定，否则弹选曲对话框。
- 原生 `MusicPickerPlugin.pickLyrics`（通道 `fqapp/music_library`，经 `DocumentPickerBridge` 标准桥接，8 KiB 缓冲流式读 ≤512 KiB、`LYRICS_TOO_LARGE`/`READ_FAILED`/`PICKER_BUSY`/`NO_ACTIVITY`/`PICKER_UNAVAILABLE`、`Outcome.release()` 恰好一次、detach 取消不回调、与 `pickAudio` 双向互斥）；`buildLyricsPickerIntents` MIME 为 `text/plain`、`application/lrc`（**Android 16 MediaStore 对 `.lrc` 的实际 MIME**）、`application/octet-stream`，单选、READ 授权、OPEN_DOCUMENT→GET_CONTENT 回退。Dart `MusicPicker.pickLyrics`：Android 走通道，非 Android 用 `file_selector`（`uniformTypeIdentifiers: ['public.plain-text']` + `extensions: ['lrc','txt']`，`chooserTitle` 透传 label/confirmButtonText，异常统一 `READ_FAILED`）。
- UI：新 `lib/pages/music_lyrics_sheet.dart` 底部面板（`ConstrainedBox(maxWidth: 640)`，`showModalBottomSheet` 打开）；同步歌词当前行 18/w600/`palette.ink`、其余 14.5/w400/`palette.muted`，`Scrollable.ensureVisible` 跟随高亮行（墨水屏/禁用动画 `Duration.zero`），点击行 `player.seek(timestamp)`（空行/负时间不跳），`Semantics(selected/button)` 读屏可辨；纯文本歌词静态展示不滚动不跳转；加载态静态文案、空态 + 导入按钮；加载/空态可滚动，320/768/1280dp 与矮视口/大字号不溢出。**面板内联反馈条**（key `music-lyrics-feedback`，4 秒自动消失）替代被 modal bottom sheet 遮挡的 SnackBar（`LYRICS_TOO_LARGE`/解析空/空曲库/曲目不存在/跨曲导入成功/当前曲导入成功均可见）。
- 播放入口：`_MusicPlayerBar` 封面+标题区包 `InkWell`（`music-open-lyrics`，语义「歌词」），点击弹出面板；`MusicLibraryPage._import` 在桌面/iOS 导入成功后自动检测源文件同目录同名 `.lrc` 并 `importSidecar` 外挂（Android 暂存路径不触发）。
- l10n：三语 ARB + 手写 `app_localizations.dart` 新增 11 个 key（`musicLyricsTitle`/`Close`/`Empty`/`Loading`/`Import`/`ImportFailed`/`PickTrack`/`Imported`/`TooLarge`/`LibraryEmpty`/`TrackMissing`），三份 ARB 共 77 key 一致。
- fixtures：新增真实音频 `test/fixtures/music/flac_lyrics.flac`（248,748 B，Vorbis `lyrics`）、`id3v23_lyrics.mp3`（160,916 B，手工拼接 ID3v2.3 `USLT` UTF-8）、`m4a_lyrics.m4a`（165,466 B，`©lyr`），内嵌同一 327 B 中文同步 LRC（`[ti:测试歌曲]`、多时间戳行、8 句/9 行）；`music_metadata_fixtures_test` 追加断言（7→11 项）。
- 对抗审查（数据/原生选择器/UI/契约 4 个只读子代理）确认问题已全部修复并补测：数据层 4 项（匹配假阳性、覆盖写失败丢旧歌词、`attachLyricsText`↔`remove` 竞态、`updateDuration` 丢 `lyricsPath`）+ 真实 fixtures 导入端到端测试；选择器（`application/lrc` MIME 使 `.lrc` 可选、iOS UTI/`chooserTitle`/`ArgumentError→READ_FAILED`、测试语义修正）；UI（SnackBar 被遮挡→面板内联反馈、空曲库/曲目缺失文案、矮视口滚动、高亮行语义、真实 Store 写盘→刷新测试、e-ink 主题用例、桌面/iOS 同目录 `.lrc` 自动匹配接线）。
- 已知限制/残留：`pickLyrics` 无独立取消 API（仅 detach/进程结束时释放；异常 provider 阻塞读会占住 busy，正常本地 provider 不触发）；原生新增 ~240 行无 Kotlin 单测（依赖构建 + 模拟器实测兜底）；桌面/iOS 同目录 `.lrc` 仅 widget 测试（真实 Windows/macOS/iOS 设备未跑）；共存包同时运行时后端端口 18921 被占用会回退 18922，首次冷启动偶发 15s 启动超时（点重试恢复）——既有共存环境问题，非歌词改动。

### 完成

1. 数据层：`lib/services/music_library_store.dart`、新 `lib/services/music_lyrics_store.dart`、`test/music_library_store_test.dart`（35→54）、新 `test/music_lyrics_store_test.dart`（30）。
2. 选择器：`android/.../MusicPickerPlugin.kt`（+`pickLyrics` 等 217 行）、`DocumentPickerActivity.kt`（+`buildLyricsPickerIntents`）、`lib/services/music_picker.dart`（+`MusicLyricsPick`/`pickLyrics` 等）、`test/music_picker_test.dart`（41→61）。
3. UI/l10n：新 `lib/pages/music_lyrics_sheet.dart`、`lib/pages/music_library_page.dart`、4 个 l10n 文件、新 `test/music_lyrics_sheet_test.dart`（29）、`test/music_library_page_test.dart`（16→19）。
4. fixtures/CI：3 个真实音频 fixtures + `test/music_metadata_fixtures_test.dart`（7→11）；`.github/workflows/music-verify.yml` 测试清单 18→20 文件（加 `music_lyrics_store_test.dart`、`music_lyrics_sheet_test.dart`）。
5. 文档：`../后续功能详细计划-2026-12-22.md` 执行状态 P1 歌词 → 已完成；`../交接文档-2026-12-22-晚.md` 新建；`D:/flutter-install/verify/RUNBOOK.md` 追加 §12 歌词接入验证流程。

### 验证结果

- `flutter analyze --no-pub`：No issues found；12 个改动/新增 Dart 文件 `dart format --output=none --set-exit-if-changed` 0 changed；`git diff --check` 干净；新 fixtures 命中 `.gitattributes` binary。
- 合并后 20 个测试文件 **391 项全过**（46s；含 `music_library_store_test` 54、`music_lyrics_store_test` 30、`music_lyrics_sheet_test` 29、`music_library_page_test` 19、`music_picker_test` 61、`music_metadata_fixtures_test` 11、`app_localization(s)_test`）。
- 最终 APK（本地镜像 env，Kotlin 编译通过）：
  - 普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-lyrics2-20261222.apk`（108,779,205 B，sha1 `75f3f0e631158e6db6823589e33231a2b5a83fbc`）
  - 共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-lyrics2-20261222.apk`（108,779,213 B，sha1 `e3f6cc992b1fdce65512e196a57619a601b623cc`）
  - 首轮验证包 `lyrics-20261222`（无 MIME/内联反馈修复）：普通 sha1 `2e55c18c74888f02a0ae5e0c8e82e77143b8d42b`、共存 `8bcab6d4afcb3c1b17ed66a46d5cec5a314efd8b`，保留作对照。
- 模拟器实机（`emulator-5554`，`music_verify2`）第一轮（lyrics 包）：安装 `-r` 旧数据 12 首保留；三格式内嵌歌词导入写 `lyrics/<id>.lrc`（327 B）且暂存目录空；面板高亮与 `[00:10][00:15]` 多时间戳行对齐（1s→行0、7s→行2、13s→行4/5）；点击「钢琴声在耳边盛开」`media_session position=12565ms`（目标 12.5s）；无匹配弹「选择歌曲」并可选曲写入；删除曲目对应音频+`.lrc` 清理、其他保留；共存包冒烟；`.lrc` 曾被 DocumentsUI `enabled=false` 挡住（MIME 问题）与 SnackBar 被面板遮挡（已修）。
- 第二轮实机（lyrics2 包，16:14–16:34）：`install -r` 成功旧数据 14 首保留；`PickActivity acceptMimes=[text/plain, application/lrc, application/octet-stream]`，`lyrics_demo_track.lrc`/`long_lyrics_track.lrc`/`empty_lyrics.lrc`/`oversize_lyrics.lrc` 均 `enabled=true` 可选（音频仍 disabled）；导入 `lyrics_demo_track.lrc` 面板刷新 8 行 + 内联反馈「歌词已导入」可见并 ~4s 消失、`files/music/lyrics/<id>.lrc` 349 B UTF-8 正确；空 `.lrc` → 内联「导入歌词失败：暂无歌词」，594 KB `.lrc` → 原生 `LYRICS_TOO_LARGE` + 内联「导入歌词失败：歌词文件过大」（均无新文件写入）；40 行长歌词自动滚动（2s 高亮第02行/视口 01–18；25s 第17行/08–26，第01行已滚出；50s 第34行/23–40）且 dump `selected="true"` 随播放移动（第04→第19→第36行）；删除长歌词曲目后对应音频与 `.lrc` 删除、其余 4 个 `.lrc` 保留；共存包 lyrics2 安装启动/音乐页空态正常/两包并存/普通包仍正常（本轮未触发冷启动超时）；logcat 无 FATAL/ANR/E flutter/overflow，app.log 无 `[E]`/Exception；普通包 TOTAL PSS 731,582 KB、Native Heap 25,635 KB。证据：`D:/flutter-install/verify/{shots,dumps}/lyrics_*` 与 `lyrics2_*`。

### 遗留 / 注意

- 计划 §2 外的后续功能仍未开始：歌单/收藏（§3）、EQ/频谱（§4）。
- 桌面/iOS 同目录 `.lrc` 自动外挂仅有 widget 测试，真实桌面/iOS 设备未跑；歌词 picker 无独立取消/超时 API（异常 provider 长时间阻塞的极端情况未处理）。
- 共存包同时运行时后端 18921 端口占用回退 18922 + 首次冷启动 15s 超时偶发（点重试恢复），属既有共存环境问题，后续可评估端口探测/超时余量。
- 模拟器当前仍在运行（普通包前台本地音乐，15 首/4 个 `.lrc`；共存包已安装 stopped；测试资产在 `/sdcard/Download/music-test/`）；需要时 `adb emu kill`。

---

## 2026-12-22 P0 导入链路加固 + 手尾功能落地 + 模拟器全流程验证

### 结论 / 决策

- 按 `../后续功能详细计划-2026-12-22.md` 的 P0 主线完成：Android 导入从 `file_selector_android`（整文件入内存、singleTask 丢回调风险）迁到 `DocumentPickerBridge` + 原生 `MusicPickerPlugin` 流式暂存（64 KiB 缓冲、字节级进度、可取消、格式白名单、失败回滚）；iOS/桌面保留 `file_selector` 并共用格式白名单与 store 校验。
- 手尾 §5.1/§5.2 同步完成：音乐通知大图支持应用私有目录 `file://` 封面，音乐通知动作文案改为「上一首/下一首」（听书「上一章/下一章」不变），本地封面同时写入 `METADATA_KEY_ALBUM_ART`。
- §5.4 补曲目行 `Semantics(selected:)` 与高亮语义测试；歌词 groundwork 完成：纯 Dart `music_lyrics.dart` LRC 解析器 + `MusicTags.lyrics` 内嵌歌词解析（ID3 USLT/ULT、FLAC LYRICS/UNSYNCEDLYRICS、MP4 ©lyr），尚未接入 UI/store。
- 第 5 个底部 tab 内嵌页实测发现底部留白过大（dock 预留重复计算），已改为 `MediaQuery.removePadding(removeBottom: embedded)` + `music-dock-clearance`（`padding.bottom + 8`）并在模拟器复验通过。
- 独立对抗审查发现 6 类问题（大文件写入失败可能挂起、Windows 磁盘满错误归因、文件选择器过滤丢失 oga、多文件复制进度回退、并发 token 边界、取消按钮在非原生阶段无效、Semantics 标题重复、SnackBar 名称过长），已逐一修复并补测试（主要问题聚焦 92/92 通过），全量 22 文件 **304 项全过**。
- 收尾复审（4 个并行子代理：原生审查、歌词/测试审查、格式矩阵实测、RUNBOOK/计划文档）结论均已完成并修复：歌词 `parseFile` 截断落在 UTF-8 多字节字符中间时不误走 GBK 回退、补 `UNSYNCED_LYRICS`；原生 `sanitizeName` 超长时保留扩展名、写侧 ENOSPC/EDQUOT/EROFS/EFBIG 与 rename 失败归因为 `storage`；CI 测试清单补入 `native_player_test.dart`。格式矩阵 6 种（aac/opus/m4b/mp4/ogg/wav）实测全部 PASS。
- 最终 APK（含全部 P0 + 两轮审查修复，版本 `p0review`）：普通包 `D:/flutter-install/apk/novel-sound-music-debug-arm64-1.0.207-p0review-20261222.apk`（108,682,521 B，sha1 `ba3f40dc6b94d6ace5d16f33dc6426b7f60a581a`）；共存包 `D:/flutter-install/apk/novel-sound-music-coexist-debug-arm64-1.0.207-p0review-20261222.apk`（108,682,529 B，sha1 `4dbb96db38de82e65b0a1f5c8778628f7f590d81`）。`p0final` 为原始提交验证包，`p0review` 为收尾复审修复后的重打包。

### 完成

1. **Android 原生导入（`android/app/src/main/kotlin/com/fqapp/fqapp/`）**
   - 新 `MusicPickerPlugin.kt`：通道 `fqapp/music_library`（`pickAudio`/`cancelImport`/`discardStaged`/`supportedExtensions`）+ `fqapp/music_library/import_progress`；`DocumentPickerBridge` 经 `standard` `DocumentPickerActivity` 发系统选择器，onActivityResult 后 `ioExecutor` 上 64 KiB 流式复制 content URI → `cacheDir/music_pick_stage/<token>-<seq>.part`，`fd.sync()` 后原子 rename 为 `.audio`；256 KiB/100ms 限流进度、取消（关流 + AtomicBoolean）、24h 暂存清扫、`StatFs` 空间上限、文件名清洗、`Outcome.release()` 全路径只调一次、detach 鲁棒。
   - `DocumentPickerActivity.kt` 新增 `buildAudioPickerIntents()`：`ACTION_OPEN_DOCUMENT` → `ACTION_GET_CONTENT` 回退，`audio/*` + `application/ogg`，多选、READ 临时授权、不加 `application/octet-stream`。
   - `MainActivity.kt` 注册插件。
2. **Dart 导入链路**
   - 新 `lib/services/music_formats.dart`：白名单 mp3/flac/m4a/mp4/m4b/aac/ogg/oga/opus/wav，`canonicalAudioExtension`（oga→ogg）、`isSupportedAudioName`、`displayExtension`。
   - 新 `lib/services/music_picker.dart`：`MusicPicker` 抽象 + `AndroidMusicPicker`（客户端 token、cancelImport、discardStaged、EventChannel 进度映射）+ `FileSelectorMusicPicker`（非 Android）+ `mergeImportProgress`（原生复制 0–60% + store 0–40% 合并，多文件按 done/total 不回退）。
   - `lib/services/music_library_store.dart`：`MusicImportResult{imported, skipped, failures}`、`onFileProgress`（>1 MiB 走 dart:io 分块复制，默认约 64 KiB 块，每 256 KiB/100ms 上报字节，失败 close 不挂起）、白名单校验 + 规范扩展名、磁盘空间/读取失败归因、`_importTail` 并发互斥保持。
   - `lib/pages/music_library_page.dart`：可注入 `picker/player/store`；新 `_import` 接原生 outcome、失败/不支持/取消汇总 SnackBar、进度条、取消按钮（原生选择/复制阶段显示，store 阶段隐藏）、`finally` 清理暂存；内嵌 dock 间距修复；行 `Semantics(selected:)` 且避免重复 label；拒绝名单最多 3 个名称。
   - l10n 新增 7 个 key（三语 ARB + 手写 `app_localizations.dart`）。
3. **通知栏与歌词 groundwork**
   - `lib/services/music_player.dart` `_syncForeground()` 传 `coverUrl: Uri.file(coverPath).toString()` + `music: true`；`NativePlayer.startListenForeground` 新增 `music` 参数（默认 false，听书不变）；`NativePlayerPlugin` 写 `EXTRA_MUSIC`。
   - `ListenKeepAliveService.kt`：`decodeCover` 分流本地 `file://`（限定 `filesDir`、canonical 路径校验、inSampleSize=2）与 http(s)；`ensureCover` 先于通知构建清理旧封面；`isMusic` 选择 `listen_prev_track/listen_next_track`（上一首/下一首），strings.xml 新增两条、旧字符串不变。
   - `lib/services/music_lyrics.dart`：LRC 解析（多时间戳、offset、UTF-8/UTF-16/GBK 编码探测、二分查找当前行、永不抛异常、512 KiB 截断时裁掉不完整 UTF-8 尾序列避免误走 GBK 回退）+ 9 个 fixtures + 33 项单测。`lib/services/music_metadata.dart`：`MusicTags.lyrics` + ID3 USLT/ULT、FLAC LYRICS/UNSYNCEDLYRICS/UNSYNCED LYRICS/UNSYNCED_LYRICS、MP4 ©lyr 解析（64 KiB 上限、永不抛异常；BOM/空白语义见文档注释）+ 15 项新单测。尚未接 UI/store。
4. **测试与 CI**：新增 `music_formats_test`（17）、`music_picker_test`（41）、`music_lyrics_test`（33）；改写 `music_library_store_test`（35）、`music_library_page_test`（16），metadata +15、player +1、tab-nav 内嵌断言；`.github/workflows/music-verify.yml` 测试清单 14→18 文件（含 `native_player_test.dart`）。
5. **对抗审查修复**：`_copyWithProgress` 去掉 `flush()` 避免异步写失败死锁；Windows ENOSPC 39/112；`FileSelectorMusicPicker` filter 保留 oga；多文件复制进度按 `done/total`；取消按钮仅在 `copying/picking` 阶段显示；Semantics 不重复标题；SnackBar 名称截断。
6. **收尾复审修复**（`review-native` / `review-lyrics-tests`）：
   - `MusicPickerPlugin.sanitizeName` 超长（>240 字符）截断时保留扩展名（只截 stem，stem+ext ≤240），避免合法音频因扩展名被切掉而被判 `unsupported`。
   - `MusicPickerPlugin` 复制失败归因：读取/打开失败仍为 `read_failed`；写入/同步/rename 的 `ErrnoException`（ENOSPC/EDQUOT/EROFS/EFBIG）或含 `no space`/`disk full`/`quota`/`enospc` 的异常与 rename 失败归为 `storage`，页面显示存储不足文案。
   - `music_lyrics.parseFile` 截断尾部不完整 UTF-8 字节；`music_metadata` Vorbis 键补 `UNSYNCED_LYRICS`；workflow 测试清单补 `native_player_test.dart`。
   - 说明：CI 工作流只跑 `flutter analyze`/`flutter test`，不编译 Android Kotlin；原生改动靠本地 `flutter build apk` 与模拟器验证兜底。

### 验证结果

- `flutter analyze --no-pub`：No issues found；`git diff --check` 干净；`format_all.sh --check --since 2f4254af` 17 files 0 changed（改动 Dart 文件直接 `dart format --set-exit-if-changed` 0 changed）。
- 全量 23 个测试文件 **339 passed**（含 `native_player_test.dart`，54s）；审查修复后聚焦 3 文件 92/92 通过，歌词/metadata/native_player 聚焦 116 passed。
- 普通/共存 APK 均构建成功（Kotlin 编译通过），最终 `p0review` 包见上；格式矩阵 6 样本实测 PASS（`p0c_*` 证据）。
- `p0review` 新包在模拟器快速冒烟：普通包覆盖安装、启动、切到「本地音乐」曲库 11 首完好；通过原生选择器导入未入库的 `id3v24_utf8.mp3` → SnackBar「已导入 1 首」，新文件落盘 `files/music/music_1797920179200025_cf7c6.mp3`（64,686 B），`cache/music_pick_stage/` 为空，logcat 无 FATAL/ANR；共存包安装启动进程存活，系统同时存在 `com.fqapp.fqapp` 与 `com.fqapp.fqapp.mod`。证据 `D:/flutter-install/verify/dumps/p0review_*`。
- **模拟器端到端（`emulator-5554`，普通包）**：
  - 第 5 个 tab 内嵌留白：播放器白条底 y=2147、dock 胶囊顶 y=2169，间隙 21px≈8dp（修复前白条 1404–1919 + 灰区约 95dp）。
  - 原生多选导入 `flac_meta.flac` + `plain_tone.mp3`：SnackBar 计数正确、文件与封面落盘、`sourceName` 保留原名；前台 Activity 确认为 `com.fqapp.fqapp/.DocumentPickerActivity`。
  - 大文件 `large_60m.flac`（61,260,502 B）：导入成功，内存 Native Heap 23.2→26.6 MB、TOTAL PSS 895→868 MB，进度截图 `p0_2b_prog1/2.png`，无 ANR/崩溃。
  - 重复导入：不新增文件（`dumps/p0_2c_files.txt`）；取消：多选 `aac_tone.aac` + 377MB FLAC，0.9s 时点取消 → SnackBar「已导入 1 首 / 已取消，已导入 1 首」，未完成文件不入库、暂存目录为空（`p0b_2d2_*`）。
  - 不支持格式：`sample.wma`/`sample.ape` 在 DocumentsUI 可见；选 `sample.wma` → SnackBar「不支持的格式：sample.wma」，无新文件入库（`dumps/manual_2e_selected.xml`、`shots/manual_2e_unsupported.png`）。
  - 通知：带封面曲目通知大图 `BITMAP 120x120`、动作「上一首/暂停/下一首/关闭」、媒体卡片显示封面；无封面曲目 `largeIcon=null`、无残留、动作仍为上一首/下一首（`p0b_2g_*`）。
  - `dispatch next/previous` 中途播放态：media_session 从 测试歌曲A → 测试歌曲C → 测试歌曲A，均 PLAYING 且 metadata 正确（`p0b_2h_*`）。
  - 格式矩阵（`verify-format-matrix`，最终包）：`aac_tone.aac`、`m4b_tone.m4b`、`mp4_tone.mp4`、`ogg_meta.ogg`、`opus_tone.opus`、`wav_tone.wav` 全部导入成功且 PLAYING、metadata 正确，队列播完停在末曲；无 FATAL/ExoPlayer 错误（`dumps/p0c_*`）。
  - logcat 无 FATAL/ANR/E flutter（uiautomator 子进程除外）。
- 证据：`D:/flutter-install/verify/shots/` 与 `dumps/` 下 `p0_*`、`p0b_*`、`p0c_*`、`manual_*` 前缀文件。

### 遗留 / 注意

- 歌词解析与 LRC 解析器已就绪但**尚未接入 UI/store**（`MusicTrack` 无 lyricsPath、无歌词面板）；歌单/收藏、EQ/频谱未实施；按计划后续推进。
- 格式矩阵 6 种全部实测 PASS；`sample.ape` 内容是改名 MP3，只验证拒绝链路（wma/ape 均由拒绝提示覆盖）。
- 模拟器保持运行（普通包停在曲库页，共存包已安装但已停止，均不冲突）；共存包未真机验证（上一版真机验证已通过；本版与普通包在同一构建环境产出，仅包名/标签不同）。
- 收尾 4 个子代理（`review-native`、`review-lyrics-tests`、`verify-format-matrix`、`docs-runbook-plan`）均按时回报并完成；此前的 429 限额问题由模型切换解决。
- 下个工作日入口：`../后续功能详细计划-2026-12-22.md` 的歌词 UI/store 接入、歌单/收藏、EQ。

---

## 2026-12-21（深夜）第 5 个底部 tab「本地音乐」上线 + 明日功能详细计划

### 结论 / 决策

- 第 5 个底部导航 tab（本地音乐，逻辑索引 4，dock 标签「音乐」/「音樂」/Music）已实现并接入全部导航形态：Wenku GlassDock、经典、极简、主题包 dock、平板 NavigationRail、桌面 DesktopAppFrame 侧栏。
- `MusicLibraryPage` 新增 `embeddedInShell`（默认 false）：作为根壳层 tab 时隐藏返回按钮，并在非 Windows、非平板的移动端底部预留 `DockLayout.scrollPaddingOf(context) - 24` 的 dock 间距；从设置页/我的页 push 进入的旧路径保持不变。
- `AudioFloatingRouteScope` 在 tab 4 隐藏；`showDrama` 关闭时逻辑 4 ↔ 显示 3 的映射沿用既有规则自动成立。
- 测试全部更新并新增 `test/music_tab_navigation_test.dart`（13 项）；`flutter analyze --no-pub` 零 issue，回归批次 26 个测试文件 278 项全过，格式门禁通过。
- 明日及后续功能的详细计划已写入外层仓库 `QQJT/后续功能详细计划-2026-12-22.md`（1232 行：导入链路加固、歌词、歌单/收藏、频谱/EQ、手尾项、依赖图与并行代理分工）。
- 今日收尾时未重新构建 APK、未启动模拟器/真机验证第 5 个 tab；独立对抗审查 Workflow 在产出结论前已按用户要求停止。均留到明天。

### 完成

1. l10n：新增 `navMusic` — zh `音乐` / zh_TW `音樂` / en `Music`；三份 arb + 手写 `lib/l10n/app_localizations.dart`（getter 与三套消息表）同步。
2. Docks：
   - `lib/widgets/shell_dock.dart`：第 5 项 `GlassDockItem(CupertinoIcons.music_note, l10n.navMusic)`；`_buildDock` 按可用宽度动态计算 `itemWidth`（clamp `[48, DockLayout.itemWidth]`）传给 `GlassDock`，360dp 窄屏 5 项不溢出，宽屏仍为 61.33。
   - `lib/widgets/classic_shell_dock.dart`：`_allItems` 追加 `(LucideIcons.audio_lines, '音乐')`；`showDrama=false` 保留 `[0, 2, 3, 4]`；`_dockMaxWidth = 90 × 5 + 8 = 458`；`_localizedLabel` 增加 `'音乐' => l10n.navMusic`。
   - `lib/widgets/minimal_shell_dock.dart`：5 项列表与隐藏映射同步。
   - `lib/widgets/theme_package_dock.dart`：图标 5 元组（filled / rounded / outlined 的 `music_note` 系），新增 `('music', ..., '音乐')` 项，`customIcons['music']` 槽位可用。
   - `lib/widgets/tablet_layout.dart`：`destinations` 追加 `(LucideIcons.audio_lines, '音乐')`，`indexes = [0, if (showDrama) 1, 2, 3, 4]`。
   - `lib/widgets/desktop_app_frame.dart`：`_destinations` 追加 `(icon: LucideIcons.audio_lines, label: '音乐')`。
3. `lib/main.dart`：`_buildTabChild` 新增 `case 4: const MusicLibraryPage(embeddedInShell: true)`；移动端 Stack 循环 `i < 5`；桌面 `LazyIndexedStack` 追加第 5 个 child；桌面/移动 `AudioFloatingRouteScope.configure(hidden: index == 1 || index == 4)`；注释更新为「其余页面」。
4. `lib/pages/music_library_page.dart`：新增 `const MusicLibraryPage({super.key, this.embeddedInShell = false})`；`embedded = embeddedInShell && !isWindowsDesktop && !TabletLayout.activeOf(context)`；AppBar `automaticallyImplyLeading: !embedded`；body Column 末追加 `SizedBox(height: DockLayout.scrollPaddingOf(context) - 24)`。
5. 测试：更新 `app_ui_navigation_test`（rootTab 循环 <5、隔离 `MusicLibraryStore.warmUp()`、2 个音乐 tab 用例）、`classic_shell_dock_test`（400 宽 itemWidth 72、宽屏封顶 458、拖拽/甩动阈值、语义 5 项）、`classic_profile_settings_ui_test`（五入口并点击音乐→4）、`theme_selection_test`（labels/selections/rounded 图标）、`shell_dock_glass_test`（隐藏短剧仍保留音乐）、`desktop_app_frame_test`（desktop-nav-tab-4）；新增 `test/music_tab_navigation_test.dart` 13 项（四类 dock × showDrama 真/假、经典 dock selectedIndex 4 高亮末项、TabletNavigation 5 目的与索引、MusicLibraryPage 内嵌无返回键 + 底部留白 vs pushed 有返回键无额外留白）；`.github/workflows/music-verify.yml` 测试清单加入新文件（13→14 个文件）。

### 验证结果

- `flutter analyze --no-pub`：No issues found（3.8s）。
- 回归批次 26 个测试文件 **278 passed**（1:40）：音乐 9 文件（player / metadata / fixtures / store / library_page / cover_ui / entry_points / page_theme / tab_navigation）+ 6 个修改过的壳层测试 + dock_eink_reveal / dock_shell_route_reveal / dock_auto_hide / renderer_capabilities / tab_swipe_area_pages / p0_startup_navigation / drama_page / app_localization / app_localizations / settings_home_reorg_visual / settings_visual_alignment。
- 子代理分段结果（均 0 fail）：classic_shell_dock 16、classic_profile_settings_ui 5、theme_selection 16、shell_dock_glass 7、app_ui_navigation 6、desktop_app_frame 8、music_tab_navigation 13。
- 格式：`scripts/format_all.sh --check --since fe079271` 通过（32 files, 0 changed）；另对 16 个改动/新增文件直接 `dart format --set-exit-if-changed` 0 changed。

### 遗留 / 注意

- 第 5 个 tab 尚未在模拟器/真机/新 APK 上实测；`build/app/outputs/flutter-apk/app-debug.apk` 仍是上一版（不含音乐 tab）。明天先重建 APK（普通 + 共存包）并验证 tab 切换、音乐内嵌布局与返回键行为。
- 独立对抗审查 Workflow 被提前停止，未产出结论；需要时可在明天重跑（脚本 `review-music-tab-wf_c50c76da-bbd.js`）。
- 后续功能计划见外层 `后续功能详细计划-2026-12-22.md`；本轮未实施其中任何功能。
- 模拟器按用户要求保持停止；后台无运行中的子代理或任务。

---

## 2026-12-21（晚）审查修复全部落地 + 模拟器端到端验证通过

### 结论 / 决策

- 凌晨记录的三类审查问题（player 13 / store 7 / metadata 5）已全部修复并补测试；新增封面缩略图 UI、恢复页面 widget 测试、CI 增加测试步骤。
- APK ABI 问题解决：`android/app/build.gradle.kts` 的 `packaging.jniLibs.excludes` 排除 `lib/x86/**`、`lib/x86_64/**` 后，x86_64 模拟器正确选 `arm64-v8a` 走 ARM 转译启动（primaryCpuAbi=arm64-v8a）。
- 新 APK 在 `emulator-5556` 上完成全流程复验：导入、播放、通知、暂停/恢复、末曲回零重播、远程 previous、强杀恢复、删除当前曲全部通过；旧包上的状态反相 / 末曲卡死 / 远程 UI 不同步均不再复现。
- 最终 APK：`build/app/outputs/flutter-apk/app-debug.apk`（108,797,005 B，sha1 `01b08002e590d4c92b1fdeaa51e70adb4c3668aa`，arm64-v8a + armeabi-v7a，本地镜像构建 26.6s）。

### 完成

1. 播放器 `lib/services/music_player.dart`（13 条）：末曲 completed → seek(0)+暂停+保存、`_completedHandled` 复位、`resume` 完成态先 seek 0；恢复 `startMs` 超界归零；create/play 失败释放失效 player 可重试、成功清 `_error`；远程动作补 `play`/`pause`/`interruptionPause`/`interruptionResume`；`stop()` 仅 owner 时停前景通知/清 handler，释放 player、停 10s timer、保存 position=0；`seek()` 防抖落盘+刷通知；`playing`/`duration` 事件刷新 `_syncForeground`（修复首次通知暂停态/00:00）；`playing` getter 统一为 `playWhenReady`；切歌/自动 next 成功后立即落盘；`restore` 按 track id 重映射索引；`stopIfTrack` 移除队列项（当前曲停止并保存删后队列）；catch generation 保护。新增 `MusicPlayer.forTesting()`。`test/music_player_test.dart` 3→12 项。
2. 解析器 `lib/services/music_metadata.dart`（5 条）：去重改保序 Set（消除 O(n²)）、`_decodeUtf16` 用 Uint16List、ID3v2.4 非 synchsafe 帧大小保守回退、MP4 64 位盒溢出防护、FLAC 超预算跳块继续；`_buildMp4` 的 `moovAfterMdat` 语义修正 + 真实文件 moov-after-mdat 测试。`test/music_metadata_test.dart` +5 回归（2 万值性能、v2.4、MP4 畸形、FLAC 大块、真实文件）。
3. 存储层 `lib/services/music_library_store.dart`（7 条）：导入失败清理 target/cover；`remove` 先文件后记录、音频路径必须位于音乐目录、删除失败保留记录并抛出、box 不可用抛 StateError 不动文件；`_musicDirectory` 失败不缓存；`_asInt` 兼容损坏数值；`importSources` Future 链互斥。`test/music_library_store_test.dart` 23→31 项（Windows 只读文件用例在非 Windows skip）。
4. 封面 UI `lib/pages/music_library_page.dart`：列表 44x44 圆角缩略图（cacheWidth 96，errorBuilder 回退原 Icon）、播放条 40x40 封面；新增 `test/music_cover_ui_test.dart` 2 项。
5. 页面 widget 测试 `test/music_library_page_test.dart` 抢救：根因是 fake-async zone 触发 Hive 写入卡死写锁、污染后续 setUp/tearDown；保留 6 个稳定用例（空态、列表、窄/宽屏不溢出、取消选择、重复导入提示、选择器失败），删 3 个（删除确认、导入写盘、已失效的错误态用例）。
6. ABI 与构建：`android/app/build.gradle.kts` 加 `packaging.jniLibs.excludes += listOf("lib/x86/**", "lib/x86_64/**")`（不加 abiFilters）。
7. CI：`.github/workflows/music-verify.yml` 新增 `Test music module` 步骤（显式 13 个测试文件：8 个 music + 5 个设置/本地化，`--concurrency=1 --timeout 60s --reporter compact`，缺文件即报错），push paths 增加 `test/**`。
8. 格式：`lib/l10n/app_localizations.dart` 一处格式化；`scripts/format_all.sh --check --since fe079271` 通过（20 files, 0 changed）。

### 验证结果

- `flutter analyze --no-pub`：No issues found。
- 音乐模块 8 文件 **92 passed**：store 31 / metadata 27 / fixtures 7 / entry 3 / player 12 / theme 4 / cover_ui 2 / library_page 6。
- 存量相关 6 文件 **37 passed**：settings_home_reorg_visual 5 / classic_profile_settings_ui 5 / settings_visual_alignment 10 / app_localization 4 / app_localizations 2 / audio_download_store 11。
- 模拟器旧包（5554，21:41–21:46）A–H 全流程通过，记录 4 个现象（3 个已在源码修复、新包复验通过）。
- 模拟器最终包（5556，21:52–22:09）：SAF 多选导入（需先 `MEDIA_SCANNER_SCAN_FILE` 让 DocumentsUI Downloads 根可见）、播放状态同步 PLAYING(3)+通知动作「暂停」、暂停/恢复 position=5515 续播、末曲播完 PAUSED/position=0 再播从头开始、`dispatch previous` 会话+UI 同步切到测试歌曲A、强杀后恢复暂停在 00:02 并从 2351ms 续播、删除当前曲释放播放器+清通知+删文件，全部通过；logcat 无 FATAL。

### 遗留 / 注意

- 新模拟器 DocumentsUI 的 Downloads 根依赖媒体扫描：`adb push` 后要对每个文件发 `MEDIA_SCANNER_SCAN_FILE`（或走设备存储根目录）才显示（5556 亲历，5554 前一轮已扫描过）。
- `dispatch next` 只在末曲结束态测过 no-op（预期），中途播放态未复测；列表行高亮未做语义断言。
- 通知动作文案沿用上游听书字符串「上一章/下一章」，非功能问题。
- 模拟器现状：5556 保留 1 首 测试歌曲A；5554 保留 2 首（测试歌曲C、plain tone）。
- 后续功能候选：歌单/收藏、歌词、频谱/EQ、第 5 个底部 tab、导入大文件迁 DocumentPickerBridge 流式读取（当前 file_selector 整文件进内存，仅小文件安全）。

---

## 2026-12-21（凌晨）并行收尾：测试补齐、元数据接入、首次 APK 构建与模拟器就绪

### 结论 / 决策

- 上一轮交接的 4 项设置页测试期望已更新（8→9 类，加入「本地音乐」），设置相关 3 个测试文件 20 项全过。
- 新增纯 Dart 元数据解析器（ID3v2.2/2.3/2.4、ID3v1、FLAC、M4A）并接入存储层：导入时自动填 title/artist/album，内嵌封面写到 `music/covers/`；第一版「按文件名推断」升级为「标签优先、文件名回退」。
- 曲库页与设置分类标题补全三语本地化（zh / zh_TW / en）：`settingsMusicTitle` + 18 个 `musicLibrary*` key。
- **首次成功构建 debug APK**：用本地 `D:\flutter\bin\cache\artifacts\engine\android-arm64\flutter.jar` 里的 `libflutter.so` 组了本地 Maven 仓库 `D:/flutter-install/flutter-mirror/`，`FLUTTER_STORAGE_BASE_URL=file:///D:/flutter-install/flutter-mirror` 绕开 `storage.googleapis.com` 慢下载（190 MB 引擎 jar 直连 20–600 KB/s，卡了 35 分钟）；构建只需 121.3s。
- 本机没有 MuMu；改用 Android SDK 官方模拟器（`emulator` 37.3.10 + `system-images;android-36;google_apis;x86_64`），WHPX 硬件加速，准备了两台无窗口实例：`music_verify`（emulator-5554）和 `music_verify2`（emulator-5556）。
- 「审查发现修复」与真机/模拟器全流程验证未做，留待明天。

### 完成

1. **测试与数据层**
   - `lib/services/music_library_store.dart`：可注入构造（`hive`/`directoryResolver`）；`MusicTrack.coverPath`（toMap/fromMap/copyWith 兼容旧记录）；导入时 `readMusicTags` 填标签 + 封面写 `covers/`（MIME 优先、魔数兜底、5MB 上限、失败只记日志不阻断）；删除时清理封面并校验路径在 covers 内。`test/music_library_store_test.dart` 23 项（标签/封面/损坏/旧记录等 11 项新增）。
   - `lib/services/music_metadata.dart`（新，约 1388 行）：`MusicTags` / `parseMusicTags(bytes)` / `readMusicTags(path)`，纯 Dart 无新依赖，永不抛异常，只按需读标签前缀+末尾 128B。`test/music_metadata_test.dart` 22 项 + `test/music_metadata_fixtures_test.dart` 8 项；fixtures 在 `test/fixtures/music/`（`.gitattributes` 已标 binary，约 429KB）。
   - 真实样本（ffmpeg 生成，源在 `D:/flutter-install/test-audio/`）：ID3v2.3/2.4、ID3v1、FLAC、M4A、OGG、WAV、无标签 + 封面。
2. **UI / 本地化 / 入口**
   - `lib/pages/music_library_page.dart`：全部用户可见文案走 `AppLocalizations`（zh 逐字不变），`_loadError` 改存原始错误按 locale 格式化，补 mounted 检查。
   - `lib/l10n/*`：`settingsMusicTitle`（本地音乐/本地音樂/Local Music）+ 18 个 `musicLibrary*` key（`{error}`/`{count}`/`{title}` 模板替换）。
   - 测试新增：`test/music_entry_points_test.dart`（3 项：经典我的/档案我的/设置分类入口）、`test/music_page_theme_test.dart`（4 项：四主题×亮暗、Windows 宽屏、墨水屏、空态）、`test/music_player_test.dart`（3 项：空队列、restore→toggle、playQueue clamp；仓库 PlatformChannels mock）。
   - 设置分类相关断言同步：`test/settings_home_reorg_visual_test.dart`、`test/classic_profile_settings_ui_test.dart`、`test/settings_visual_alignment_test.dart`（9 类 / 9 标题）。
3. **构建与验证环境**
   - debug APK：`build/app/outputs/flutter-apk/app-debug.apk`（108,797,621 B，arm64-v8a，含 libflutter.so / libfqapi_core.so），已 `adb install` 到 `emulator-5554`（primaryCpuAbi 显示 x86_64，见风险）。
   - 模拟器：SDK 包经腾讯镜像 32 线程下载（emulator 456MB 65s、系统镜像 1.9GB 125s）；AVD 在 `D:/flutter-install/avd`；Gradle wrapper 缓存目录修正为真实 hash 目录 `aca6g93cdtcf0oapcfka748qh`（原先 3f97… 不被识别）；构建自动补装 Android SDK Platform 34。
   - 测试素材：`/sdcard/Download/music-test/`（8 个音频，MediaStore 已索引）；adb 辅助脚本与 `RUNBOOK.md` 在 `D:/flutter-install/verify/`（screencap/ui_dump/tap_text/tap_desc/wait_text 等）。
4. **本轮实测结果**
   - `flutter analyze --no-pub`：No issues found。
   - 音乐模块 6 个测试文件共 62 项全过（store / metadata / fixtures / entry / player / theme）；设置相关 3 文件 20 项、l10n 2 文件 6 项通过（代理实测）。
   - APK 构建 `EXIT=0`，耗时 121.3s。
   - `test/music_library_page_test.dart`（并行代理产物）会挂起，已移到 `D:/flutter-install/pending/music_library_page_test.dart`，未提交、未纳入测试。

### 关键发现 / 待修复（明天优先）

**必须修（影响功能/稳定性）**
- `music_player.dart`（审查 13 条，2 high）：
  - high 末曲播完停在片尾：`_handleCompleted` 未 seek 0、`resume` 不检查 completed、`_completedHandled` 不重置 → 播完后再点播放无效。
  - high 冷启动恢复的 `positionMs` 接近/等于 duration 时 `create(startMs:)` 直接停在片尾；应加上界判断回 0。
  - medium：create/play 异常后保留失效 `_player` 无法重试、`_error` 不清；远程动作缺 `play`/`pause`/`interruption*`；`stop()` 无所有权判断会停掉听书通知；`seek()` 不落盘不同步通知；`playing/duration` 事件不刷新 `_syncForeground`（首次播放通知可能显示暂停态/00:00，Android 审计同结论）；`toggle` 用 `playWhenReady` 与 UI `playing` 不一致；切歌后 10s 内不落盘新状态；`restore` 过滤缺失 id 后索引错位；删除曲目后队列未更新（可在 `stopIfTrack` 里移除）；`stop` 未停 10s 定时器；catch 里 generation 保护缺失。
- `music_library_store.dart`（审查 7 条）：
  - medium 导入先写音频/封面到最终位置再写记录，失败或进程被杀会留下永久孤儿文件；`remove` 先删记录后删文件且吞异常、音频路径未做目录内校验、box 不可用时仍删文件。
  - low `_musicDirectory` 缓存失败的 Future；`fromMap` / `playbackState` 对非 num 字段 `as num?` 抛 TypeError；并发导入无互斥；`_titleFromName` 语义待确认。
- `music_metadata.dart`（独立审查 5 条）：
  - high `_splitTextValues`/`_appendUnique` 用 `List.contains` 去重为 O(n²)，恶意/异常标签可卡死 UI isolate（实测 8000 个值 84ms，按 16MiB 推算可达数十分钟）。
  - medium ID3v2.4 非 synchsafe 帧大小回退只覆盖高位被置位的情况；low MP4 64 位盒大小相加溢出、FLAC 预算命中直接 break 会丢后续 VORBIS_COMMENT、测试 helper `moovAfterMdat` 语义反了。
- **APK ABI（模拟器验证阻断）**：`--target-platform android-arm64` 的 APK 仍带插件引入的 `lib/x86_64/*.so`（但无 libflutter/libfqapi_core），x86_64 模拟器 `primaryCpuAbi=x86_64`，启动后进程不存在（疑似缺 so）。需打包排除 `lib/x86`、`lib/x86_64` 后再验证；真机 arm64 不受影响。
- **导入链路风险**：`file_selector_android 0.5.2+11` 在 `singleTask` 的 MainActivity 上直接 `startActivityForResult`（上游已为墨水屏 ROM 做 `DocumentPickerActivity` 桥接，音乐未走）；插件整文件读进内存（byte[]+Pigeon+cache 双读双写），大 FLAC 有 OOM/ANR 风险；扩展名会被 MIME 改写（.ogg→.oga 等）、`.ape` 实际不可选；Android 确认按钮是系统「Select」；AOSP 模拟器 DocumentsUI 实测可进可勾选，尚未在 app 内端到端验证。
- `test/music_library_page_test.dart` 挂起原因待查（疑似 pumpAndSettle/计时器/Hive I/O），草稿在 `D:/flutter-install/pending/`。

**待补**
- 格式：`scripts/format_all.sh --check --since fe079271` 曾报 4 个文件需要 `dart format`（`app_localizations.dart`、`music_library_page.dart`、`music_player.dart`、`music_metadata_fixtures_test.dart`），提交前重跑确认（fork 的 music-verify 只跑 analyze）。
- 封面 UI：`coverPath` 已落数据层，列表/播放条还未显示缩略图；`ape/wma` 等 Media3 1.4.1 不支持格式未在 UI 提示。
- 模拟器端到端验证（RUNBOOK 已写好，APK 已装但流程未跑）；第二台 `emulator-5556` 未推测试音频。
- CI：`music-verify.yml` 仍只跑 analyze，未加测试步骤。

### 下一步（明天）
1. 按上述清单修 player/store/metadata 三类问题（配测试），重跑音乐模块测试 + analyze + format。
2. 处理 APK ABI（排除 x86/x86_64），在 `emulator-5554` 上按 RUNBOOK 跑通「导入→播放→后台通知→切歌→强杀恢复」并截图留证；若重现 singleTask/SAF 问题再迁到 DocumentPickerBridge 流式导入。
3. 恢复/重写页面 widget 测试、补封面 UI 与 CI 测试步骤，最终更新文档并推送。

---

## 2026-12-20（晚）本机工具链搭建 + 首次全量测试

### 结论 / 决策

- Flutter 3.50.0 装到 **D 盘** `D:\flutter`，不占 C 盘；用户级 `Path` 追加 `D:\flutter\bin`。
- 引擎产物走 `FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`，但**不设 `PUB_HOSTED_URL`**：后者会把 `pubspec.lock` 里的 `url:` 全部改写成镜像地址，破坏与 CI 的一致性。实测 `flutter pub get --enforce-lockfile` 后 `pubspec.lock` 零改动。
- 验证顺序：`pub get` → `analyze` → 全量 `test` → debug APK。不出 release（本机无 keystore，release 会产出未签名包）。
- 本次**没有改任何业务代码**，只动工具链。

### 关键发现 / 踩坑

- **镜像限速才是瓶颈**：`storage.googleapis.com` 在本机几乎不可达（40 秒只拿到 6 MB）；`storage.flutter-io.cn` 单连接稳定 8.7 MB/s。为"加速"做的 12 路 range 并发全部卡在 0 字节；实测 6 路并发合计仍 8.3 MB/s，两个镜像叠加反而只有 5.0 MB/s。结论：本机出口约 68 Mbps 已跑满，**多线程下载无收益**，单连接续传（`curl -C -`）最快。
- Windows PowerShell 5.1 没有 `System.Net.Http.SocketsHttpHandler`（.NET Core 才有），写并行下载器要么用 `HttpClientHandler`，要么直接分段调 `curl.exe`。
- `flutter pub get` / `test` / `build` 都要求 **Windows 开发者模式**（插件符号链接），否则报 `Building with plugins requires symlink support.`；需要管理员写 `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock\AllowDevelopmentWithoutDevLicense=1`，普通权限进程只能弹 UAC。
- Gradle 9.5.0（200 MB）不必从 `services.gradle.org` 拉：wrapper 的 dists 目录名就是 `base36(MD5(distributionUrl))`，从腾讯云镜像下载后按 `gradle-9.5.0-all.zip` 放进该目录即可，会自动按 `distributionSha256Sum` 校验。
- 本机丢了 13 项测试的原因分布差异很大，见下节；先把「断言写死条目数」和「平台路径格式」分开，不要混在一起当同一个 bug。

### 完成

1. 环境就绪：Flutter 3.50.0 / Dart 3.14.0（`ab2912035e`，engine `371f77202a`）；Android SDK 补 `platforms;android-36`、`build-tools;36.0.0`、`ndk;28.2.13676358`、`cmake;3.22.1`，licenses 全部接受；JDK 17 沿用系统已有的 Temurin；Gradle 9.5.0 预置完成（SHA-256 `a3c4ba4a…` 与 wrapper 一致）。Visual Studio C++ 工作负载仍缺，只影响 Windows 桌面端。
2. `flutter pub get --enforce-lockfile`：通过，锁文件未变。
3. `flutter analyze --no-pub`：**No issues found**（25.7s），与 Actions `Music verify` run #3 结论一致。
4. `flutter test --no-pub` 全量：**5653 通过 / 9 跳过 / 13 失败**，耗时 6 分 41 秒；日志留在仓库外 `D:\flutter-install\test.log`。
5. 串行复跑（`--concurrency=1`）确认 13 项**不是并发抖动**，全部可复现。
6. 写了交接文档 `../交接文档-2026-12-20.md`（环境清单、校验值、复现命令、下一步）。

### 失败归因（已在基线提交上对照验证）

用 `git worktree add D:\flutter-install\baseline fe079271` 拉出基线，`pub get` 后串行复跑同一批文件，结论如下：

| 数量 | 用例 | 原因 | 归属 |
|---|---|---|---|
| 4 | `settings_home_reorg_visual_test`（3）、`classic_profile_settings_ui_test`（1） | 设置页从 **8 类变 9 类**（本次新增「本地音乐」），测试把分类名字与数量写死（`Expected: exactly 8 SettingsCategoryRow` / `Expected: [...8 个名字]`） | **本模块改动的直接后果**，需更新测试期望 |
| 1 | `library_cached_tab_test`「audio opens the original player…」 | 期望 `file://C:\Users\…`，实际 `file:///C:/Users/…`；**基线同样失败** | 本机 Windows 的 `Uri.file` 形态差异，既有问题 |
| 8 | `comprehensive_data_boundaries_test`（7）、`startup_prefs_failure_test`（1） | `pumpAndSettle timed out`；**基线同样失败 8/8** | 本机既有环境问题（Flutter 3.50 + Windows 主机），与本模块无关 |

9 项既有失败先不动；只有 4 项设置页断言是真需要改的。对照用的 worktree 已 `git worktree remove`，未提交任何东西。

### 未完成 / 风险

- **没出过 APK**，音乐模块的导入、播放、后台通知、切歌、重启恢复五个真实路径全部未验证。
- 9 项既有失败在本机挡不住 APK 构建，但会让「本地全量测试全绿」这个门禁在 Windows 上不可用；需要在本机忽略这 5 个文件，或在 CI（Ubuntu）上验全量。
- 仪器化/真机验证都没做；Windows 桌面端因缺 VS C++ 工作负载不可构建。

### 下一步

1. 更新设置页相关 4 项测试的期望（分类 8 → 9，加入「本地音乐」）。
2. `flutter build apk --debug --target-platform android-arm64`，装模拟器验证音乐五条路径。
3. 做 ID3v2 / FLAC 注释解析（纯 Dart），补歌手、专辑、封面。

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
