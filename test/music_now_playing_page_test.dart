import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter, Shader, TileMode, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart'
    show SemanticsAction, SemanticsActionEvent, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_now_playing_page.dart';
import 'package:fqapp/pages/music_playback_settings_sheet.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_appearance.dart';
import 'package:fqapp/services/music_desktop_lyrics.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics.dart';
import 'package:fqapp/services/music_lyrics_store.dart';
import 'package:fqapp/services/music_picker.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/music_spectrum.dart';
import 'package:fqapp/services/music_spectrum_style.dart';
import 'package:fqapp/services/renderer_capabilities.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/spectrum_visualizer.dart';

/// 1x1 透明 PNG，供自定义/封面背景落盘解码使用。
final Uint8List _testPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// 可驱动的 [MusicPlayer] 测试替身：位置 / 状态 / 队列能力手动设置。
class _FakePlayer extends ChangeNotifier implements MusicPlayer {
  @override
  final ValueNotifier<MusicSleepTimerState> sleepTimer =
      ValueNotifier<MusicSleepTimerState>(const MusicSleepTimerState.off());

  @override
  void setSleepTimerAfterCurrentTrack() {
    sleepTimer.value = const MusicSleepTimerState.endOfTrack();
  }

  @override
  void setSleepTimerFor(Duration duration) {
    sleepTimer.value = MusicSleepTimerState.duration(remaining: duration);
  }

  @override
  void cancelSleepTimer() {
    sleepTimer.value = const MusicSleepTimerState.off();
  }

  MusicPlaybackSettings _playbackSettings = const MusicPlaybackSettings();
  final List<MusicPlaybackSettings> playbackSettingsUpdates =
      <MusicPlaybackSettings>[];

  @override
  MusicPlaybackSettings get playbackSettings => _playbackSettings;

  @override
  Future<void> updatePlaybackSettings(MusicPlaybackSettings settings) async {
    playbackSettingsUpdates.add(settings);
    _playbackSettings = settings;
    notifyListeners();
  }

  _FakePlayer({
    MusicTrack? current,
    Duration position = Duration.zero,
    Duration duration = const Duration(minutes: 3, seconds: 20),
    bool playing = false,
    bool hasPrevious = false,
    bool hasNext = false,
  }) {
    _current = current;
    _position = position;
    _syncPositionTick();
    _duration = duration;
    _playing = playing;
    _hasPrevious = hasPrevious;
    _hasNext = hasNext;
  }

  MusicTrack? _current;
  Duration _position = Duration.zero;
  Duration _duration = const Duration(minutes: 3, seconds: 20);
  bool _playing = false;
  bool _hasPrevious = false;
  bool _hasNext = false;

  @override
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  void _syncPositionTick() {
    if (positionTick.value != _position) {
      positionTick.value = _position;
    }
  }

  final List<Duration> seeks = <Duration>[];
  int toggleCalls = 0;
  int nextCalls = 0;
  int previousCalls = 0;

  void setPosition(Duration position) {
    _position = position;
    _syncPositionTick();
    notifyListeners();
  }

  void setCurrent(MusicTrack? track, {Duration position = Duration.zero}) {
    _current = track;
    _position = position;
    _syncPositionTick();
    notifyListeners();
  }

  void setPlaying(bool value) {
    _playing = value;
    notifyListeners();
  }

  void setDuration(Duration value) {
    _duration = value;
    notifyListeners();
  }

  void setNavigable({bool? hasPrevious, bool? hasNext}) {
    if (hasPrevious != null) _hasPrevious = hasPrevious;
    if (hasNext != null) _hasNext = hasNext;
    notifyListeners();
  }

  @override
  MusicTrack? get current => _current;

  @override
  List<MusicTrack> get queue =>
      _current == null ? const <MusicTrack>[] : <MusicTrack>[_current!];

  @override
  Duration get position => _position;

  @override
  Duration get duration => _duration;

  @override
  bool get playing => _playing;

  @override
  bool get hasPrevious => _hasPrevious;

  @override
  bool get hasNext => _hasNext;

  @override
  Object? get error => null;

  @override
  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    if (tracks.isEmpty) return;
    _current = tracks[index.clamp(0, tracks.length - 1)];
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> toggle() async {
    toggleCalls++;
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> resume() async {
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> next() async {
    nextCalls++;
    notifyListeners();
  }

  @override
  Future<void> previous() async {
    previousCalls++;
    notifyListeners();
  }

  /// 非空时 [seek] 在更新位置前等待该闸门，用于模拟慢 seek。
  Completer<void>? seekGate;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    final gate = seekGate;
    if (gate != null) {
      await gate.future;
    }
    _position = position;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stopIfTrack(String id) async {
    if (_current?.id != id) return;
    _current = null;
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }
}

/// 内存曲库替身：不触碰 Hive / 磁盘，外观配置与背景图写入存内存。
class _FakeLibraryStore extends MusicLibraryStore {
  _FakeLibraryStore({
    List<MusicTrack> tracks = const <MusicTrack>[],
    this.styleConfig,
    this.backgroundConfig,
    this.vinylDiscConfigData,
  }) : _tracks = List<MusicTrack>.of(tracks);

  final List<MusicTrack> _tracks;

  /// 模拟曲目在列表中可见、但按 id 查询时已被并发删除。
  bool hideTracksFromById = false;

  Map<String, dynamic>? styleConfig;
  Map<String, dynamic>? backgroundConfig;
  Map<String, dynamic>? playbackStyleConfigData;
  Map<String, dynamic>? desktopLyricsStyleConfigData;
  Map<String, dynamic>? vinylDiscConfigData;
  Object? saveDesktopLyricsStyleError;
  Object? saveVinylDiscError;
  final List<Map<String, dynamic>> savedStyles = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> savedBackgrounds = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> savedPlaybackStyles =
      <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> savedDesktopLyricsStyles =
      <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> savedVinylDiscs = <Map<String, dynamic>>[];
  final List<({List<int> bytes, String extension})> savedImages =
      <({List<int> bytes, String extension})>[];
  String? nextSavedPath;
  Object? saveImageError;

  void replaceTrack(MusicTrack track) {
    final index = _tracks.indexWhere((item) => item.id == track.id);
    if (index >= 0) _tracks[index] = track;
  }

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  @override
  List<MusicTrack> tracks() => List<MusicTrack>.unmodifiable(_tracks);

  @override
  MusicTrack? trackById(String id) {
    if (hideTracksFromById) return null;
    for (final track in _tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  @override
  Map<String, dynamic>? lyricsStyleConfig() =>
      styleConfig == null ? null : Map<String, dynamic>.of(styleConfig!);

  @override
  Future<void> saveLyricsStyleConfig(Map<String, dynamic> config) async {
    savedStyles.add(Map<String, dynamic>.of(config));
    styleConfig = Map<String, dynamic>.of(config);
  }

  @override
  Map<String, dynamic>? playerBackgroundConfig() => backgroundConfig == null
      ? null
      : Map<String, dynamic>.of(backgroundConfig!);

  @override
  Future<void> savePlayerBackgroundConfig(Map<String, dynamic> config) async {
    savedBackgrounds.add(Map<String, dynamic>.of(config));
    backgroundConfig = Map<String, dynamic>.of(config);
  }

  @override
  Map<String, dynamic>? playbackStyleConfig() => playbackStyleConfigData == null
      ? null
      : Map<String, dynamic>.of(playbackStyleConfigData!);

  @override
  Future<void> savePlaybackStyleConfig(Map<String, dynamic> config) async {
    savedPlaybackStyles.add(Map<String, dynamic>.of(config));
    playbackStyleConfigData = Map<String, dynamic>.of(config);
  }

  @override
  Map<String, dynamic>? desktopLyricsStyleConfig() =>
      desktopLyricsStyleConfigData == null
      ? null
      : Map<String, dynamic>.of(desktopLyricsStyleConfigData!);

  @override
  Future<void> saveDesktopLyricsStyleConfig(Map<String, dynamic> config) async {
    savedDesktopLyricsStyles.add(Map<String, dynamic>.of(config));
    final error = saveDesktopLyricsStyleError;
    if (error != null) throw error;
    desktopLyricsStyleConfigData = Map<String, dynamic>.of(config);
  }

  @override
  Map<String, dynamic>? vinylDiscConfig() => vinylDiscConfigData == null
      ? null
      : Map<String, dynamic>.of(vinylDiscConfigData!);

  @override
  Future<void> saveVinylDiscConfig(Map<String, dynamic> config) async {
    savedVinylDiscs.add(Map<String, dynamic>.of(config));
    final error = saveVinylDiscError;
    if (error != null) throw error;
    vinylDiscConfigData = Map<String, dynamic>.of(config);
  }

  @override
  Future<String?> saveBackgroundImage(List<int> bytes, String extension) async {
    savedImages.add((bytes: List<int>.of(bytes), extension: extension));
    final error = saveImageError;
    if (error != null) throw error;
    return nextSavedPath;
  }
}

/// 内存 [MusicSpectrum] 替身：不触碰真实通道，状态由测试直接驱动。
class _FakeSpectrum implements MusicSpectrum {
  _FakeSpectrum({MusicSpectrumState initial = const MusicSpectrumState()})
    : state = ValueNotifier<MusicSpectrumState>(initial);

  @override
  final ValueNotifier<MusicSpectrumState> state;

  int startCalls = 0;
  int stopCalls = 0;

  @override
  Future<MusicSpectrumStartOutcome> start() async {
    startCalls++;
    return MusicSpectrumStartOutcome.started;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  void dispose() {
    state.dispose();
  }
}

/// 内存歌词门面替身：文档存内存，`attachBytes` 记录写入并更新文档。
class _FakeLyricsStore implements MusicLyricsStore {
  final Map<String, LrcDocument> documents = <String, LrcDocument>{};
  final Map<String, Completer<LrcDocument?>> pendingLoads =
      <String, Completer<LrcDocument?>>{};

  @override
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final List<String> loadCalls = <String>[];
  final List<({String trackId, List<int> bytes})> attached =
      <({String trackId, List<int> bytes})>[];
  Object? attachError;
  bool attachReturnsNull = false;

  @override
  Future<LrcDocument?> load(MusicTrack track) async {
    loadCalls.add(track.id);
    final pending = pendingLoads[track.id];
    if (pending != null) return pending.future;
    return documents[track.id];
  }

  @override
  Future<MusicTrack?> attachBytes(MusicTrack track, List<int> bytes) async {
    attached.add((trackId: track.id, bytes: List<int>.of(bytes)));
    final error = attachError;
    if (error != null) throw error;
    if (attachReturnsNull) return null;
    final document = LrcParser.parseBytes(bytes);
    if (document.isEmpty) return null;
    documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> attachText(MusicTrack track, String text) async {
    final document = LrcParser.parse(text);
    if (document.isEmpty) return null;
    documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> importSidecar(MusicTrack track, String lrcPath) async =>
      null;

  @override
  void invalidate(String trackId) {
    documents.remove(trackId);
    changes.value++;
  }

  @override
  void dispose() {
    changes.dispose();
  }
}

class _FakePicker implements MusicPicker {
  MusicLyricsPick? lyricsPick;
  Object? lyricsPickError;
  Completer<MusicLyricsPick?>? pendingLyricsPick;
  int lyricsPickCalls = 0;
  final List<String?> lyricsChooserTitles = <String?>[];

  @override
  Future<MusicLyricsPick?> pickLyrics({String? chooserTitle}) async {
    lyricsPickCalls++;
    lyricsChooserTitles.add(chooserTitle);
    final pending = pendingLyricsPick;
    if (pending != null) return pending.future;
    final error = lyricsPickError;
    if (error != null) throw error;
    return lyricsPick;
  }

  @override
  Future<MusicPickOutcome> pickAudio({String? chooserTitle}) async =>
      const MusicPickOutcome(cancelled: true);

  @override
  Stream<MusicImportProgress> get progress =>
      const Stream<MusicImportProgress>.empty();

  @override
  Future<void> cancelCurrent() async {}

  @override
  Future<void> discardStaged(Iterable<MusicPickedFile> files) async {}
}

class _FakeImagePicker implements MusicImagePicker {
  MusicImagePick? imagePick;
  Object? imagePickError;
  Completer<MusicImagePick?>? pendingImagePick;
  int imagePickCalls = 0;
  final List<String?> chooserTitles = <String?>[];

  @override
  Future<MusicImagePick?> pickImage({String? chooserTitle}) async {
    imagePickCalls++;
    chooserTitles.add(chooserTitle);
    final pending = pendingImagePick;
    if (pending != null) return pending.future;
    final error = imagePickError;
    if (error != null) throw error;
    return imagePick;
  }
}

class _FakeDesktopLyrics implements MusicDesktopLyrics {
  _FakeDesktopLyrics({
    bool enabled = false,
    MusicDesktopLyricsMode initialMode = MusicDesktopLyricsMode.panel,
  }) : enabled = ValueNotifier<bool>(enabled),
       mode = ValueNotifier<MusicDesktopLyricsMode>(initialMode);

  @override
  final ValueNotifier<bool> enabled;

  @override
  final ValueNotifier<MusicDesktopLyricsMode> mode;

  int attachCalls = 0;
  int toggleCalls = 0;
  int enableAfterPermissionCalls = 0;
  int disableCalls = 0;
  int disposeCalls = 0;
  final List<MusicDesktopLyricsMode> setDisplayModeCalls =
      <MusicDesktopLyricsMode>[];

  MusicDesktopLyricsOutcome toggleOutcome = MusicDesktopLyricsOutcome.enabled;
  MusicDesktopLyricsOutcome enableOutcome = MusicDesktopLyricsOutcome.enabled;
  MusicDesktopLyricsOutcome? setDisplayModeOutcome;
  Object? setDisplayModeError;
  Object? toggleError;
  Object? enableError;
  bool toggleUpdatesEnabled = true;
  bool _disposed = false;

  void setEnabled(bool value) => enabled.value = value;

  void setMode(MusicDesktopLyricsMode value) => mode.value = value;

  @override
  Future<void> attach() async {
    attachCalls++;
  }

  @override
  Future<MusicDesktopLyricsOutcome> toggle() async {
    toggleCalls++;
    final error = toggleError;
    if (error != null) throw error;
    final outcome = toggleOutcome;
    if (toggleUpdatesEnabled) {
      if (outcome == MusicDesktopLyricsOutcome.enabled) {
        enabled.value = true;
      } else if (outcome == MusicDesktopLyricsOutcome.disabled) {
        enabled.value = false;
      }
    }
    return outcome;
  }

  @override
  Future<MusicDesktopLyricsOutcome> setDisplayMode(
    MusicDesktopLyricsMode mode,
  ) async {
    setDisplayModeCalls.add(mode);
    final error = setDisplayModeError;
    if (error != null) throw error;
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    this.mode.value = mode;
    final outcome =
        setDisplayModeOutcome ??
        (enabled.value
            ? MusicDesktopLyricsOutcome.enabled
            : MusicDesktopLyricsOutcome.disabled);
    if (outcome == MusicDesktopLyricsOutcome.enabled) {
      enabled.value = true;
    } else if (outcome == MusicDesktopLyricsOutcome.failed ||
        outcome == MusicDesktopLyricsOutcome.permissionDenied ||
        outcome == MusicDesktopLyricsOutcome.disabled) {
      enabled.value = false;
    }
    return outcome;
  }

  @override
  Future<MusicDesktopLyricsOutcome> enableAfterPermission() async {
    enableAfterPermissionCalls++;
    final error = enableError;
    if (error != null) throw error;
    final outcome = enableOutcome;
    if (toggleUpdatesEnabled && outcome == MusicDesktopLyricsOutcome.enabled) {
      enabled.value = true;
    }
    return outcome;
  }

  @override
  Future<void> disable() async {
    disableCalls++;
    enabled.value = false;
  }

  @override
  void dispose() {
    disposeCalls++;
    if (_disposed) return;
    _disposed = true;
    enabled.dispose();
    mode.dispose();
  }
}

MusicTrack _track(
  String id, {
  String? title,
  String? sourceName,
  String artist = '',
  String album = '',
  String lyricsPath = '',
  String coverPath = '',
  int durationMs = 200000,
}) => MusicTrack(
  id: id,
  title: title ?? '曲目$id',
  artist: artist,
  album: album,
  filePath: '/tmp/$id.mp3',
  sourceName: sourceName ?? '$id.mp3',
  sizeBytes: 4,
  addedAt: 1,
  durationMs: durationMs,
  lyricsPath: lyricsPath,
  coverPath: coverPath,
);

MusicLyricsPick _pick(String name, String content) => MusicLyricsPick(
  name: name,
  bytes: Uint8List.fromList(utf8.encode(content)),
);

MusicLyricsPick _pickBytes(String name, List<int> bytes) =>
    MusicLyricsPick(name: name, bytes: Uint8List.fromList(bytes));

String _syncedLines(int count, {String prefix = '第'}) {
  return <String>[
    for (var i = 0; i < count; i++)
      '[${(i * 2 ~/ 60).toString().padLeft(2, '0')}:${(i * 2 % 60).toString().padLeft(2, '0')}.00]$prefix$i行',
  ].join('\n');
}

Widget _app(
  Widget home, {
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
  Locale locale = const Locale('zh', 'CN'),
}) => MaterialApp(
  theme: AppTheme.createTheme(
    Brightness.light,
    style: AppThemeStyle.classic,
    einkMode: eink,
  ),
  themeAnimationDuration: Duration.zero,
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: disableAnimations,
      textScaler: TextScaler.linear(textScale),
    ),
    child: child!,
  ),
  home: home,
);

Future<void> _pumpPage(
  WidgetTester tester, {
  required _FakePlayer player,
  required _FakeLibraryStore store,
  required _FakeLyricsStore lyricsStore,
  _FakePicker? picker,
  _FakeImagePicker? imagePicker,
  MusicAppearanceStore? appearance,
  MusicDesktopLyrics? desktopLyrics,
  MusicSpectrum? spectrum,
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
  Size size = const Size(390, 640),
  Locale locale = const Locale('zh', 'CN'),
  bool settle = true,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  einkModeNotifier.value = eink;
  await tester.pumpWidget(
    _app(
      MusicNowPlayingPage(
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        picker: picker ?? _FakePicker(),
        imagePicker: imagePicker ?? _FakeImagePicker(),
        appearance: appearance,
        desktopLyrics: desktopLyrics,
        spectrum: spectrum,
      ),
      disableAnimations: disableAnimations,
      eink: eink,
      textScale: textScale,
      locale: locale,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // 旋转动画运行期间不可 pumpAndSettle：仅刷新重建与异步加载。
    await tester.pump();
    await tester.pump();
  }
}

Text _lineText(WidgetTester tester, int index) => tester.widget<Text>(
  find.descendant(
    of: find.byKey(ValueKey('music-now-playing-line-$index')),
    matching: find.byType(Text),
  ),
);

SemanticsNode _lineSemantics(WidgetTester tester, int index) =>
    tester.getSemantics(find.byKey(ValueKey('music-now-playing-line-$index')));

ScrollPosition _lyricsScroll(WidgetTester tester) {
  final scrollable = find.ancestor(
    of: find.byKey(const ValueKey('music-now-playing-line-0')),
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable.first).position;
}

/// 页面背景层的 `Image.file`（底部封面缩略图会被 `ResizeImage` 包裹，
/// 直接持有 `FileImage` 的只有背景层）。
ImageProvider _rawImageProvider(Image image) {
  final provider = image.image;
  return provider is ResizeImage ? provider.imageProvider : provider;
}

Image? _backgroundFileImage(WidgetTester tester) {
  for (final widget in tester.widgetList<Image>(find.byType(Image))) {
    if (widget.image is FileImage) return widget;
  }
  return null;
}

/// 页面背景层的 `Image.asset`（面板关闭时页面只有背景一张资产图）。
Image? _backgroundAssetImage(WidgetTester tester) {
  for (final widget in tester.widgetList<Image>(find.byType(Image))) {
    if (widget.image is AssetImage) return widget;
  }
  return null;
}

Finder _feedbackText(String message) => find.descendant(
  of: find.byKey(const ValueKey('music-now-playing-feedback')),
  matching: find.text(message),
);

Future<void> _openStyleSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('music-now-playing-style')));
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey('music-lyrics-style-sheet')),
    findsOneWidget,
  );
}

Future<void> _tapStyleControl(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

Future<void> _openBackgroundSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('music-now-playing-background')));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('music-background-sheet')), findsOneWidget);
}

Future<void> _openPlaybackSettings(WidgetTester tester) async {
  final button = find.byKey(
    const ValueKey('music-now-playing-playback-settings'),
  );
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey('music-playback-settings-sheet')),
    findsOneWidget,
  );
}

Future<void> _openDesktopLyricsStyleSheet(WidgetTester tester) async {
  await _openPlaybackSettings(tester);
  final open = find.byKey(const ValueKey('music-desktop-lyrics-settings-open'));
  await tester.ensureVisible(open);
  await tester.pumpAndSettle();
  await tester.tap(open);
  await tester.pumpAndSettle();
  expect(
    find.byKey(const ValueKey('music-desktop-lyrics-style-sheet')),
    findsOneWidget,
  );
}

Future<void> _tapSheetControl(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _inPreset(String presetId, Finder matching) => find.descendant(
  of: find.byKey(ValueKey('music-background-preset-$presetId')),
  matching: matching,
);

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

File _tempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_testPng);
  return file;
}

final Color _baseAuto = Colors.white.withValues(alpha: 0.56);
const Color _red = Color(0xFFFF6B6B);
const Color _pink = Color(0xFFFF8FB1);
const Color _cyan = Color(0xFF62E0E6);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    softwareGpuRenderingNotifier.value = false;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    softwareGpuRenderingNotifier.value = false;
  });

  testWidgets('基础渲染：默认极光背景、scrim、顶栏、空态与底部控制', (tester) async {
    final track = _track(
      't1',
      title: '夜曲',
      sourceName: '夜曲.mp3',
      artist: '周杰伦',
      album: '十一月的萧邦',
    );
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(find.byKey(const ValueKey('music-now-playing-page')), findsOne);
    expect(find.byType(Scaffold), findsOne);
    expect(
      tester
          .widget<Scaffold>(
            find.byKey(const ValueKey('music-now-playing-page')),
          )
          .backgroundColor,
      Colors.black,
    );
    // 顶栏。
    expect(find.text('正在播放'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-close')),
          )
          .tooltip,
      '返回',
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-background')),
          )
          .tooltip,
      '播放外观',
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-style')),
          )
          .tooltip,
      '歌词样式',
    );
    // 背景：默认极光 + 深色 scrim。
    final background = _backgroundAssetImage(tester);
    expect(background, isNotNull);
    expect(
      (background!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    final scrims = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .where((box) {
          final decoration = box.decoration;
          return decoration is BoxDecoration &&
              decoration.gradient is LinearGradient;
        })
        .map(
          (box) => (box.decoration as BoxDecoration).gradient as LinearGradient,
        )
        .where((gradient) => gradient.colors.length == 3)
        .toList();
    expect(scrims, hasLength(1));
    expect(scrims.single.stops, <double>[0.0, 0.5, 1.0]);
    expect(scrims.single.colors, <Color>[
      Colors.black.withValues(alpha: 0.28),
      Colors.black.withValues(alpha: 0.30),
      Colors.black.withValues(alpha: 0.78),
    ]);
    // 空态。
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('这首歌还没有歌词，导入 .lrc 后即可在此全屏显示'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-now-playing-import')), findsOne);
    expect(find.byIcon(LucideIcons.audio_lines), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // 底部信息与时间。
    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('周杰伦 · 十一月的萧邦'), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('03:20'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-progress')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(const ValueKey('music-now-playing-progress')),
          )
          .value,
      0.0,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-play-toggle')),
          )
          .tooltip,
      '播放',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载态显示静态文案无进度圈，完成后显示空态', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final pending = Completer<LrcDocument?>();
    final lyricsStore = _FakeLyricsStore()..pendingLoads['t1'] = pending;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(find.text('加载中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('暂无歌词'), findsNothing);
    expect(lyricsStore.loadCalls, ['t1']);

    pending.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空态导入取消：无变化无提示', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    expect(picker.lyricsPickCalls, 1);
    expect(picker.lyricsChooserTitles, ['导入歌词']);
    expect(lyricsStore.attached, isEmpty);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsNothing,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const ValueKey('music-now-playing-import')),
          )
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入唯一命中当前曲目：自动绑定并刷新全屏歌词', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPick = _pick('夜曲.lrc', '[00:01.00]第一句\n[00:03.00]第二句');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();

    expect(picker.lyricsPickCalls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(lyricsStore.attached, hasLength(1));
    expect(lyricsStore.attached.single.trackId, 't1');
    expect(find.text('暂无歌词'), findsNothing);
    expect(find.text('第一句'), findsOneWidget);
    expect(find.text('第二句'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-line-0')),
      findsOneWidget,
    );
    expect(_feedbackText('歌词已导入'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入命中多首弹选曲对话框：取消无操作，选定后绑定', (tester) async {
    final t1 = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final t2 = _track('t2', title: '夜曲', sourceName: '夜曲.flac');
    final t3 = _track('t3', title: '晴天', sourceName: '晴天.mp3');
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2, t3]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '[00:02.00]新歌词');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t2')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t3')), findsNothing);
    expect(lyricsStore.attached, isEmpty);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(lyricsStore.attached, isEmpty);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsNothing,
    );
    expect(find.text('暂无歌词'), findsOneWidget);

    // 再次导入并选择非当前曲目 t2：写入 t2，当前 t1 仍空态，提示已导入。
    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-lyrics-pick-t2')));
    await tester.pumpAndSettle();
    expect(lyricsStore.attached, hasLength(1));
    expect(lyricsStore.attached.single.trackId, 't2');
    expect(_feedbackText('歌词已导入'), findsOneWidget);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('新歌词'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入无匹配曲目：列出全部曲目，选择当前曲目后刷新', (tester) async {
    final t1 = _track('t1', title: '晴天', sourceName: '晴天.mp3');
    final t2 = _track('t2', title: '七里香', sourceName: '七里香.flac');
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPick = _pick('未匹配.lrc', '[00:00.00]未匹配歌词');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t2')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-lyrics-pick-t1')));
    await tester.pumpAndSettle();
    expect(lyricsStore.attached.single.trackId, 't1');
    expect(find.text('未匹配歌词'), findsOneWidget);
    expect(find.text('暂无歌词'), findsNothing);
    expect(_feedbackText('歌词已导入'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入进行中按钮禁用且不重复触发选择器', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final pending = Completer<MusicLyricsPick?>();
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..pendingLyricsPick = pending;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pump();
    expect(picker.lyricsPickCalls, 1);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);

    await tester.tap(button, warnIfMissed: false);
    await tester.pump();
    expect(picker.lyricsPickCalls, 1);

    pending.complete(null);
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入失败：LYRICS_TOO_LARGE 映射为歌词文件过大', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPickError = PlatformException(
        code: 'LYRICS_TOO_LARGE',
        message: 'too big',
      );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：歌词文件过大'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(lyricsStore.attached, isEmpty);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入失败：PlatformException 使用 message，无 message 回退 code', (
    tester,
  ) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPickError = PlatformException(
        code: 'READ_FAILED',
        message: '磁盘错误',
      );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：磁盘错误'), findsOneWidget);

    picker.lyricsPickError = PlatformException(code: 'PICKER_BUSY');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：PICKER_BUSY'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入失败：缺插件与其他异常同样提示且不写入', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPickError = MissingPluginException('no picker');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：无法打开文件选择器'), findsOneWidget);

    picker.lyricsPickError = StateError('boom');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：Bad state: boom'), findsOneWidget);
    expect(lyricsStore.attached, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入空文档与超过 512 KiB 文本失败且不写入', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '  \n \n');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：暂无歌词'), findsOneWidget);
    expect(lyricsStore.attached, isEmpty);

    picker.lyricsPick = _pickBytes(
      '夜曲.lrc',
      List<int>.filled(LrcParser.maxFileBytes + 1, 0x61),
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：歌词文件过大'), findsOneWidget);
    expect(lyricsStore.attached, isEmpty);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('曲库为空与选曲后曲目已不存在时提示失败', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final emptyStore = _FakeLibraryStore();
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
    await _pumpPage(
      tester,
      player: player,
      store: emptyStore,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    var button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：曲库为空，请先导入音乐'), findsOneWidget);
    expect(find.text('选择歌曲'), findsNothing);
    expect(lyricsStore.attached, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    final hiddenStore = _FakeLibraryStore(tracks: [track])
      ..hideTracksFromById = true;
    final hiddenLyrics = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: hiddenStore,
      lyricsStore: hiddenLyrics,
      picker: picker,
    );
    button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：曲目已不存在'), findsOneWidget);
    expect(hiddenLyrics.attached, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('attachBytes 返回 null 或抛异常时提示失败', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..attachReturnsNull = true;
    final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：曲目已不存在'), findsOneWidget);
    expect(lyricsStore.attached, hasLength(1));

    lyricsStore.attachReturnsNull = false;
    lyricsStore.attachError = PlatformException(code: 'IO', message: '写盘失败');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText('导入歌词失败：写盘失败'), findsOneWidget);
    expect(lyricsStore.attached, hasLength(2));
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('内联反馈 4 秒后自动清除，重复提示重置计时', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPickError = PlatformException(
        code: 'LYRICS_TOO_LARGE',
        message: 'too big',
      );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final button = find.byKey(const ValueKey('music-now-playing-import'));
    const message = '导入歌词失败：歌词文件过大';
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_feedbackText(message), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    expect(_feedbackText(message), findsOneWidget);

    // 再次触发同文案：计时重置，2 秒后仍可见。
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText(message), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(_feedbackText(message), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(_feedbackText(message), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsNothing,
    );
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步歌词默认样式与高亮随播放位置切换', (tester) async {
    final document = LrcParser.parse(_syncedLines(24));
    final track = _track('t1', title: '同步曲', artist: '歌手');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 位置 0s：第 0 行高亮（字号 18 / w600），渐变进度 0 用基础色。
    var active = _lineText(tester, 0);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, _baseAuto);
    var other = _lineText(tester, 1);
    expect(other.style?.fontSize, 16);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, _baseAuto);
    expect(find.byType(ShaderMask), findsNothing);

    // 位置 1s：第 0 行仍在行内，进度 0.5 → 渐变生效。
    player.setPosition(const Duration(seconds: 1));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 0).style?.color, Colors.white);

    // 位置 37s：第 18 行（36s 起）高亮，第 0 行恢复普通样式。
    player.setPosition(const Duration(seconds: 37));
    await tester.pumpAndSettle();
    active = _lineText(tester, 18);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    other = _lineText(tester, 0);
    expect(other.style?.fontSize, 16);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, _baseAuto);
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-18')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放 tick 仅重建活动行与底部控制，非活动歌词行保持不动', (tester) async {
    final document = LrcParser.parse(_syncedLines(6));
    final track = _track('t1', title: '夜曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    Text lineTextWidget(int index) => tester.widget<Text>(
      find.descendant(
        of: find.byKey(ValueKey('music-now-playing-line-$index')),
        matching: find.byType(Text),
      ),
    );
    final inactiveText = lineTextWidget(1);
    final inactiveElement = tester.element(
      find.descendant(
        of: find.byKey(const ValueKey('music-now-playing-line-1')),
        matching: find.byType(Text),
      ),
    );
    final activeBefore = lineTextWidget(0);
    final titleBefore = tester.widget<Text>(find.text('夜曲'));

    // 位置 1s：活动行仍为第 0 行，进度变化只驱动该行渐变。
    player.setPosition(const Duration(seconds: 1));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(identical(lineTextWidget(0), activeBefore), isFalse);
    expect(identical(lineTextWidget(1), inactiveText), isTrue);
    expect(
      identical(
        tester.element(
          find.descendant(
            of: find.byKey(const ValueKey('music-now-playing-line-1')),
            matching: find.byType(Text),
          ),
        ),
        inactiveElement,
      ),
      isTrue,
    );
    // 底部控制由 AnimatedBuilder 刷新（新 Text 实例）。
    expect(
      identical(tester.widget<Text>(find.text('夜曲')), titleBefore),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步歌词自动滚动居中并在回到开头时滚回顶部', (tester) async {
    final document = LrcParser.parse(_syncedLines(24));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 第 15 行（30s 起）位于列表中部，有足够滚动余量可居中。
    player.setPosition(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(_lyricsScroll(tester).pixels, greaterThan(0));
    final lineRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-line-15')),
    );
    final lineScrollView = find
        .ancestor(
          of: find.byKey(const ValueKey('music-now-playing-line-0')),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    final viewport = tester.getRect(lineScrollView);
    expect(lineRect.top, greaterThanOrEqualTo(viewport.top - 0.5));
    expect(lineRect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
    expect(lineRect.center.dy, closeTo(viewport.center.dy, 2.0));

    player.setPosition(Duration.zero);
    await tester.pumpAndSettle();
    expect(_lyricsScroll(tester).pixels, 0);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 15).style?.fontWeight, FontWeight.w400);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击同步行 seek；负时间行与空行不 seek 且空行不高亮', (tester) async {
    final document = LrcParser.parse(
      '[offset:2000]\n'
      '[00:01.00]负时间行\n'
      '[00:04.00]第二行\n'
      '[00:06.00]\n'
      '[00:08.00]第四行',
    );
    expect(document.lines[0].timestamp, const Duration(seconds: -1));
    expect(document.lines[2].isBlank, isTrue);
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-0')));
    await tester.pump();
    expect(player.seeks, isEmpty);

    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-1')));
    await tester.pump();
    expect(player.seeks, [const Duration(seconds: 2)]);
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    // 空行占位不可点、不 seek、不参与高亮。
    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-line-2')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(player.seeks, hasLength(1));
    expect(_lineText(tester, 2).style?.fontWeight, isNot(FontWeight.w600));
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-3')));
    await tester.pump();
    expect(player.seeks, [
      const Duration(seconds: 2),
      const Duration(seconds: 6),
    ]);
    expect(_lineText(tester, 3).style?.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非同步纯文本歌词静态展示：不高亮、不 seek、不滚动', (tester) async {
    final plain = <String>[for (var i = 0; i < 30; i++) '纯文本第$i行'].join('\n');
    final document = LrcParser.parse(plain);
    expect(document.synced, isFalse);
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    for (var i = 0; i < document.lines.length; i++) {
      final text = _lineText(tester, i);
      expect(text.style?.fontSize, 16, reason: 'line $i');
      expect(text.style?.fontWeight, FontWeight.w400, reason: 'line $i');
      expect(text.style?.color, _baseAuto, reason: 'line $i');
    }
    expect(find.byType(ShaderMask), findsNothing);
    expect(
      tester.widget(find.byKey(const ValueKey('music-now-playing-line-0'))),
      isNot(isA<InkWell>()),
    );

    player.setPosition(const Duration(seconds: 120));
    await tester.pumpAndSettle();
    expect(_lyricsScroll(tester).pixels, 0);
    expect(_lineText(tester, 0).style?.fontSize, 16);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);
    expect(_lineText(tester, 0).style?.color, _baseAuto);
    expect(find.byType(ShaderMask), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-line-0')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('禁用动画时位置变化单帧跳转滚动', (tester) async {
    final document = LrcParser.parse(_syncedLines(24));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      disableAnimations: true,
    );

    player.setPosition(const Duration(seconds: 36));
    await tester.pump();
    expect(_lyricsScroll(tester).pixels, greaterThan(0));
    expect(_lineText(tester, 18).style?.fontWeight, FontWeight.w600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏：白底黑字、无背景图、隐藏背景按钮、无 ShaderMask', (tester) async {
    final document = LrcParser.parse(_syncedLines(3));
    final track = _track('t1', title: '夜曲', coverPath: '/tmp/cover.png');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 1),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      eink: true,
    );

    final pageContext = tester.element(
      find.byKey(const ValueKey('music-now-playing-page')),
    );
    expect(HomePalette.of(pageContext).eink, isTrue);
    expect(
      tester
          .widget<Scaffold>(
            find.byKey(const ValueKey('music-now-playing-page')),
          )
          .backgroundColor,
      Colors.white,
    );
    expect(find.byType(Image), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-background')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-style')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('music-now-playing-style')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('music-now-playing-close')),
              matching: find.byType(Icon),
            ),
          )
          .color,
      Colors.black,
    );
    // 非零进度也不出现 ShaderMask；文字保持黑色。
    expect(find.byType(ShaderMask), findsNothing);
    final active = _lineText(tester, 0);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, Colors.black);
    final other = _lineText(tester, 1);
    expect(other.style?.fontSize, 16);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏样式面板可改字号但渲染仍黑白、始终无 ShaderMask', (tester) async {
    final document = LrcParser.parse(_syncedLines(3));
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 1),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
    );

    await _openStyleSheet(tester);
    await _tapStyleControl(tester, 'music-style-size-large');
    await tester.pump();
    expect(appearance.lyricsStyle.value.fontSize, MusicLyricFontSize.large);
    expect(store.savedStyles.last['fontSize'], 'large');

    // 逐字渐变开关可切换并保存，但页面始终不出现 ShaderMask。
    await _tapStyleControl(tester, 'music-style-karaoke-toggle');
    await tester.pump();
    expect(appearance.lyricsStyle.value.karaokeGradient, isFalse);
    await _tapStyleControl(tester, 'music-style-karaoke-toggle');
    await tester.pump();
    expect(appearance.lyricsStyle.value.karaokeGradient, isTrue);
    expect(find.byType(ShaderMask), findsNothing);

    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-lyrics-style-sheet')),
      findsNothing,
    );
    expect(find.byType(ShaderMask), findsNothing);
    final active = _lineText(tester, 0);
    expect(active.style?.fontSize, 22);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, Colors.black);
    expect(_lineText(tester, 1).style?.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐字渐变 ShaderMask 在 0<p<1 出现，进度 0 用基础色、≥1 用高亮色', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]甲句\n[00:10.00]乙句\n[00:20.00]丙句',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 位置 0：进度 0 → 基础色，无渐变。
    expect(find.byType(ShaderMask), findsNothing);
    expect(_lineText(tester, 0).style?.color, _baseAuto);
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    // 位置 5s：第 0 行进度 0.5 → ShaderMask(srcIn)。
    player.setPosition(const Duration(seconds: 5));
    await tester.pump();
    final maskFinder = find.byKey(
      const ValueKey('music-now-playing-gradient-0'),
    );
    expect(maskFinder, findsOneWidget);
    final mask = tester.widget<ShaderMask>(maskFinder);
    expect(mask.blendMode, BlendMode.srcIn);
    expect(mask.shaderCallback(Rect.fromLTWH(0, 0, 120, 24)), isA<Shader>());
    expect(_lineText(tester, 0).style?.color, Colors.white);
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-now-playing-line-1')),
        matching: find.byType(ShaderMask),
      ),
      findsNothing,
    );

    // 位置 9.5s：仍在行内。
    player.setPosition(const Duration(milliseconds: 9500));
    await tester.pump();
    expect(maskFinder, findsOneWidget);

    // 位置 10s：第 1 行开始，进度 0 → 渐变消失，用基础色。
    player.setPosition(const Duration(seconds: 10));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-1')),
      findsNothing,
    );
    expect(_lineText(tester, 1).style?.color, _baseAuto);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);

    // 位置 15s：第 1 行进度 0.5。
    player.setPosition(const Duration(seconds: 15));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-1')),
      findsOneWidget,
    );

    // 位置 30s：末行进度 1 → 高亮色，无渐变。
    player.setPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(_lineText(tester, 2).style?.color, Colors.white);
    expect(_lineText(tester, 2).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 2).style?.fontSize, 18);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板关闭逐字渐变后 ShaderMask 消失且高亮用高亮色', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]甲句\n[00:10.00]乙句\n[00:20.00]丙句',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 5),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );

    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    // 仅 active 行有 ShaderMask。
    for (final i in <int>[1, 2]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('music-now-playing-line-$i')),
          matching: find.byType(ShaderMask),
        ),
        findsNothing,
      );
    }

    await _openStyleSheet(tester);
    await _tapStyleControl(tester, 'music-style-karaoke-toggle');
    await tester.pump();
    expect(appearance.lyricsStyle.value.karaokeGradient, isFalse);
    expect(store.savedStyles.last['karaokeGradient'], false);
    expect(find.byType(ShaderMask), findsNothing);
    expect(_lineText(tester, 0).style?.color, Colors.white);
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    await _tapStyleControl(tester, 'music-style-karaoke-toggle');
    await tester.pump();
    expect(appearance.lyricsStyle.value.karaokeGradient, isTrue);
    expect(store.savedStyles.last['karaokeGradient'], true);
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板内容与初始选中态', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openStyleSheet(tester);

    expect(find.text('歌词样式'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(find.text('小'), findsOneWidget);
    expect(find.text('标准'), findsOneWidget);
    expect(find.text('大'), findsOneWidget);
    expect(find.text('歌词颜色'), findsOneWidget);
    expect(find.text('高亮颜色'), findsOneWidget);
    expect(find.text('逐字渐变'), findsOneWidget);
    expect(find.text('当前歌词从左到右渐变填充'), findsOneWidget);
    expect(find.text('恢复默认'), findsOneWidget);
    for (final size in MusicLyricFontSize.values) {
      expect(
        find.byKey(ValueKey('music-style-size-${size.name}')),
        findsOneWidget,
      );
    }
    for (final color in MusicLyricColor.values) {
      expect(
        find.byKey(ValueKey('music-style-base-${color.name}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('music-style-highlight-${color.name}')),
        findsOneWidget,
      );
    }
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-medium')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-large')),
          )
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-style-karaoke-toggle')),
          )
          .value,
      isTrue,
    );
    // 基础与高亮各有一个 auto 色块被选中（主题色 + check）。
    expect(find.byIcon(LucideIcons.check), findsNWidgets(2));
    expect(find.byKey(const ValueKey('music-style-reset')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-lyrics-style-sheet')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板切换字号三档实时更新主页面并保存', (tester) async {
    final document = LrcParser.parse(_syncedLines(4));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 1).style?.fontSize, 16);
    await _openStyleSheet(tester);

    await _tapStyleControl(tester, 'music-style-size-small');
    await tester.pump();
    expect(appearance.lyricsStyle.value.fontSize, MusicLyricFontSize.small);
    expect(store.savedStyles.last['fontSize'], 'small');
    expect(_lineText(tester, 0).style?.fontSize, 15);
    expect(_lineText(tester, 1).style?.fontSize, 14);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-small')),
          )
          .selected,
      isTrue,
    );

    await _tapStyleControl(tester, 'music-style-size-large');
    await tester.pump();
    expect(appearance.lyricsStyle.value.fontSize, MusicLyricFontSize.large);
    expect(store.savedStyles.last['fontSize'], 'large');
    expect(_lineText(tester, 0).style?.fontSize, 22);
    expect(_lineText(tester, 1).style?.fontSize, 18);

    await _tapStyleControl(tester, 'music-style-size-medium');
    await tester.pump();
    expect(appearance.lyricsStyle.value.fontSize, MusicLyricFontSize.medium);
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 1).style?.fontSize, 16);

    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板基础颜色：选红并回到跟随主题，实时更新并保存', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openStyleSheet(tester);

    await _tapStyleControl(tester, 'music-style-base-red');
    await tester.pump();
    expect(appearance.lyricsStyle.value.baseColor, MusicLyricColor.red);
    expect(store.savedStyles.last['baseColor'], 'red');
    expect(_lineText(tester, 1).style?.color, _red);
    // 位置 0、进度 0 的 active 行也用基础色。
    expect(_lineText(tester, 0).style?.color, _red);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    await _tapStyleControl(tester, 'music-style-base-auto');
    await tester.pump();
    expect(appearance.lyricsStyle.value.baseColor, MusicLyricColor.auto);
    expect(store.savedStyles.last['baseColor'], 'auto');
    expect(_lineText(tester, 1).style?.color, _baseAuto);
    expect(_lineText(tester, 0).style?.color, _baseAuto);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板高亮颜色：选粉并回到跟随主题，实时更新并保存', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(karaokeGradient: false),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(_lineText(tester, 0).style?.color, Colors.white);
    await _openStyleSheet(tester);

    await _tapStyleControl(tester, 'music-style-highlight-pink');
    await tester.pump();
    expect(appearance.lyricsStyle.value.highlightColor, MusicLyricColor.pink);
    expect(store.savedStyles.last['highlightColor'], 'pink');
    expect(_lineText(tester, 0).style?.color, _pink);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 1).style?.color, _baseAuto);

    await _tapStyleControl(tester, 'music-style-highlight-auto');
    await tester.pump();
    expect(appearance.lyricsStyle.value.highlightColor, MusicLyricColor.auto);
    expect(_lineText(tester, 0).style?.color, Colors.white);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板恢复默认：样式、选中态与主页面全部还原', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.serif,
        fontSize: MusicLyricFontSize.large,
        alignment: MusicLyricAlignment.right,
        backgroundTransparency: 0.7,
        baseColor: MusicLyricColor.red,
        highlightColor: MusicLyricColor.cyan,
        karaokeGradient: false,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(_lineText(tester, 0).style?.fontSize, 22);
    expect(_lineText(tester, 0).style?.color, _cyan);
    expect(_lineText(tester, 0).style?.fontFamily, 'Home Serif');
    expect(_lineText(tester, 0).textAlign, TextAlign.right);
    expect(_lineText(tester, 1).style?.fontSize, 18);
    expect(_lineText(tester, 1).style?.color, _red);
    expect(_lineText(tester, 1).style?.fontFamily, 'Home Serif');
    expect(_lineText(tester, 1).textAlign, TextAlign.right);
    await _openStyleSheet(tester);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-large')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-style-karaoke-toggle')),
          )
          .value,
      isFalse,
    );

    await _tapStyleControl(tester, 'music-style-reset');
    await tester.pump();
    expect(appearance.lyricsStyle.value, const MusicLyricsStyle());
    expect(store.savedStyles.last, <String, dynamic>{
      'fontFamily': 'system',
      'fontSize': 'medium',
      'alignment': 'center',
      'backgroundTransparency': 0.0,
      'baseColor': 'auto',
      'highlightColor': 'auto',
      'karaokeGradient': true,
    });
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-font-system')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-font-serif')),
          )
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-align-center')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-align-right')),
          )
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(const ValueKey('music-style-bg-transparency')),
          )
          .value,
      0.0,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-style-bg-transparency-value')),
          )
          .data,
      '0%',
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-medium')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-size-large')),
          )
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-style-karaoke-toggle')),
          )
          .value,
      isTrue,
    );
    expect(_lineText(tester, 1).style?.fontSize, 16);
    expect(_lineText(tester, 1).style?.color, _baseAuto);
    expect(_lineText(tester, 1).style?.fontFamily, isNull);
    expect(_lineText(tester, 1).textAlign, TextAlign.center);
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 0).style?.color, _baseAuto);
    expect(_lineText(tester, 0).style?.fontFamily, isNull);
    expect(_lineText(tester, 0).textAlign, TextAlign.center);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板内容与初始选中态（含字体/对齐/背景透明度）', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openStyleSheet(tester);

    expect(find.text('字体'), findsOneWidget);
    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.text('衬线'), findsOneWidget);
    expect(find.text('等宽'), findsOneWidget);
    expect(find.text('对齐方式'), findsOneWidget);
    expect(find.text('左对齐'), findsOneWidget);
    expect(find.text('居中'), findsOneWidget);
    expect(find.text('右对齐'), findsOneWidget);
    expect(find.text('背景透明度'), findsOneWidget);
    expect(find.text('调高后透出专辑封面模糊背景（无封面时模糊当前背景）'), findsOneWidget);
    for (final family in MusicLyricFontFamily.values) {
      expect(
        find.byKey(ValueKey('music-style-font-${family.name}')),
        findsOneWidget,
      );
    }
    for (final alignment in MusicLyricAlignment.values) {
      expect(
        find.byKey(ValueKey('music-style-align-${alignment.name}')),
        findsOneWidget,
      );
    }
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-font-system')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-align-center')),
          )
          .selected,
      isTrue,
    );
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('music-style-bg-transparency')),
    );
    expect(slider.value, 0.0);
    expect(slider.min, 0.0);
    expect(slider.max, 1.0);
    expect(slider.divisions, 10);
    expect(slider.semanticFormatterCallback?.call(0.6), '60%');
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-style-bg-transparency-value')),
          )
          .data,
      '0%',
    );
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板切换字体（系统/衬线/等宽）实时更新并保存', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(_lineText(tester, 0).style?.fontFamily, isNull);
    expect(_lineText(tester, 1).style?.fontFamily, isNull);
    await _openStyleSheet(tester);

    for (final (family, familyName, expected)
        in <(MusicLyricFontFamily, String, String?)>[
          (MusicLyricFontFamily.serif, 'serif', 'Home Serif'),
          (MusicLyricFontFamily.mono, 'mono', 'Home Mono'),
          (MusicLyricFontFamily.system, 'system', null),
        ]) {
      await _tapStyleControl(tester, 'music-style-font-$familyName');
      await tester.pump();
      expect(appearance.lyricsStyle.value.fontFamily, family);
      expect(store.savedStyles.last['fontFamily'], familyName);
      expect(_lineText(tester, 0).style?.fontFamily, expected);
      expect(_lineText(tester, 1).style?.fontFamily, expected);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(ValueKey('music-style-font-$familyName')),
            )
            .selected,
        isTrue,
      );
    }
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 1).style?.fontFamily, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板切换对齐方式（含逐词行）实时更新并保存', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]<00:00.00>甲<00:00.50>乙<00:01.00>\n'
      '[00:05.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.mono,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    Text activeRichText() => tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('music-now-playing-line-0')),
        matching: find.byWidgetPredicate(
          (widget) => widget is Text && widget.textSpan != null,
        ),
      ),
    );
    final wordText = tester.widget<Text>(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
    );
    expect(wordText.style?.fontFamily, 'Home Mono');
    expect(activeRichText().textAlign, TextAlign.center);
    await _openStyleSheet(tester);

    for (final (alignment, name, expected)
        in <(MusicLyricAlignment, String, TextAlign)>[
          (MusicLyricAlignment.left, 'left', TextAlign.left),
          (MusicLyricAlignment.right, 'right', TextAlign.right),
          (MusicLyricAlignment.center, 'center', TextAlign.center),
        ]) {
      await _tapStyleControl(tester, 'music-style-align-$name');
      await tester.pump();
      expect(appearance.lyricsStyle.value.alignment, alignment);
      expect(store.savedStyles.last['alignment'], name);
      expect(_lineText(tester, 1).textAlign, expected);
      expect(activeRichText().textAlign, expected);
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(ValueKey('music-style-align-$name')))
            .selected,
        isTrue,
      );
    }
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('整行渐变贴合文字宽度并随左/中/右对齐定位', (tester) async {
    final document = LrcParser.parse('[00:00.00]短句\n[00:10.00]第二行');
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 5),
      duration: const Duration(seconds: 20),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        baseColor: MusicLyricColor.red,
        highlightColor: MusicLyricColor.yellow,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    final maskFinder = find.byKey(
      const ValueKey('music-now-playing-gradient-0'),
    );
    final lineFinder = find.byKey(const ValueKey('music-now-playing-line-0'));
    expect(maskFinder, findsOneWidget);
    final lineRect = tester.getRect(lineFinder);
    final maskRect = tester.getRect(maskFinder);
    // 短句只占一小段文字宽度，渐变不再铺满整行；默认居中。
    expect(maskRect.width, lessThan(lineRect.width - 40));
    expect(maskRect.center.dx, closeTo(lineRect.center.dx, 1.0));

    appearance.lyricsStyle.value = appearance.lyricsStyle.value.copyWith(
      alignment: MusicLyricAlignment.left,
    );
    await tester.pump();
    final leftMask = tester.getRect(maskFinder);
    expect(leftMask.width, closeTo(maskRect.width, 1.0));
    expect(leftMask.left, closeTo(tester.getRect(lineFinder).left + 4, 1.5));

    appearance.lyricsStyle.value = appearance.lyricsStyle.value.copyWith(
      alignment: MusicLyricAlignment.right,
    );
    await tester.pump();
    final rightMask = tester.getRect(maskFinder);
    expect(rightMask.width, closeTo(maskRect.width, 1.0));
    expect(rightMask.right, closeTo(tester.getRect(lineFinder).right - 4, 1.5));

    appearance.lyricsStyle.value = appearance.lyricsStyle.value.copyWith(
      alignment: MusicLyricAlignment.center,
    );
    await tester.pump();
    expect(
      tester.getRect(maskFinder).center.dx,
      closeTo(tester.getRect(lineFinder).center.dx, 1.0),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('样式面板背景透明度：遮罩随之变淡/消失并持久化', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openStyleSheet(tester);
    final sliderFinder = find.byKey(
      const ValueKey('music-style-bg-transparency'),
    );
    await tester.ensureVisible(sliderFinder);
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(sliderFinder);

    slider.onChanged!(0.5);
    await tester.pump();
    expect(appearance.lyricsStyle.value.backgroundTransparency, 0.5);
    expect(store.savedStyles.last['backgroundTransparency'], 0.5);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-style-bg-transparency-value')),
          )
          .data,
      '50%',
    );
    var scrim = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('music-now-playing-scrim')),
    );
    var colors =
        ((scrim.decoration as BoxDecoration).gradient! as LinearGradient)
            .colors;
    expect(colors[0].a, closeTo(0.14, 0.001));
    expect(colors[1].a, closeTo(0.15, 0.001));
    expect(colors[2].a, closeTo(0.39, 0.001));
    expect(
      tester
          .widget<Opacity>(
            find.byKey(const ValueKey('music-now-playing-cover-blur')),
          )
          .opacity,
      0.5,
    );

    tester.widget<Slider>(sliderFinder).onChanged!(1.0);
    await tester.pump();
    expect(appearance.lyricsStyle.value.backgroundTransparency, 1.0);
    expect(store.savedStyles.last['backgroundTransparency'], 1.0);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-style-bg-transparency-value')),
          )
          .data,
      '100%',
    );
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);
    expect(
      tester
          .widget<Opacity>(
            find.byKey(const ValueKey('music-now-playing-cover-blur')),
          )
          .opacity,
      1.0,
    );

    tester.widget<Slider>(sliderFinder).onChanged!(0.0);
    await tester.pump();
    expect(appearance.lyricsStyle.value.backgroundTransparency, 0.0);
    scrim = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('music-now-playing-scrim')),
    );
    colors = ((scrim.decoration as BoxDecoration).gradient! as LinearGradient)
        .colors;
    expect(colors, <Color>[
      Colors.black.withValues(alpha: 0.28),
      Colors.black.withValues(alpha: 0.30),
      Colors.black.withValues(alpha: 0.78),
    ]);
    expect(
      find.byKey(const ValueKey('music-now-playing-cover-blur')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('非同步纯文本歌词同样应用字体与对齐', (tester) async {
    final document = LrcParser.parse('第一行\n第二行');
    expect(document.synced, isFalse);
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.mono,
        alignment: MusicLyricAlignment.right,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    for (var i = 0; i < document.lines.length; i++) {
      final text = _lineText(tester, i);
      expect(text.style?.fontFamily, 'Home Mono', reason: 'line $i');
      expect(
        text.style?.fontFamilyFallback,
        kMusicLyricMonoFallback,
        reason: 'line $i',
      );
      expect(text.textAlign, TextAlign.right, reason: 'line $i');
      expect(text.style?.fontSize, 16, reason: 'line $i');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('繁体中文下衬线字体改用系统繁体衬线回退，避免行内混排', (tester) async {
    AppLocaleService.instance.preference.value = AppLocalePreference.zhTW;
    addTearDown(AppLocaleService.instance.resetForTest);
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.serif,
        alignment: MusicLyricAlignment.left,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    for (var i = 0; i < 2; i++) {
      final text = _lineText(tester, i);
      expect(text.style?.fontFamily, isNull, reason: 'line $i');
      expect(
        text.style?.fontFamilyFallback,
        kMusicLyricSerifTraditionalFallback,
        reason: 'line $i',
      );
      expect(text.textAlign, TextAlign.left, reason: 'line $i');
    }
    await _openStyleSheet(tester);
    final label = tester.widget<Text>(
      find
          .descendant(
            of: find.byKey(const ValueKey('music-style-font-serif')),
            matching: find.byType(Text),
          )
          .first,
    );
    expect(label.style?.fontFamily, isNull);
    expect(
      label.style?.fontFamilyFallback,
      kMusicLyricSerifTraditionalFallback,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景透明度滑块带可访问名称与百分比，读数不重复进入语义树', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(2));
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      final appearance = MusicAppearanceStore(
        library: store,
        initialStyle: const MusicLyricsStyle(backgroundTransparency: 0.5),
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      await _openStyleSheet(tester);
      final sliderFinder = find.byKey(
        const ValueKey('music-style-bg-transparency'),
      );
      await tester.ensureVisible(sliderFinder);
      await tester.pumpAndSettle();
      final wrapper = tester.getSemantics(sliderFinder);
      SemanticsNode? sliderNode;
      bool findSlider(SemanticsNode node) {
        if (sliderNode != null) return false;
        if (node.flagsCollection.isSlider) {
          sliderNode = node;
          return false;
        }
        node.visitChildren(findSlider);
        return sliderNode == null;
      }

      findSlider(wrapper);
      expect(sliderNode, isNotNull);
      expect(sliderNode!.label, contains('背景透明度'));
      expect(sliderNode!.value, '50%');
      expect(sliderNode!.flagsCollection.isSlider, isTrue);
      expect(
        sliderNode!.getSemanticsData().hasAction(SemanticsAction.increase),
        isTrue,
      );
      // 读数 Text 被 ExcludeSemantics 排除：树中只有滑块一个 50% 语义节点。
      var percentNodes = 0;
      bool countPercent(SemanticsNode node) {
        if (node.label == '50%' || node.value == '50%') percentNodes++;
        node.visitChildren(countPercent);
        return true;
      }

      countPercent(wrapper);
      expect(percentNodes, 1);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('320dp 大字号缩放：背景透明度读数单行不换行不溢出', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(backgroundTransparency: 1.0),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      textScale: 2.0,
      size: const Size(320, 360),
    );
    await _openStyleSheet(tester);
    final valueFinder = find.byKey(
      const ValueKey('music-style-bg-transparency-value'),
    );
    await tester.ensureVisible(valueFinder);
    await tester.pumpAndSettle();
    final valueText = tester.widget<Text>(valueFinder);
    expect(valueText.data, '100%');
    expect(valueText.maxLines, 1);
    expect(valueText.softWrap, isFalse);
    expect(tester.getSize(valueFinder).height, lessThan(90));
    expect(tester.takeException(), isNull);
  });

  testWidgets('重复选择已生效样式不重复写盘', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openStyleSheet(tester);
    final savesBefore = store.savedStyles.length;
    await _tapStyleControl(tester, 'music-style-font-system');
    await tester.pump();
    await _tapStyleControl(tester, 'music-style-align-center');
    await tester.pump();
    await _tapStyleControl(tester, 'music-style-reset');
    await tester.pump();
    expect(store.savedStyles.length, savesBefore);
    // 真正改变才写盘。
    await _tapStyleControl(tester, 'music-style-font-serif');
    await tester.pump();
    expect(store.savedStyles.length, savesBefore + 1);
    expect(store.savedStyles.last['fontFamily'], 'serif');
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景透明度透出专辑封面模糊层，透明度与遮罩联动', (tester) async {
    final dir = _tempDir('np-blur-cover-');
    final cover = _tempPng(dir, 'cover.png');
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1', coverPath: cover.path);
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(backgroundTransparency: 0.5),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    final blurFinder = find.byKey(
      const ValueKey('music-now-playing-cover-blur'),
    );
    expect(blurFinder, findsOneWidget);
    expect(tester.widget<Opacity>(blurFinder).opacity, 0.5);
    final filtered = find.descendant(
      of: blurFinder,
      matching: find.byType(ImageFiltered),
    );
    expect(filtered, findsOneWidget);
    expect(
      tester.widget<ImageFiltered>(filtered).imageFilter,
      ImageFilter.blur(sigmaX: 28, sigmaY: 28, tileMode: TileMode.clamp),
    );
    final coverImage = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    final coverProvider = coverImage.image;
    expect(coverProvider, isA<ResizeImage>());
    expect((coverProvider as ResizeImage).width, 384);
    expect((coverProvider.imageProvider as FileImage).file.path, cover.path);
    expect(coverImage.excludeFromSemantics, isTrue);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );

    appearance.lyricsStyle.value = appearance.lyricsStyle.value.copyWith(
      backgroundTransparency: 1.0,
    );
    await tester.pump();
    expect(tester.widget<Opacity>(blurFinder).opacity, 1.0);
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);

    appearance.lyricsStyle.value = appearance.lyricsStyle.value.copyWith(
      backgroundTransparency: 0.0,
    );
    await tester.pump();
    expect(blurFinder, findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('无专辑封面或读取失败时模糊当前选中背景', (tester) async {
    final dir = _tempDir('np-blur-fallback-');
    final cover = _tempPng(dir, 'cover.png');
    final custom = _tempPng(dir, 'custom.png');
    final document = LrcParser.parse(_syncedLines(2));
    final blurFinder = find.byKey(
      const ValueKey('music-now-playing-cover-blur'),
    );

    // 无封面：模糊默认预设背景。
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(backgroundTransparency: 0.75),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(blurFinder, findsOneWidget);
    expect(tester.widget<Opacity>(blurFinder).opacity, 0.75);
    expect(
      find.descendant(of: blurFinder, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    final presetImage = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    expect(
      (_rawImageProvider(presetImage) as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );

    // 有封面但解码失败：errorBuilder 回退到当前背景。
    final failingTrack = _track('t2', coverPath: cover.path);
    final failingPlayer = _FakePlayer(current: failingTrack);
    final failingStore = _FakeLibraryStore(tracks: [failingTrack]);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpPage(
      tester,
      player: failingPlayer,
      store: failingStore,
      lyricsStore: _FakeLyricsStore()..documents['t2'] = document,
      appearance: MusicAppearanceStore(
        library: failingStore,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/fake/custom.png',
        ),
        initialStyle: const MusicLyricsStyle(backgroundTransparency: 1.0),
      ),
    );
    final failingCoverImage = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    final fallback = failingCoverImage.errorBuilder!(
      tester.element(blurFinder),
      Exception('decode failed'),
      null,
    );
    final fallbackBox = fallback as SizedBox;
    expect(
      (_rawImageProvider(fallbackBox.child! as Image) as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );

    // 背景为「歌曲封面」且封面读取失败：直接回退到预设，不再重试同一路径。
    await tester.pumpWidget(const SizedBox.shrink());
    final coverFallbackTrack = _track('t3', coverPath: cover.path);
    final coverFallbackStore = _FakeLibraryStore(tracks: [coverFallbackTrack]);
    await _pumpPage(
      tester,
      player: _FakePlayer(current: coverFallbackTrack),
      store: coverFallbackStore,
      lyricsStore: _FakeLyricsStore()..documents['t3'] = document,
      appearance: MusicAppearanceStore(
        library: coverFallbackStore,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.cover,
          presetId: 'ocean',
        ),
        initialStyle: const MusicLyricsStyle(backgroundTransparency: 1.0),
      ),
    );
    final coverFallbackImage = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    final coverFallback = coverFallbackImage.errorBuilder!(
      tester.element(blurFinder),
      Exception('decode failed'),
      null,
    );
    expect(
      (_rawImageProvider((coverFallback as SizedBox).child! as Image)
              as AssetImage)
          .assetName,
      'assets/music/backgrounds/ocean.jpg',
    );

    // 自定义背景（文件存在）+ 无封面：模糊自定义背景。
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpPage(
      tester,
      player: _FakePlayer(current: track),
      store: store,
      lyricsStore: lyricsStore,
      appearance: MusicAppearanceStore(
        library: store,
        initialBackground: MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: custom.path,
        ),
        initialStyle: const MusicLyricsStyle(backgroundTransparency: 1.0),
      ),
    );
    final customImage = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    expect(
      (_rawImageProvider(customImage) as FileImage).file.path,
      custom.path,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('软件渲染下模糊层降级为低分辨率双线性放大，不使用 ImageFiltered', (tester) async {
    softwareGpuRenderingNotifier.value = true;
    addTearDown(() => softwareGpuRenderingNotifier.value = false);
    final dir = _tempDir('np-blur-sw-');
    final cover = _tempPng(dir, 'cover.png');
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1', coverPath: cover.path);
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(backgroundTransparency: 0.5),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    final blurFinder = find.byKey(
      const ValueKey('music-now-playing-cover-blur'),
    );
    expect(blurFinder, findsOneWidget);
    expect(
      find.descendant(of: blurFinder, matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    final image = tester.widget<Image>(
      find.descendant(of: blurFinder, matching: find.byType(Image)),
    );
    final provider = image.image;
    expect(provider, isA<ResizeImage>());
    expect((provider as ResizeImage).width, 48);
    expect((provider.imageProvider as FileImage).file.path, cover.path);
    expect(image.filterQuality, FilterQuality.low);
    expect(tester.takeException(), isNull);
  });

  testWidgets('装饰背景与模糊层不进入语义树', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(2));
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      final appearance = MusicAppearanceStore(
        library: store,
        initialStyle: const MusicLyricsStyle(backgroundTransparency: 1.0),
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      final root = tester.getSemantics(find.byType(Scaffold));
      var imageNodes = 0;
      bool visit(SemanticsNode node) {
        if (node.flagsCollection.isImage) imageNodes++;
        node.visitChildren(visit);
        return true;
      }

      visit(root);
      expect(imageNodes, 0);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('背景面板在背景透明度 > 0 时提示封面模糊层覆盖所选背景', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(backgroundTransparency: 0.5),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openBackgroundSheet(tester);
    final note = find.byKey(const ValueKey('music-background-blur-note'));
    expect(note, findsOneWidget);
    expect(
      find.text('歌词样式背景透明度 > 0：正在叠加专辑封面模糊层，所选背景在 0% 时完全显示'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
  });

  testWidgets('从存储加载字体/对齐/背景透明度并生效', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(
      tracks: [track],
      styleConfig: <String, dynamic>{
        'fontFamily': 'mono',
        'fontSize': 'small',
        'alignment': 'left',
        'backgroundTransparency': 0.5,
        'baseColor': 'red',
        'highlightColor': 'cyan',
        'karaokeGradient': false,
      },
    );
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(_lineText(tester, 0).style?.fontFamily, 'Home Mono');
    expect(_lineText(tester, 0).textAlign, TextAlign.left);
    expect(_lineText(tester, 1).style?.fontFamily, 'Home Mono');
    expect(_lineText(tester, 1).textAlign, TextAlign.left);
    var scrim = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('music-now-playing-scrim')),
    );
    var colors =
        ((scrim.decoration as BoxDecoration).gradient! as LinearGradient)
            .colors;
    expect(colors[0].a, closeTo(0.14, 0.001));
    expect(
      tester
          .widget<Opacity>(
            find.byKey(const ValueKey('music-now-playing-cover-blur')),
          )
          .opacity,
      0.5,
    );
    await _openStyleSheet(tester);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-font-mono')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-style-align-left')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(const ValueKey('music-style-bg-transparency')),
          )
          .value,
      0.5,
    );
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下字体/对齐仍生效但背景透明度不产生遮罩', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.mono,
        alignment: MusicLyricAlignment.left,
        backgroundTransparency: 1.0,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
    );
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-cover-blur')),
      findsNothing,
    );
    expect(_lineText(tester, 0).style?.fontFamily, 'Home Mono');
    expect(_lineText(tester, 0).textAlign, TextAlign.left);
    expect(_lineText(tester, 1).style?.fontFamily, 'Home Mono');
    expect(_lineText(tester, 1).textAlign, TextAlign.left);
    expect(_lineText(tester, 0).style?.color, Colors.black);
    expect(_lineText(tester, 1).style?.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从存储加载样式与背景：自建外观与注入外观均生效', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(
      tracks: [track],
      styleConfig: <String, dynamic>{
        'fontSize': 'large',
        'baseColor': 'red',
        'highlightColor': 'cyan',
        'karaokeGradient': false,
      },
      backgroundConfig: <String, dynamic>{
        'kind': 'preset',
        'presetId': 'ocean',
        'customPath': '',
      },
    );
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;

    // 自建 appearance：页面加载存储中的外观配置并渲染。
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/ocean.jpg',
    );
    expect(_lineText(tester, 0).style?.fontSize, 22);
    expect(_lineText(tester, 0).style?.color, _cyan);
    expect(_lineText(tester, 1).style?.fontSize, 18);
    expect(_lineText(tester, 1).style?.color, _red);

    await tester.pumpWidget(const SizedBox.shrink());
    // 注入 appearance：页面不调用 load，由调用方负责；未 load 前保持初始值。
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(appearance.lyricsStyle.value, const MusicLyricsStyle());
    expect(appearance.background.value, const MusicBackground());
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    expect(_lineText(tester, 0).style?.fontSize, 18);
    expect(_lineText(tester, 1).style?.fontSize, 16);
    expect(_lineText(tester, 1).style?.color, _baseAuto);

    // 调用方显式 load 后，注入实例携带存储配置生效。
    await tester.pumpWidget(const SizedBox.shrink());
    await appearance.load();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(
      appearance.lyricsStyle.value,
      const MusicLyricsStyle(
        fontSize: MusicLyricFontSize.large,
        baseColor: MusicLyricColor.red,
        highlightColor: MusicLyricColor.cyan,
        karaokeGradient: false,
      ),
    );
    expect(
      appearance.background.value,
      const MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'ocean',
      ),
    );
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/ocean.jpg',
    );
    expect(_lineText(tester, 0).style?.fontSize, 22);
    expect(_lineText(tester, 0).style?.color, _cyan);
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板内容与当前选中标记，关闭生效', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    await _openBackgroundSheet(tester);

    expect(find.text('播放外观'), findsOneWidget);
    expect(find.text('播放样式'), findsOneWidget);
    expect(find.text('沉浸带背景与频谱，经典显示封面，极简纯黑'), findsOneWidget);
    expect(find.text('沉浸'), findsOneWidget);
    expect(find.text('经典封面'), findsOneWidget);
    expect(find.text('极简纯黑'), findsOneWidget);
    expect(find.text('播放背景'), findsOneWidget);
    expect(find.text('极光'), findsOneWidget);
    expect(find.text('暮色'), findsOneWidget);
    expect(find.text('海洋'), findsOneWidget);
    expect(find.text('森野'), findsOneWidget);
    expect(find.text('落日'), findsOneWidget);
    expect(find.text('午夜'), findsOneWidget);
    expect(find.text('樱雾'), findsOneWidget);
    expect(find.text('晨雾'), findsOneWidget);
    expect(find.text('歌曲封面'), findsOneWidget);
    expect(find.text('从相册选择…'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-style-immersive')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-style-classic')),
          )
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-style-minimal')),
          )
          .selected,
      isFalse,
    );
    for (final id in const ['forest', 'sunset', 'midnight', 'sakura', 'mist']) {
      expect(
        find.byKey(ValueKey('music-background-preset-$id')),
        findsOneWidget,
        reason: id,
      );
    }
    expect(
      find.byKey(const ValueKey('music-background-blur-note')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-background-preset-aurora')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-background-preset-dusk')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-background-preset-ocean')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-background-cover')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-background-custom')),
      findsOneWidget,
    );
    expect(_inPreset('aurora', find.byIcon(Icons.check)), findsOneWidget);
    expect(_inPreset('dusk', find.byIcon(Icons.check)), findsNothing);
    expect(_inPreset('ocean', find.byIcon(Icons.check)), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-background-cover')),
        matching: find.byIcon(Icons.check),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-background-custom')),
        matching: find.byIcon(Icons.check),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板切换预设：更新外观、落盘、弹回并迁移选中标记', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openBackgroundSheet(tester);

    await tester.tap(
      find.byKey(const ValueKey('music-background-preset-dusk')),
    );
    await tester.pumpAndSettle();
    expect(
      appearance.background.value,
      const MusicBackground(kind: MusicBackgroundKind.preset, presetId: 'dusk'),
    );
    expect(store.savedBackgrounds.last, <String, dynamic>{
      'kind': 'preset',
      'presetId': 'dusk',
      'customPath': '',
    });
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/dusk.jpg',
    );

    await _openBackgroundSheet(tester);
    expect(_inPreset('dusk', find.byIcon(Icons.check)), findsOneWidget);
    expect(_inPreset('aurora', find.byIcon(Icons.check)), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('music-background-preset-ocean')),
    );
    await tester.pumpAndSettle();
    expect(appearance.background.value.presetId, 'ocean');
    expect(store.savedBackgrounds.last['presetId'], 'ocean');
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/ocean.jpg',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板切换歌曲封面：更新外观、落盘、弹回并渲染封面', (tester) async {
    final dir = _tempDir('np-cover-');
    final cover = _tempPng(dir, 'cover.png');
    final track = _track('t1', coverPath: cover.path);
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openBackgroundSheet(tester);
    await tester.tap(find.byKey(const ValueKey('music-background-cover')));
    await tester.pumpAndSettle();

    expect(
      appearance.background.value,
      const MusicBackground(
        kind: MusicBackgroundKind.cover,
        presetId: 'aurora',
      ),
    );
    expect(store.savedBackgrounds.last, <String, dynamic>{
      'kind': 'cover',
      'presetId': 'aurora',
      'customPath': '',
    });
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    final background = _backgroundFileImage(tester);
    expect(background, isNotNull);
    expect((background!.image as FileImage).file.path, cover.path);

    await _openBackgroundSheet(tester);
    expect(_inPreset('aurora', find.byIcon(Icons.check)), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-background-cover')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    // 再切回预设恢复选中标记。
    await tester.tap(
      find.byKey(const ValueKey('music-background-preset-ocean')),
    );
    await tester.pumpAndSettle();
    expect(appearance.background.value.kind, MusicBackgroundKind.preset);
    expect(appearance.background.value.presetId, 'ocean');
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板自定义图片成功：写入存储、应用并弹回', (tester) async {
    final dir = _tempDir('np-custom-');
    final saved = _tempPng(dir, 'bg_saved.png');
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track])
      ..nextSavedPath = saved.path;
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final imagePicker = _FakeImagePicker()
      ..imagePick = MusicImagePick(name: 'photo.PNG', bytes: _testPng);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      imagePicker: imagePicker,
    );
    await _openBackgroundSheet(tester);
    await tester.tap(find.byKey(const ValueKey('music-background-custom')));
    await tester.pumpAndSettle();

    expect(imagePicker.imagePickCalls, 1);
    expect(imagePicker.chooserTitles, ['从相册选择…']);
    expect(store.savedImages, hasLength(1));
    expect(store.savedImages.single.bytes, _testPng);
    expect(store.savedImages.single.extension, 'png');
    expect(
      appearance.background.value,
      MusicBackground(
        kind: MusicBackgroundKind.custom,
        presetId: 'aurora',
        customPath: saved.path,
      ),
    );
    expect(store.savedBackgrounds.last, <String, dynamic>{
      'kind': 'custom',
      'presetId': 'aurora',
      'customPath': saved.path,
    });
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    final background = _backgroundFileImage(tester);
    expect(background, isNotNull);
    expect((background!.image as FileImage).file.path, saved.path);

    await _openBackgroundSheet(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-background-custom')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板自定义取消：无变化无提示且面板保留', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final imagePicker = _FakeImagePicker();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      imagePicker: imagePicker,
    );
    await _openBackgroundSheet(tester);
    await tester.tap(find.byKey(const ValueKey('music-background-custom')));
    await tester.pumpAndSettle();

    expect(imagePicker.imagePickCalls, 1);
    expect(appearance.background.value, const MusicBackground());
    expect(store.savedImages, isEmpty);
    expect(store.savedBackgrounds, isEmpty);
    expect(
      find.byKey(const ValueKey('music-background-feedback')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    // 取消后可再次触发。
    await tester.tap(find.byKey(const ValueKey('music-background-custom')));
    await tester.pumpAndSettle();
    expect(imagePicker.imagePickCalls, 2);
    expect(appearance.background.value, const MusicBackground());
    expect(store.savedImages, isEmpty);
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板自定义过大与 IMAGE_TOO_LARGE 提示图片过大', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final imagePicker = _FakeImagePicker()
      ..imagePick = MusicImagePick(
        name: 'big.jpg',
        bytes: Uint8List(kMaxMusicBackgroundBytes + 1),
      );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      imagePicker: imagePicker,
    );
    await _openBackgroundSheet(tester);
    await tester.tap(find.byKey(const ValueKey('music-background-custom')));
    await tester.pumpAndSettle();

    expect(find.text('图片过大（上限 8 MB）'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-background-feedback')),
      findsOneWidget,
    );
    expect(store.savedImages, isEmpty);
    expect(appearance.background.value, const MusicBackground());
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    imagePicker.imagePickError = PlatformException(
      code: 'IMAGE_TOO_LARGE',
      message: 'too big',
    );
    await tester.tap(find.byKey(const ValueKey('music-background-custom')));
    await tester.pumpAndSettle();
    expect(imagePicker.imagePickCalls, 2);
    expect(find.text('图片过大（上限 8 MB）'), findsOneWidget);
    expect(store.savedImages, isEmpty);
    expect(appearance.background.value, const MusicBackground());
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板自定义失败映射：读取失败与存储失败提示，随后可成功', (tester) async {
    final dir = _tempDir('np-fail-');
    final saved = _tempPng(dir, 'after.png');
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final imagePicker = _FakeImagePicker()
      ..imagePickError = PlatformException(
        code: 'READ_FAILED',
        message: '磁盘错误',
      );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      imagePicker: imagePicker,
    );
    await _openBackgroundSheet(tester);

    final custom = find.byKey(const ValueKey('music-background-custom'));
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.text('无法读取所选图片'), findsOneWidget);
    expect(store.savedImages, isEmpty);
    expect(appearance.background.value, const MusicBackground());
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    imagePicker.imagePickError = StateError('boom');
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.text('无法读取所选图片'), findsOneWidget);
    expect(store.savedImages, isEmpty);
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    // 取图成功但存储失败 → 同样提示读取失败。
    imagePicker.imagePickError = null;
    imagePicker.imagePick = MusicImagePick(name: 'ok.png', bytes: _testPng);
    store.saveImageError = StateError('disk full');
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.text('无法读取所选图片'), findsOneWidget);
    expect(store.savedImages, hasLength(1));
    expect(appearance.background.value, const MusicBackground());
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    // 修复后成功应用并弹回。
    store.saveImageError = null;
    store.nextSavedPath = saved.path;
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(store.savedImages, hasLength(2));
    expect(appearance.background.value.kind, MusicBackgroundKind.custom);
    expect(appearance.background.value.customPath, saved.path);
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景面板选图挂起时禁用重复点击与其他选项', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final pending = Completer<MusicImagePick?>();
    final imagePicker = _FakeImagePicker()..pendingImagePick = pending;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      imagePicker: imagePicker,
    );
    await _openBackgroundSheet(tester);

    final custom = find.byKey(const ValueKey('music-background-custom'));
    await tester.tap(custom);
    await tester.pump();
    expect(imagePicker.imagePickCalls, 1);

    await tester.tap(custom, warnIfMissed: false);
    await tester.pump();
    expect(imagePicker.imagePickCalls, 1);

    await tester.tap(
      find.byKey(const ValueKey('music-background-preset-dusk')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(appearance.background.value, const MusicBackground());
    expect(store.savedBackgrounds, isEmpty);
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );

    pending.complete(null);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-background-feedback')),
      findsNothing,
    );

    // 恢复可交互：预设可正常切换并弹回。
    await tester.tap(
      find.byKey(const ValueKey('music-background-preset-dusk')),
    );
    await tester.pumpAndSettle();
    expect(appearance.background.value.presetId, 'dusk');
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('背景缺失/非法/错误回退到预设图', (tester) async {
    final dir = _tempDir('np-fallback-');
    final cover = _tempPng(dir, 'cover.png');

    // 封面背景但无 coverPath → preset。
    var track = _track('t1');
    var player = _FakePlayer(current: track);
    var store = _FakeLibraryStore(tracks: [track]);
    var lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: MusicAppearanceStore(
        library: store,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.cover,
        ),
      ),
    );
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // 自定义路径不存在 → preset。
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: MusicAppearanceStore(
        library: store,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/nonexistent/definitely-missing-bg.png',
        ),
      ),
    );
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // 非法 presetId → aurora。
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: MusicAppearanceStore(
        library: store,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.preset,
          presetId: 'neon',
        ),
      ),
    );
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // 封面背景存在封面文件时渲染 Image.file；errorBuilder 回退到指定预设。
    track = _track('t1', coverPath: cover.path);
    player = _FakePlayer(current: track);
    store = _FakeLibraryStore(tracks: [track]);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: MusicAppearanceStore(
        library: store,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.cover,
          presetId: 'dusk',
        ),
      ),
    );
    final backgroundImage = _backgroundFileImage(tester);
    expect(backgroundImage, isNotNull);
    expect((backgroundImage!.image as FileImage).file.path, cover.path);
    final fallback = backgroundImage.errorBuilder!(
      tester.element(find.byKey(const ValueKey('music-now-playing-page'))),
      Exception('decode failed'),
      null,
    );
    expect(fallback, isA<Image>());
    expect(
      ((fallback as Image).image as AssetImage).assetName,
      'assets/music/backgrounds/dusk.jpg',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('底部播放控制：曲目信息、播放暂停、上一首与下一首', (tester) async {
    final track = _track('t1', title: '夜曲', artist: '周杰伦', album: '十一月的萧邦');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 65),
      playing: false,
      hasPrevious: true,
      hasNext: true,
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('周杰伦 · 十一月的萧邦'), findsOneWidget);
    expect(find.text('01:05'), findsOneWidget);
    expect(find.text('03:20'), findsOneWidget);

    final playToggle = find.byKey(
      const ValueKey('music-now-playing-play-toggle'),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: playToggle, matching: find.byType(Icon)),
          )
          .icon,
      LucideIcons.play,
    );
    expect(tester.widget<IconButton>(playToggle).tooltip, '播放');

    await tester.tap(playToggle);
    await tester.pump();
    expect(player.toggleCalls, 1);
    expect(player.playing, isTrue);
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: playToggle, matching: find.byType(Icon)),
          )
          .icon,
      LucideIcons.pause,
    );
    expect(tester.widget<IconButton>(playToggle).tooltip, '暂停');

    await tester.tap(playToggle);
    await tester.pump();
    expect(player.toggleCalls, 2);
    expect(player.playing, isFalse);
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: playToggle, matching: find.byType(Icon)),
          )
          .icon,
      LucideIcons.play,
    );

    final previous = find.byKey(const ValueKey('music-now-playing-previous'));
    final next = find.byKey(const ValueKey('music-now-playing-next'));
    expect(tester.widget<IconButton>(previous).onPressed, isNotNull);
    expect(tester.widget<IconButton>(next).onPressed, isNotNull);
    await tester.tap(previous);
    await tester.pump();
    await tester.tap(next);
    await tester.pump();
    expect(player.previousCalls, 1);
    expect(player.nextCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无上一首/下一首时按钮禁用且不触发', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      hasPrevious: false,
      hasNext: false,
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    final previous = find.byKey(const ValueKey('music-now-playing-previous'));
    final next = find.byKey(const ValueKey('music-now-playing-next'));
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    expect(tester.widget<IconButton>(next).onPressed, isNull);
    await tester.tap(previous, warnIfMissed: false);
    await tester.tap(next, warnIfMissed: false);
    await tester.pump();
    expect(player.previousCalls, 0);
    expect(player.nextCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进度条拖动：拖动中不被播放刷新覆盖、松手 seek、时间更新；点击可 seek', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 20),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    final sliderFinder = find.byKey(
      const ValueKey('music-now-playing-progress'),
    );
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.1, 1e-6));
    expect(find.text('00:20'), findsOneWidget);
    expect(find.text('03:20'), findsOneWidget);

    // 拖动中：本地值生效，不立即 seek。
    tester.widget<Slider>(sliderFinder).onChanged!(0.8);
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));
    expect(player.seeks, isEmpty);

    // 播放器位置刷新不应覆盖拖动中的本地值。
    player.setPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));
    expect(find.text('00:30'), findsOneWidget);

    // 松手 seek 到 200s * 0.8 = 160s（02:40）。
    tester.widget<Slider>(sliderFinder).onChangeEnd!(0.8);
    await tester.pump();
    await tester.pump();
    expect(player.seeks, [const Duration(seconds: 160)]);
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));
    expect(find.text('02:40'), findsOneWidget);

    // 后续播放位置生效。
    player.setPosition(const Duration(seconds: 40));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.2, 1e-6));
    expect(find.text('00:40'), findsOneWidget);

    // 轻点滑块同样 seek。
    await tester.tap(sliderFinder);
    await tester.pumpAndSettle();
    expect(player.seeks, hasLength(2));
    expect(player.seeks.last.inMilliseconds, closeTo(100000, 10000));
    expect(tester.takeException(), isNull);
  });

  testWidgets('进度条松手 seek 挂起时保持拖动目标值，完成后清除本地值', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 20),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    final sliderFinder = find.byKey(
      const ValueKey('music-now-playing-progress'),
    );
    final gate = Completer<void>();
    player.seekGate = gate;

    tester.widget<Slider>(sliderFinder).onChanged!(0.8);
    await tester.pump();
    tester.widget<Slider>(sliderFinder).onChangeEnd!(0.8);
    await tester.pump();

    // seek 尚未完成：位置仍是 20s（0.1），但滑块保持目标 0.8 不回弹。
    expect(player.seeks, [const Duration(seconds: 160)]);
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));
    expect(find.text('00:20'), findsOneWidget);

    // 播放器刷新旧位置也不覆盖拖动目标。
    player.setPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));

    // seek 完成：位置更新到 160s（02:40），本地值清除后仍为 0.8。
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.8, 1e-6));
    expect(find.text('02:40'), findsOneWidget);

    // 本地值已清除：后续真实位置推进直接反映在滑块上。
    player.setPosition(const Duration(seconds: 40));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.2, 1e-6));
    expect(find.text('00:40'), findsOneWidget);

    // 新的 seek 挂起时用户又拖动到别处：旧 seek 完成不清除新目标。
    final gate2 = Completer<void>();
    player.seekGate = gate2;
    tester.widget<Slider>(sliderFinder).onChangeEnd!(0.8);
    await tester.pump();
    tester.widget<Slider>(sliderFinder).onChanged!(0.5);
    await tester.pump();
    gate2.complete();
    await tester.pump();
    await tester.pump();
    expect(player.seeks.last, const Duration(seconds: 160));
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.5, 1e-6));
    expect(tester.takeException(), isNull);
  });

  testWidgets('无当前曲目时安全占位：禁用控制、空态与导入不崩', (tester) async {
    final player = _FakePlayer(
      current: null,
      duration: Duration.zero,
      hasPrevious: false,
      hasNext: false,
    );
    final store = _FakeLibraryStore();
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    expect(find.byKey(const ValueKey('music-now-playing-page')), findsOne);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('00:00'), findsNWidgets(2));
    final playToggle = find.byKey(
      const ValueKey('music-now-playing-play-toggle'),
    );
    expect(tester.widget<IconButton>(playToggle).onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-previous')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('music-now-playing-next')),
          )
          .onPressed,
      isNull,
    );
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('music-now-playing-progress')),
    );
    expect(slider.value, 0.0);
    expect(slider.onChanged, isNull);
    expect(slider.onChangeEnd, isNull);
    expect(lyricsStore.loadCalls, isEmpty);

    await tester.tap(playToggle, warnIfMissed: false);
    await tester.pump();
    expect(player.toggleCalls, 0);

    // 空态导入取消：不崩、无变化。
    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pumpAndSettle();
    expect(picker.lyricsPickCalls, 1);
    expect(lyricsStore.attached, isEmpty);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('卸载清理：移除监听、注入的外观不被释放、迟到结果安全忽略', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final document = LrcParser.parse('[00:00.00]第一行\n[00:04.00]第二行');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    expect(find.text('第一行'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // 注入的外观不被页面释放。
    expect(appearance.lyricsStyle.value, const MusicLyricsStyle());
    // 卸载后各来源变化不会触发已销毁页面的 setState。
    player.setPosition(const Duration(seconds: 4));
    lyricsStore.changes.value++;
    appearance.lyricsStyle.value = const MusicLyricsStyle(
      fontSize: MusicLyricFontSize.large,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('自建外观与迟到加载：卸载后安全释放并忽略结果', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final pending = Completer<LrcDocument?>();
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..pendingLoads['t1'] = pending;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(find.text('加载中…'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(LrcParser.parse('[00:00.00]迟到歌词'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换 player：监听与高亮跟随新播放器，旧播放器不再驱动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final track = _track('t1');
    final document = LrcParser.parse('[00:00.00]第一行\n[00:04.00]第二行');
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final playerA = _FakePlayer(current: track);
    final playerB = _FakePlayer(
      current: track,
      position: const Duration(seconds: 5),
    );

    Widget build(_FakePlayer player) => _app(
      MusicNowPlayingPage(
        key: const ValueKey('page'),
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        picker: _FakePicker(),
        imagePicker: _FakeImagePicker(),
      ),
    );

    await tester.pumpWidget(build(playerA));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    await tester.pumpWidget(build(playerB));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);

    playerA.setPosition(const Duration(seconds: 1));
    await tester.pump();
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    playerB.setPosition(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-1')));
    await tester.pump();
    expect(playerB.seeks, [const Duration(seconds: 4)]);
    expect(playerA.seeks, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('切曲时 generation 丢弃过期加载；卸载后迟到的加载与导入被忽略', (tester) async {
    final t1 = _track('t1', title: '第一首');
    final t2 = _track('t2', title: '第二首');
    final load1 = Completer<LrcDocument?>();
    final load2 = Completer<LrcDocument?>();
    final lyricsStore = _FakeLyricsStore()
      ..pendingLoads['t1'] = load1
      ..pendingLoads['t2'] = load2;
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2]);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(find.text('加载中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(lyricsStore.loadCalls, ['t1']);

    player.setCurrent(t2);
    await tester.pumpAndSettle();
    expect(lyricsStore.loadCalls, ['t1', 't2']);
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.text('第二首'), findsOneWidget);

    // 旧曲目的迟到结果被 generation 丢弃。
    load1.complete(LrcParser.parse('[00:00.00]旧曲歌词'));
    await tester.pump();
    await tester.pump();
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.text('旧曲歌词'), findsNothing);

    load2.complete(LrcParser.parse('[00:00.00]新曲歌词'));
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsNothing);
    expect(find.text('新曲歌词'), findsOneWidget);
    expect(find.text('旧曲歌词'), findsNothing);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    await tester.pumpWidget(const SizedBox.shrink());

    // 导入选择器挂起时卸载页面：迟到的选择结果不写入、不抛异常。
    final track3 = _track('t3', title: '第三首', sourceName: '第三首.mp3');
    final pendingPick = Completer<MusicLyricsPick?>();
    final picker = _FakePicker()..pendingLyricsPick = pendingPick;
    final store3 = _FakeLibraryStore(tracks: [track3]);
    final lyrics3 = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: _FakePlayer(current: track3),
      store: store3,
      lyricsStore: lyrics3,
      picker: picker,
    );
    await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
    await tester.pump();
    expect(picker.lyricsPickCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    pendingPick.complete(_pick('第三首.lrc', '[00:00.00]迟到导入'));
    await tester.pump();
    expect(lyrics3.attached, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lyricsStore.changes 且 lyricsPath 变化时触发重载', (tester) async {
    final track = _track('t1', title: '曲目一');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(find.text('暂无歌词'), findsOneWidget);

    lyricsStore.documents['t1'] = LrcParser.parse('[00:00.00]外挂歌词');
    store.replaceTrack(track.copyWith(lyricsPath: '/music/lyrics/t1.lrc'));
    lyricsStore.changes.value++;
    await tester.pumpAndSettle();
    expect(find.text('外挂歌词'), findsOneWidget);
    expect(find.text('暂无歌词'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步行语义暴露选中状态且仅朗读一次文本', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(6));
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
      );

      final activeNode = _lineSemantics(tester, 0);
      expect(activeNode.flagsCollection.isSelected, Tristate.isTrue);
      expect(activeNode.flagsCollection.isButton, isTrue);
      expect(activeNode.label, '第0行');
      final otherNode = _lineSemantics(tester, 1);
      expect(otherNode.flagsCollection.isSelected, Tristate.isFalse);
      expect(otherNode.flagsCollection.isButton, isTrue);
      expect(otherNode.label, '第1行');

      player.setPosition(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(
        _lineSemantics(tester, 0).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      expect(
        _lineSemantics(tester, 2).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(_lineText(tester, 2).style?.fontWeight, FontWeight.w600);
      expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);
      expect(find.text('第0行'), findsOneWidget);
      expect(find.text('第2行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('基础色色块语义含 tap 动作，读屏激活后更新样式', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(2));
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      final appearance = MusicAppearanceStore(library: store);
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      await _openStyleSheet(tester);

      final red = find.byKey(const ValueKey('music-style-base-red'));
      final node = tester.getSemantics(red);
      expect(node.label, '红色');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isSelected, Tristate.isFalse);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final autoNode = tester.getSemantics(
        find.byKey(const ValueKey('music-style-base-auto')),
      );
      expect(autoNode.flagsCollection.isSelected, Tristate.isTrue);

      // 读屏双击语义动作：无需触摸即可切换颜色并落盘。
      tester.binding.performSemanticsAction(
        SemanticsActionEvent(
          type: SemanticsAction.tap,
          viewId: tester.view.viewId,
          nodeId: node.id,
        ),
      );
      await tester.pump();
      expect(appearance.lyricsStyle.value.baseColor, MusicLyricColor.red);
      expect(store.savedStyles.last['baseColor'], 'red');
      expect(_lineText(tester, 1).style?.color, _red);
      expect(
        tester.getSemantics(red).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('music-style-base-auto')))
            .flagsCollection
            .isSelected,
        Tristate.isFalse,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('背景面板选项带选中与 tap 语义，读屏激活可切换背景', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      await _openBackgroundSheet(tester);

      final aurora = tester.getSemantics(
        find.byKey(const ValueKey('music-background-preset-aurora')),
      );
      expect(aurora.label, '极光');
      expect(aurora.flagsCollection.isButton, isTrue);
      expect(aurora.flagsCollection.isSelected, Tristate.isTrue);
      expect(aurora.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      final dusk = tester.getSemantics(
        find.byKey(const ValueKey('music-background-preset-dusk')),
      );
      expect(dusk.label, '暮色');
      expect(dusk.flagsCollection.isButton, isTrue);
      expect(dusk.flagsCollection.isSelected, Tristate.isFalse);
      expect(dusk.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      final cover = tester.getSemantics(
        find.byKey(const ValueKey('music-background-cover')),
      );
      expect(cover.label, '歌曲封面');
      expect(cover.flagsCollection.isButton, isTrue);
      expect(cover.flagsCollection.isSelected, Tristate.isFalse);
      expect(cover.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      final custom = tester.getSemantics(
        find.byKey(const ValueKey('music-background-custom')),
      );
      expect(custom.label, '从相册选择…');
      expect(custom.flagsCollection.isButton, isTrue);
      expect(custom.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      tester.binding.performSemanticsAction(
        SemanticsActionEvent(
          type: SemanticsAction.tap,
          viewId: tester.view.viewId,
          nodeId: dusk.id,
        ),
      );
      await tester.pumpAndSettle();
      expect(appearance.background.value.presetId, 'dusk');
      expect(
        find.byKey(const ValueKey('music-background-sheet')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('更多默认播放背景可切换、渲染并持久化', (tester) async {
    final track = _track('bg-more', title: '更多背景');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openBackgroundSheet(tester);

    final forest = find.byKey(const ValueKey('music-background-preset-forest'));
    await tester.ensureVisible(forest);
    await tester.pumpAndSettle();
    await tester.tap(forest);
    await tester.pumpAndSettle();
    expect(
      appearance.background.value,
      const MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'forest',
      ),
    );
    expect(store.savedBackgrounds.last, <String, dynamic>{
      'kind': 'preset',
      'presetId': 'forest',
      'customPath': '',
    });
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/forest.jpg',
    );

    await _openBackgroundSheet(tester);
    expect(_inPreset('forest', find.byIcon(Icons.check)), findsOneWidget);
    final midnight = find.byKey(
      const ValueKey('music-background-preset-midnight'),
    );
    await tester.ensureVisible(midnight);
    await tester.pumpAndSettle();
    await tester.tap(midnight);
    await tester.pumpAndSettle();
    expect(appearance.background.value.presetId, 'midnight');
    expect(store.savedBackgrounds.last['presetId'], 'midnight');
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/midnight.jpg',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放样式：沉浸/经典封面/极简纯黑切换、渲染与持久化', (tester) async {
    final dir = _tempDir('fqapp-np-style-');
    final cover = _tempPng(dir, 'cover.png');
    final track = _track('style-1', title: '样式测试', coverPath: cover.path);
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()
      ..documents[track.id] = LrcParser.parse(
        '[00:00.00]第一行歌词\n[00:02.00]第二行歌词',
      );
    final appearance = MusicAppearanceStore(library: store);
    final spectrum = _FakeSpectrum(
      initial: MusicSpectrumState(
        active: true,
        bars: List<double>.filled(kSpectrumBarCount, 0.4),
        samplingRate: 44100,
      ),
    );
    addTearDown(spectrum.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      spectrum: spectrum,
    );
    expect(_backgroundAssetImage(tester), isNotNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );

    await _openBackgroundSheet(tester);
    final classicNode = tester.getSemantics(
      find.byKey(const ValueKey('music-playback-style-classic')),
    );
    expect(classicNode.label, '经典封面');
    expect(classicNode.flagsCollection.isButton, isTrue);
    expect(classicNode.flagsCollection.isSelected, Tristate.isFalse);
    expect(
      classicNode.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
    );

    await tester.tap(
      find.byKey(const ValueKey('music-playback-style-classic')),
    );
    await tester.pumpAndSettle();
    expect(appearance.playbackStyle.value, MusicPlaybackStyle.classic);
    expect(store.savedPlaybackStyles.last, const <String, dynamic>{
      'style': 'classic',
    });
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-style-classic')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .getSemantics(
            find.byKey(const ValueKey('music-playback-style-classic')),
          )
          .flagsCollection
          .isSelected,
      Tristate.isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    final classicCover = find.byKey(
      const ValueKey('music-now-playing-classic-cover'),
    );
    expect(classicCover, findsOneWidget);
    expect(
      find.descendant(of: classicCover, matching: find.byType(Image)),
      findsOneWidget,
    );
    expect(_backgroundAssetImage(tester), isNotNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );

    await _openBackgroundSheet(tester);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-style-minimal')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(appearance.playbackStyle.value, MusicPlaybackStyle.minimal);
    expect(store.savedPlaybackStyles.last, const <String, dynamic>{
      'style': 'minimal',
    });
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsOneWidget,
    );
    expect(_backgroundAssetImage(tester), isNull);
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );

    await _openBackgroundSheet(tester);
    expect(
      find.byKey(const ValueKey('music-background-minimal-note')),
      findsOneWidget,
    );
    expect(find.text('极简纯黑样式不显示播放背景，切换其它播放样式后生效'), findsOneWidget);
    const forestKey = ValueKey('music-background-preset-forest');
    expect(tester.widget<InkWell>(find.byKey(forestKey)).onTap, isNull);
    expect(
      tester
          .widget<InkWell>(find.byKey(const ValueKey('music-background-cover')))
          .onTap,
      isNull,
    );
    expect(
      tester
          .widget<InkWell>(
            find.byKey(const ValueKey('music-background-custom')),
          )
          .onTap,
      isNull,
    );
    await tester.tap(
      find.byKey(const ValueKey('music-playback-style-immersive')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-background-minimal-note')),
      findsNothing,
    );
    expect(tester.widget<InkWell>(find.byKey(forestKey)).onTap, isNotNull);
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(appearance.playbackStyle.value, MusicPlaybackStyle.immersive);
    expect(store.savedPlaybackStyles.last, const <String, dynamic>{
      'style': 'immersive',
    });
    expect(_backgroundAssetImage(tester), isNotNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('从存储恢复经典播放样式且无封面时显示占位唱片', (tester) async {
    final track = _track('style-nocover', title: '无封面样式');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track])
      ..playbackStyleConfigData = const <String, dynamic>{'style': 'classic'};
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    final classicCover = find.byKey(
      const ValueKey('music-now-playing-classic-cover'),
    );
    expect(classicCover, findsOneWidget);
    expect(
      find.descendant(of: classicCover, matching: find.byType(Image)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: classicCover,
        matching: find.byIcon(LucideIcons.disc),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏忽略经典与极简样式，不渲染封面或纯黑背景', (tester) async {
    final track = _track('style-eink', title: '墨水屏样式');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialPlaybackStyle: MusicPlaybackStyle.classic,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );
    expect(_backgroundAssetImage(tester), isNull);
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);

    await appearance.setPlaybackStyle(MusicPlaybackStyle.minimal);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('经典封面文件缺失时回退到占位唱片', (tester) async {
    final track = _track(
      'style-missing',
      title: '缺失封面',
      coverPath: '/no/such/cover.png',
    );
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track])
      ..playbackStyleConfigData = const <String, dynamic>{'style': 'classic'};
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();
    final classicCover = find.byKey(
      const ValueKey('music-now-playing-classic-cover'),
    );
    expect(classicCover, findsOneWidget);
    expect(
      find.descendant(
        of: classicCover,
        matching: find.byIcon(LucideIcons.disc),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏 320dp：长标题长歌词、样式面板与背景面板均不溢出', (tester) async {
    final longTitle = '很长的歌曲标题' * 8;
    final longArtist = '很长的歌手名' * 6;
    final track = _track(
      'long',
      title: longTitle,
      artist: longArtist,
      album: '专辑',
    );
    final document = LrcParser.parse(
      '[00:00.00]${'很长的歌词内容' * 12}\n'
      '[00:02.00]第二行\n'
      '[00:04.00]${'Long lyric token ' * 16}',
    );
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['long'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      size: const Size(320, 640),
    );
    expect(find.text('第二行'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _openStyleSheet(tester);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('music-lyrics-style-sheet')))
          .width,
      lessThanOrEqualTo(320.5),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();

    await _openBackgroundSheet(tester);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('music-background-sheet')))
          .width,
      lessThanOrEqualTo(320.5),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();

    // 空态在 320dp 下同样不溢出且可点到导入按钮。
    await tester.pumpWidget(const SizedBox.shrink());
    final emptyPlayer = _FakePlayer(current: track);
    await _pumpPage(
      tester,
      player: emptyPlayer,
      store: store,
      lyricsStore: _FakeLyricsStore(),
      size: const Size(320, 640),
    );
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-now-playing-import')), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('矮屏 + 2.0 字号缩放：页面、空态与两个面板均不溢出', (tester) async {
    final document = LrcParser.parse(_syncedLines(12));
    final track = _track(
      't1',
      title: '矮屏曲标题' * 4,
      artist: '歌手' * 4,
      album: '专辑' * 4,
    );
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 4),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      textScale: 2.0,
      size: const Size(320, 360),
    );
    expect(find.byKey(const ValueKey('music-now-playing-page')), findsOne);
    expect(tester.takeException(), isNull);

    await _openStyleSheet(tester);
    expect(
      find.byKey(const ValueKey('music-lyrics-style-sheet')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();

    await _openBackgroundSheet(tester);
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();

    // 空态在矮屏 + 大字号下同样不溢出。
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpPage(
      tester,
      player: _FakePlayer(current: track, position: const Duration(seconds: 4)),
      store: store,
      lyricsStore: _FakeLyricsStore(),
      textScale: 2.0,
      size: const Size(320, 360),
    );
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌词样式大字号 + 1.5 缩放：320dp 不溢出且字号生效', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]${'大字号歌词内容' * 10}\n'
      '[00:02.00]第二行\n[00:04.00]第三行',
    );
    final track = _track('t1', title: '大字曲', sourceName: '大字曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(fontSize: MusicLyricFontSize.large),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      textScale: 1.5,
      size: const Size(320, 640),
    );

    expect(_lineText(tester, 0).style?.fontSize, 22);
    expect(_lineText(tester, 1).style?.fontSize, 18);
    expect(tester.takeException(), isNull);

    await _openStyleSheet(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏 1280dp：内容居中且两面板宽度不超过 640', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      size: const Size(1280, 800),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester
          .getCenter(
            find.byKey(const ValueKey('music-now-playing-play-toggle')),
          )
          .dx,
      closeTo(640, 0.5),
    );

    await _openStyleSheet(tester);
    final styleRect = tester.getRect(
      find.byKey(const ValueKey('music-lyrics-style-sheet')),
    );
    expect(styleRect.width, lessThanOrEqualTo(640.5));
    expect(styleRect.center.dx, closeTo(640, 0.5));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();

    await _openBackgroundSheet(tester);
    final backgroundRect = tester.getRect(
      find.byKey(const ValueKey('music-background-sheet')),
    );
    expect(backgroundRect.width, lessThanOrEqualTo(640.5));
    expect(backgroundRect.center.dx, closeTo(640, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词渲染：positionTick 单推即可更新早期词高亮、当前词渐变与后续词基础色', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>Hello <00:10.50>world<00:11.50>\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(milliseconds: 10750),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    Text wordText(int index, int word) => tester.widget<Text>(
      find.byKey(ValueKey('music-now-playing-word-$index-$word')),
    );
    Finder wordGradient(int index, int word) =>
        find.byKey(ValueKey('music-now-playing-word-gradient-$index-$word'));

    // 初始 10.75s：词 0 已唱（高亮色），词 1 进行中（渐变），wordEnd 尚未到。
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(wordGradient(0, 0), findsNothing);
    expect(wordText(0, 0).data, 'Hello ');
    expect(wordText(0, 0).style?.color, Colors.white);
    expect(wordText(0, 0).style?.fontSize, 18);
    expect(wordText(0, 0).style?.fontWeight, FontWeight.w600);
    expect(wordGradient(0, 1), findsOneWidget);
    final mask = tester.widget<ShaderMask>(wordGradient(0, 1));
    expect(mask.blendMode, BlendMode.srcIn);
    expect(mask.child, isA<Text>());
    expect((mask.child as Text).style?.color, Colors.white);
    expect(wordText(0, 1).data, 'world');

    // 仅推 positionTick（不 notifyListeners、不改 player.position）：切到
    // 10.25s，词 0 进入渐变、词 1 回到基础色。
    player.positionTick.value = const Duration(milliseconds: 10250);
    await tester.pump();
    expect(wordGradient(0, 0), findsOneWidget);
    expect(wordText(0, 0).style?.color, Colors.white);
    expect(wordGradient(0, 1), findsNothing);
    expect(wordText(0, 1).style?.color, _baseAuto);
    expect(player.position, const Duration(milliseconds: 10750));

    // 继续单推 ticker 到 11.5s（wordEnd）：两个词都完成高亮，无渐变。
    player.positionTick.value = const Duration(milliseconds: 11500);
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(wordGradient(0, 0), findsNothing);
    expect(wordGradient(0, 1), findsNothing);
    expect(wordText(0, 0).style?.color, Colors.white);
    expect(wordText(0, 1).style?.color, Colors.white);
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词末词使用 wordEnd；到达 wordEnd 后保持高亮', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>A<00:10.50>B<00:11.50>\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 11),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 11.0s：末词 10.5–11.5（wordEnd）进度 0.5。
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-1')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-0-0')),
          )
          .style
          ?.color,
      Colors.white,
    );

    // 11.5s：末词完成，高亮且无渐变（仍停留活动行）。
    player.positionTick.value = const Duration(milliseconds: 11500);
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-0-1')),
          )
          .style
          ?.color,
      Colors.white,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词末词无 wordEnd 时回退到下一行开始时间 karaokeLineEnd', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>A<00:10.50>B\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 12),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 末词 10.5s 起，终点 = 下一行 20s；12s 时仍处于渐变中。
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词末词无 wordEnd 与下一行时回退到 trackDuration', (tester) async {
    final document = LrcParser.parse('[00:10.00]<00:10.00>A<00:10.50>B');
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 15),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 末词终点 = 曲目时长 30s；15s 时进度约 0.23 → 仍渐变。
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-1')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-0-0')),
          )
          .style
          ?.color,
      Colors.white,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词末词无 wordEnd/trackDuration 时按字符数回退时长', (tester) async {
    final document = LrcParser.parse('[00:10.00]<00:10.00>A<00:10.50>B');
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 11),
      duration: Duration.zero,
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 行文本 "AB" 2 字：lineEnd = 10s + max(1200, 2*220) = 11.2s。
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-1')),
      findsOneWidget,
    );
    player.positionTick.value = const Duration(milliseconds: 11200);
    await tester.pump();
    expect(find.byType(ShaderMask), findsNothing);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-0-1')),
          )
          .style
          ?.color,
      Colors.white,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭逐字渐变后逐词行退化为整行高亮文本且无逐词 key', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>Hello <00:10.50>world<00:11.50>\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(milliseconds: 10250),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialStyle: const MusicLyricsStyle(karaokeGradient: false),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );

    expect(find.byType(ShaderMask), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsNothing,
    );
    final active = _lineText(tester, 0);
    expect(active.data, 'Hello world');
    expect(active.style?.color, Colors.white);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏逐词行无渐变与逐词 key，整行黑色加粗', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>Hello <00:10.50>world<00:11.50>\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(milliseconds: 10250),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      eink: true,
    );

    expect(find.byType(ShaderMask), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-0')),
      findsNothing,
    );
    final active = _lineText(tester, 0);
    expect(active.data, 'Hello world');
    expect(active.style?.color, Colors.black);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
  });

  testWidgets('混合文档：无词行保留整行 ShaderMask，逐词行仅活动时按词渲染', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]整行词\n'
      '[00:10.00]<00:10.00>逐<00:10.50>词\n'
      '[00:20.00]末尾',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 1),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 第 0 行无词：整行 ShaderMask 回归（key 直接落在 ShaderMask 上）。
    final wholeMask = find.byKey(
      const ValueKey('music-now-playing-gradient-0'),
    );
    expect(wholeMask, findsOneWidget);
    expect(tester.widget<ShaderMask>(wholeMask), isA<ShaderMask>());
    expect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
      findsNothing,
    );
    // 非活动的逐词行仍为普通整行文本。
    expect(
      find.byKey(const ValueKey('music-now-playing-word-1-0')),
      findsNothing,
    );

    // 切到第 1 行（逐词行）15s：第 1 行的末词渐变，第 0 行恢复普通文本。
    player.setPosition(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsNothing,
    );
    final wordLineKey = find.byKey(
      const ValueKey('music-now-playing-gradient-1'),
    );
    expect(wordLineKey, findsOneWidget);
    expect(tester.widget<KeyedSubtree>(wordLineKey), isA<KeyedSubtree>());
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-1-0')),
          )
          .data,
      '逐',
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-1-1')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-now-playing-word-1-1')),
          )
          .data,
      '词',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 超长无空格逐词内部换行且不整行缩放', (tester) async {
    final longWord = '超长逐词歌词片段' * 8;
    final anotherWord = '${'很长的英文单词' * 6}word';
    final document = LrcParser.parse(
      '[00:00.00]<00:00.00>$longWord<00:02.00>$anotherWord<00:04.00>',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 1),
      duration: const Duration(seconds: 10),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      size: const Size(320, 640),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-gradient-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-word-0-1')),
      findsOneWidget,
    );
    // 不再整行包 FittedBox 等比缩小；长词由内部 Text 在可用宽度内换行。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-now-playing-line-0')),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
    final wordRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
    );
    expect(wordRect.left, greaterThanOrEqualTo(0));
    expect(wordRect.right, lessThanOrEqualTo(320));
    expect(wordRect.height, greaterThan(30));
    final lineRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-line-0')),
    );
    expect(lineRect.height, greaterThan(55));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 长逐词行按宽度自动换行且行高正常', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]'
      '<00:00.00>逐词歌词第一段'
      '<00:00.50>逐词歌词第二段'
      '<00:01.00>逐词歌词第三段'
      '<00:01.50>逐词歌词第四段'
      '<00:02.00>逐词歌词第五段'
      '<00:02.50>逐词歌词第六段'
      '<00:03.00>逐词歌词第七段'
      '<00:03.50>逐词歌词第八段',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(milliseconds: 1750),
      duration: const Duration(seconds: 10),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      size: const Size(320, 640),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-now-playing-line-0')),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
    final firstRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
    );
    final lastRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-word-0-7')),
    );
    // 多词跨行换行，而不是被整体压到单行里。
    expect(lastRect.top, greaterThan(firstRect.top + 10));
    expect(firstRect.left, greaterThanOrEqualTo(0));
    expect(firstRect.right, lessThanOrEqualTo(320));
    expect(lastRect.left, greaterThanOrEqualTo(0));
    expect(lastRect.right, lessThanOrEqualTo(320));
    final lineRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-line-0')),
    );
    expect(lineRect.height, greaterThan(55));
    expect(lineRect.height, lessThan(400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('textScale 2.0 下逐词 Text 禁用内部缩放，只缩放一次且字号与非逐词行一致', (tester) async {
    final document = LrcParser.parse(
      '[00:00.00]<00:00.00>done<00:02.00>mid<00:04.00>next<00:06.00>',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(seconds: 3),
      duration: const Duration(seconds: 10),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      textScale: 2.0,
    );

    // 三个词分别覆盖高亮、渐变占位与基础色三条 Text 分支。
    for (var i = 0; i < 3; i++) {
      final text = tester.widget<Text>(
        find.byKey(ValueKey('music-now-playing-word-0-$i')),
      );
      expect(text.textScaler, TextScaler.noScaling);
      expect(text.style?.fontSize, 18);
      expect(text.style?.fontWeight, FontWeight.w600);
      expect(text.style?.height, 1.4);
    }
    expect(
      find.byKey(const ValueKey('music-now-playing-word-gradient-0-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // WidgetSpan 自动按 2.0 缩放一次：实际绘制尺寸应等于同 style 文本
    // 使用线性 2.0 textScaler 的普通 TextPainter 尺寸，而不是 4 倍。
    final wordText = tester.widget<Text>(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
    );
    final scaledPainter = TextPainter(
      text: TextSpan(text: 'done', style: wordText.style),
      textDirection: TextDirection.ltr,
      textScaler: const TextScaler.linear(2.0),
    )..layout();
    final wordRect = tester.getRect(
      find.byKey(const ValueKey('music-now-playing-word-0-0')),
    );
    expect(wordRect.height, closeTo(scaledPainter.height, 0.5));
    // 先按 18 排版再 2x 变换与直接按 36 排版有约 1% 的字形取整差异，
    // 远小于二次缩放（4x）的偏差。
    expect(wordRect.width, closeTo(scaledPainter.width, 3.0));
    expect(wordRect.height, closeTo(18 * 1.4 * 2, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('逐词行点击仍 seek 到行时间', (tester) async {
    final document = LrcParser.parse(
      '[00:10.00]<00:10.00>Hello <00:10.50>world<00:11.50>\n'
      '[00:20.00]下一行',
    );
    final track = _track('t1');
    final player = _FakePlayer(
      current: track,
      position: const Duration(milliseconds: 10250),
      duration: const Duration(seconds: 30),
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-0')));
    await tester.pump();
    expect(player.seeks, [const Duration(seconds: 10)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未注入桌面歌词服务时不渲染桌面歌词按钮', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-desktop-lyrics')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面歌词按钮随状态切换图标颜色、语义与反馈', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final desktopLyrics = _FakeDesktopLyrics();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      desktopLyrics: desktopLyrics,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );
    expect(button, findsOneWidget);
    Icon icon() => tester.widget<Icon>(
      find.descendant(of: button, matching: find.byType(Icon)).first,
    );
    expect(icon().icon, LucideIcons.captions);
    expect(icon().size, 22);
    expect(icon().color, Colors.white);
    var semantics = tester.getSemantics(button);
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(semantics.flagsCollection.isToggled, Tristate.isFalse);
    expect(semantics.label, contains('桌面歌词'));
    expect(
      find.byKey(const ValueKey('music-now-playing-feedback')),
      findsNothing,
    );

    await tester.tap(button);
    await tester.pump();
    expect(desktopLyrics.toggleCalls, 1);
    expect(desktopLyrics.enabled.value, isTrue);
    expect(_feedbackText('桌面歌词已开启'), findsOneWidget);
    final palette = HomePalette.of(
      tester.element(find.byType(MusicNowPlayingPage)),
    );
    expect(icon().color, palette.accentFill);
    semantics = tester.getSemantics(button);
    expect(semantics.flagsCollection.isToggled, Tristate.isTrue);
    expect(desktopLyrics.disposeCalls, 0);

    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.disabled;
    await tester.tap(button);
    await tester.pump();
    expect(desktopLyrics.toggleCalls, 2);
    expect(desktopLyrics.enabled.value, isFalse);
    expect(_feedbackText('桌面歌词已关闭'), findsOneWidget);
    expect(icon().color, Colors.white);
    semantics = tester.getSemantics(button);
    expect(semantics.flagsCollection.isToggled, Tristate.isFalse);
    expect(tester.takeException(), isNull);
    semanticsHandle.dispose();
  });

  testWidgets('桌面歌词权限拒绝与不支持、失败结果均有反馈', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final desktopLyrics = _FakeDesktopLyrics();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      desktopLyrics: desktopLyrics,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );

    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.permissionDenied;
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText('未获得悬浮窗权限，桌面歌词未开启'), findsOneWidget);

    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.unsupported;
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText('当前设备不支持桌面歌词'), findsOneWidget);

    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.failed;
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText('桌面歌词开启失败'), findsOneWidget);

    desktopLyrics.toggleError = StateError('channel broke');
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText('桌面歌词开启失败'), findsOneWidget);
    expect(desktopLyrics.enabled.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('权限请求后回到前台自动启用桌面歌词', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final desktopLyrics = _FakeDesktopLyrics();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      desktopLyrics: desktopLyrics,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );
    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.permissionRequired;
    await tester.tap(button);
    await tester.pump();
    expect(_feedbackText('请在系统设置中允许「显示在其他应用上层」以开启桌面歌词'), findsOneWidget);
    expect(desktopLyrics.enableAfterPermissionCalls, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(desktopLyrics.enableAfterPermissionCalls, 1);
    expect(desktopLyrics.enabled.value, isTrue);
    expect(_feedbackText('桌面歌词已开启'), findsOneWidget);
    expect(
      tester.getSemantics(button).flagsCollection.isToggled,
      Tristate.isTrue,
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(desktopLyrics.enableAfterPermissionCalls, 1);
    expect(tester.takeException(), isNull);
    semanticsHandle.dispose();
  });

  testWidgets('权限请求后回到前台被拒绝或失败时提示对应结果', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final desktopLyrics = _FakeDesktopLyrics();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      desktopLyrics: desktopLyrics,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );

    desktopLyrics.toggleOutcome = MusicDesktopLyricsOutcome.permissionRequired;
    await tester.tap(button);
    await tester.pump();
    desktopLyrics.enableOutcome = MusicDesktopLyricsOutcome.permissionDenied;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(desktopLyrics.enableAfterPermissionCalls, 1);
    expect(desktopLyrics.enabled.value, isFalse);
    expect(_feedbackText('未获得悬浮窗权限，桌面歌词未开启'), findsOneWidget);
    expect(
      tester.getSemantics(button).flagsCollection.isToggled,
      Tristate.isFalse,
    );

    await tester.tap(button);
    await tester.pump();
    desktopLyrics.enableOutcome = MusicDesktopLyricsOutcome.unsupported;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(desktopLyrics.enableAfterPermissionCalls, 2);
    expect(_feedbackText('当前设备不支持桌面歌词'), findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    desktopLyrics.enableOutcome = MusicDesktopLyricsOutcome.failed;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(desktopLyrics.enableAfterPermissionCalls, 3);
    expect(_feedbackText('桌面歌词开启失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semanticsHandle.dispose();
  });

  testWidgets('替换桌面歌词控制器时复位等待权限标记', (tester) async {
    final track = _track('t1');
    final first = _FakeDesktopLyrics();
    final second = _FakeDesktopLyrics();
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    Widget page(MusicDesktopLyrics desktopLyrics) => _app(
      MusicNowPlayingPage(
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        picker: _FakePicker(),
        imagePicker: _FakeImagePicker(),
        desktopLyrics: desktopLyrics,
      ),
    );
    await tester.binding.setSurfaceSize(const Size(390, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(page(first));
    await tester.pumpAndSettle();
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );
    first.toggleOutcome = MusicDesktopLyricsOutcome.permissionRequired;
    await tester.tap(button);
    await tester.pump();
    expect(first.toggleCalls, 1);

    await tester.pumpWidget(page(second));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(second.enableAfterPermissionCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下开启桌面歌词图标为黑色且语义为已开启', (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    final track = _track('t1');
    final player = _FakePlayer(current: track, position: Duration.zero);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final desktopLyrics = _FakeDesktopLyrics(enabled: true);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      desktopLyrics: desktopLyrics,
      eink: true,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-desktop-lyrics'),
    );
    expect(button, findsOneWidget);
    final icon = tester.widget<Icon>(
      find.descendant(of: button, matching: find.byType(Icon)).first,
    );
    expect(icon.color, Colors.black);
    expect(
      tester.getSemantics(button).flagsCollection.isToggled,
      Tristate.isTrue,
    );
    expect(tester.takeException(), isNull);
    semanticsHandle.dispose();
  });

  testWidgets('环境频谱层：active 时显示于背景之上，样式/帧更新 painter 且不拦截底部按钮', (tester) async {
    final track = _track('t1', title: '频谱曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final spectrum = _FakeSpectrum(
      initial: MusicSpectrumState(
        active: true,
        bars: List<double>.filled(kSpectrumBarCount, 0.4),
        samplingRate: 44100,
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      spectrum: spectrum,
    );
    final palette = HomePalette.of(
      tester.element(find.byType(MusicNowPlayingPage)),
    );
    final layer = find.byKey(const ValueKey('music-now-playing-spectrum'));
    expect(layer, findsOneWidget);
    expect(
      find.ancestor(of: layer, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: layer, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
    SpectrumVisualizerPainter painter() =>
        tester.widget<CustomPaint>(layer).painter! as SpectrumVisualizerPainter;

    final first = painter();
    expect(first.form, SpectrumForm.neonBars);
    expect(
      first.colors,
      resolveSpectrumColors(SpectrumColorMode.neon, palette),
    );
    expect(first.opacity, 0.32);
    expect(first.bars, spectrum.state.value.bars);
    // 背景层 + 内容（SafeArea）仍在，频谱层不替换现有结构。
    expect(
      find.byKey(const ValueKey('music-now-playing-close')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-play-toggle')),
      findsOneWidget,
    );

    // 切换样式 notifier：painter 形态与配色同步更新。
    appearance.spectrumStyle.value = const MusicSpectrumStyle(
      form: SpectrumForm.radialAurora,
      colorMode: SpectrumColorMode.theme,
    );
    await tester.pump();
    final styled = painter();
    expect(styled.form, SpectrumForm.radialAurora);
    expect(
      styled.colors,
      resolveSpectrumColors(SpectrumColorMode.theme, palette),
    );
    expect(styled.colors.every((color) => color == palette.accentFill), isTrue);
    expect(styled.opacity, 0.32);

    // bars 更新 → 新 painter 且 shouldRepaint 为 true。
    final nextBars = List<double>.generate(
      kSpectrumBarCount,
      (i) => (i + 1) / kSpectrumBarCount,
    );
    spectrum.state.value = MusicSpectrumState(
      active: true,
      bars: nextBars,
      samplingRate: 44100,
    );
    await tester.pump();
    final next = painter();
    expect(next.bars, nextBars);
    expect(next.shouldRepaint(styled), isTrue);

    // 频谱层不拦截底部控制按钮点击。
    expect(player.toggleCalls, 0);
    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-play-toggle')),
    );
    await tester.pump();
    expect(player.toggleCalls, 1);
    expect(spectrum.stopCalls, 0, reason: '页面不主动启停频谱');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    appearance.dispose();
  });

  testWidgets('环境频谱层：inactive/空 bars 不显示，active 后出现，再次 inactive 移除', (
    tester,
  ) async {
    final track = _track('t1', title: '频谱曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final spectrum = _FakeSpectrum();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      spectrum: spectrum,
    );
    final layer = find.byKey(const ValueKey('music-now-playing-spectrum'));
    expect(layer, findsNothing);

    // inactive 但 bars 非空：仍不显示。
    spectrum.state.value = MusicSpectrumState(
      active: false,
      bars: List<double>.filled(kSpectrumBarCount, 0.5),
    );
    await tester.pump();
    expect(layer, findsNothing);

    // active 但 bars 为空：不显示。
    spectrum.state.value = const MusicSpectrumState(active: true);
    await tester.pump();
    expect(layer, findsNothing);

    // active + bars 非空：出现。
    spectrum.state.value = MusicSpectrumState(
      active: true,
      bars: List<double>.filled(kSpectrumBarCount, 0.5),
    );
    await tester.pump();
    expect(layer, findsOneWidget);

    // 再次 inactive：移除。
    spectrum.state.value = const MusicSpectrumState();
    await tester.pump();
    expect(layer, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    appearance.dispose();
  });

  testWidgets('环境频谱层：墨水屏不渲染（即使 active + 注入样式）', (tester) async {
    final track = _track('t1', title: '频谱曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final spectrum = _FakeSpectrum(
      initial: MusicSpectrumState(
        active: true,
        bars: List<double>.filled(kSpectrumBarCount, 0.5),
      ),
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      spectrum: spectrum,
      eink: true,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsNothing,
    );
    expect(find.byType(CustomPaint), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏播放页：模式按钮循环切换，设置按钮打开播放设置面板', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    final modeButton = find.byKey(
      const ValueKey('music-now-playing-play-mode'),
    );
    expect(modeButton, findsOneWidget);
    expect(player.playbackSettings.mode, MusicPlaybackMode.list);
    expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
    final playBefore = tester.getCenter(
      find.byKey(const ValueKey('music-now-playing-play-toggle')),
    );

    await tester.tap(modeButton);
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.repeatOne);
    expect(find.byTooltip('播放模式：单曲循环'), findsOneWidget);
    expect(
      tester
          .getCenter(
            find.byKey(const ValueKey('music-now-playing-play-toggle')),
          )
          .dx,
      closeTo(playBefore.dx, 0.01),
    );

    await tester.tap(modeButton);
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.shuffle);
    expect(find.byTooltip('播放模式：随机播放'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-playback-settings')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    expect(find.text('播放设置'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('music-mode-shuffle')))
          .selected,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('music-mode-list')));
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.list);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsNothing,
    );
    expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无当前曲目时全屏页播放设置按钮仍可用', (tester) async {
    final player = _FakePlayer();
    final store = _FakeLibraryStore();
    final lyricsStore = _FakeLyricsStore();
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    final button = find.byKey(
      const ValueKey('music-now-playing-playback-settings'),
    );
    expect(button, findsOneWidget);
    final widget = tester.widget<IconButton>(button);
    expect(widget.onPressed, isNotNull);
    expect(widget.disabledColor, Colors.white.withValues(alpha: 0.32));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板桌面歌词入口：打开独立样式面板、标题语义与关闭返回', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final track = _track('t1', title: '夜曲');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);

      // 旧调用不传 appearance：完全省略桌面歌词区。
      await tester.pumpWidget(
        _app(Scaffold(body: MusicPlaybackSettingsSheet(player: player))),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-settings-open')),
        findsNothing,
      );
      expect(find.text('桌面歌词样式'), findsNothing);
      expect(find.text('桌面歌词样式…'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      await _openPlaybackSettings(tester);
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-settings-open')),
        findsOneWidget,
      );
      expect(find.text('桌面歌词样式'), findsOneWidget);
      expect(
        find.text(
          '桌面悬浮、顶部胶囊与状态栏歌词共用样式：字号、颜色、渐变和行数，不影响全屏歌词样式；状态栏宽度/位置在显示方式下方单独调整',
        ),
        findsOneWidget,
      );
      expect(find.text('桌面歌词样式…'), findsOneWidget);
      // 未注入 desktopLyrics 时不显示「显示方式」块（兼容旧调用）。
      expect(find.text('显示方式'), findsNothing);
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-mode-panel')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-mode-capsule')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-mode-status-bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-status-bar-layout')),
        findsNothing,
      );

      final open = find.byKey(
        const ValueKey('music-desktop-lyrics-settings-open'),
      );
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await tester.pumpAndSettle();

      final sheet = find.byKey(
        const ValueKey('music-desktop-lyrics-style-sheet'),
      );
      expect(sheet, findsOneWidget);
      final rect = tester.getRect(sheet);
      expect(rect.width, lessThanOrEqualTo(640.5));
      expect(rect.height, lessThanOrEqualTo(640 * 0.85 + 0.5));
      final material = tester.widget<Material>(sheet);
      expect(material.color, HomePalette.of(tester.element(sheet)).surface);
      expect(
        material.borderRadius,
        const BorderRadius.vertical(top: Radius.circular(20)),
      );
      final headerText = find.descendant(
        of: sheet,
        matching: find.text('桌面歌词样式'),
      );
      expect(headerText, findsOneWidget);
      final headerNode = tester.getSemantics(headerText);
      expect(headerNode.label, '桌面歌词样式');
      expect(headerNode.flagsCollection.isHeader, isTrue);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
            )
            .tooltip,
        '关闭',
      );
      // 默认值：字号 20 sp、自动颜色、卡拉OK 开、2 行、顶部。
      expect(
        tester
            .widget<Slider>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-font-size-slider'),
              ),
            )
            .value,
        20.0,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-font-size-value'),
              ),
            )
            .data,
        '20 sp',
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-lines-2')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-position-top')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('music-desktop-lyrics-karaoke-toggle')),
            )
            .value,
        isTrue,
      );
      // 行数/位置 chips 与色块触控热区均不小于 48×48dp。
      for (final key in const [
        'music-desktop-lyrics-lines-2',
        'music-desktop-lyrics-position-top',
        'music-desktop-lyrics-base-auto',
      ]) {
        final size = tester.getSize(find.byKey(ValueKey(key)));
        expect(size.width, greaterThanOrEqualTo(48.0), reason: key);
        expect(size.height, greaterThanOrEqualTo(48.0), reason: key);
      }

      await tester.tap(
        find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
      );
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      // 关闭样式面板后回到播放设置面板。
      expect(
        find.byKey(const ValueKey('music-playback-settings-sheet')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playback-settings-sheet')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('播放设置面板显示方式：默认桌面悬浮，关闭态与开启态均可切换并调用 setDisplayMode', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    try {
      final track = _track('t1', title: '模式曲');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      final desktopLyrics = _FakeDesktopLyrics();
      addTearDown(desktopLyrics.dispose);
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
      );
      await _openPlaybackSettings(tester);
      final panelFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-panel'),
      );
      final capsuleFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-capsule'),
      );
      final statusBarFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-status-bar'),
      );
      await tester.ensureVisible(panelFinder);
      await tester.pumpAndSettle();
      expect(find.text('显示方式'), findsOneWidget);
      expect(
        find.text(
          '三种方式共用悬浮窗权限与下方样式；桌面悬浮可拖动，顶部胶囊固定在状态栏下方（仿灵动岛），状态栏歌词为悬浮在状态栏区域的透明文字条；跨应用显示，轻触胶囊展开或收起',
        ),
        findsOneWidget,
      );
      expect(find.text('桌面悬浮歌词'), findsOneWidget);
      expect(find.text('顶部胶囊歌词'), findsOneWidget);
      expect(find.text('状态栏歌词'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
      expect(
        tester.getSemantics(panelFinder).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(capsuleFinder).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      expect(
        tester.getSemantics(statusBarFinder).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      // 非状态栏模式隐藏布局区。
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-status-bar-layout')),
        findsNothing,
      );
      // 显示方式芯片使用默认 48dp 触控高度。
      for (final finder in [panelFinder, capsuleFinder, statusBarFinder]) {
        final size = tester.getSize(finder);
        expect(size.width, greaterThanOrEqualTo(48.0));
        expect(size.height, greaterThanOrEqualTo(48.0));
      }
      // 保留原有桌面歌词样式标题、说明与入口。
      expect(find.text('桌面歌词样式'), findsOneWidget);
      expect(
        find.text(
          '桌面悬浮、顶部胶囊与状态栏歌词共用样式：字号、颜色、渐变和行数，不影响全屏歌词样式；状态栏宽度/位置在显示方式下方单独调整',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-settings-open')),
        findsOneWidget,
      );

      // 关闭态显示提示；仅更新显示方式偏好，不改变启用状态。
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      expect(find.text('桌面歌词当前已关闭；选择显示方式后，请在播放页点顶栏「桌面歌词」按钮开启'), findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);
      expect(desktopLyrics.enabled.value, isFalse);
      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(
        tester.getSemantics(capsuleFinder).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsOneWidget);

      // 开启态：提示隐藏，仍可切回桌面悬浮。
      desktopLyrics.setEnabled(true);
      await tester.pump();
      expect(disabledHintFinder, findsNothing);
      await tester.tap(panelFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
        MusicDesktopLyricsMode.panel,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsNothing);

      // 注入失败结果：显示失败反馈、禁用并选中新模式，不抛出。
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.capsule,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(find.text('桌面歌词开启失败'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      final palette = HomePalette.of(
        tester.element(
          find.byKey(const ValueKey('music-playback-settings-sheet')),
        ),
      );
      final feedback = tester.widget<Text>(feedbackFinder);
      expect(feedback.style?.fontSize, 12);
      expect(feedback.style?.color, palette.accentFill);
      expect(disabledHintFinder, findsOneWidget);

      // 成功切换后清空失败反馈，开启态提示隐藏。
      desktopLyrics.setDisplayModeOutcome = null;
      desktopLyrics.setEnabled(true);
      await tester.pump();
      expect(disabledHintFinder, findsNothing);
      await tester.tap(panelFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsNothing);
      expect(
        find.byKey(const ValueKey('music-playback-settings-sheet')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('显示方式反馈映射：权限拒绝/需授权/不支持文案，成功切换清空', (tester) async {
    final track = _track('feedback', title: '反馈曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final desktopLyrics = _FakeDesktopLyrics();
    addTearDown(desktopLyrics.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      desktopLyrics: desktopLyrics,
    );
    await _openPlaybackSettings(tester);
    final panelFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-panel'),
    );
    final capsuleFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-capsule'),
    );
    final feedbackFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-feedback'),
    );
    await tester.ensureVisible(capsuleFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-disabled-hint')),
      findsOneWidget,
    );

    const cases = <(MusicDesktopLyricsOutcome, String)>[
      (MusicDesktopLyricsOutcome.permissionDenied, '未获得悬浮窗权限，桌面歌词未开启'),
      (
        MusicDesktopLyricsOutcome.permissionRequired,
        '请在系统设置中允许「显示在其他应用上层」以开启桌面歌词',
      ),
      (MusicDesktopLyricsOutcome.unsupported, '当前设备不支持桌面歌词'),
      (MusicDesktopLyricsOutcome.failed, '桌面歌词开启失败'),
    ];
    for (final (outcome, text) in cases) {
      desktopLyrics.setDisplayModeOutcome = outcome;
      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget, reason: '$outcome');
      expect(feedbackFinder, findsOneWidget, reason: '$outcome');
      expect(
        tester.widget<Text>(feedbackFinder).style?.fontSize,
        12,
        reason: '$outcome',
      );
      expect(
        tester.widget<ChoiceChip>(capsuleFinder).selected,
        isTrue,
        reason: '$outcome',
      );
    }
    expect(desktopLyrics.enabled.value, isFalse);
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);

    // 成功切换（enabled）清空反馈并开启。
    desktopLyrics.setDisplayModeOutcome = null;
    desktopLyrics.setEnabled(true);
    await tester.pump();
    await tester.tap(panelFinder);
    await tester.pumpAndSettle();
    expect(
      desktopLyrics.setDisplayModeCalls.last,
      MusicDesktopLyricsMode.panel,
    );
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
    expect(desktopLyrics.enabled.value, isTrue);
    expect(feedbackFinder, findsNothing);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-disabled-hint')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板 appearance 为空时仍显示方式三芯片但隐藏样式与状态栏布局区', (tester) async {
    final player = _FakePlayer(current: _track('t1', title: '空外观'));
    final desktopLyrics = _FakeDesktopLyrics();
    addTearDown(desktopLyrics.dispose);
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: MusicPlaybackSettingsSheet(
            player: player,
            desktopLyrics: desktopLyrics,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    // 未注入 appearance：显示方式芯片仍可用（含第三芯片），但样式区隐藏。
    expect(find.text('显示方式'), findsOneWidget);
    expect(find.text('桌面悬浮歌词'), findsOneWidget);
    expect(find.text('顶部胶囊歌词'), findsOneWidget);
    expect(find.text('状态栏歌词'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-panel')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-capsule')),
      findsOneWidget,
    );
    final statusBarFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-status-bar'),
    );
    expect(statusBarFinder, findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-disabled-hint')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-feedback')),
      findsNothing,
    );
    expect(find.text('桌面歌词样式'), findsNothing);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-settings-open')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-status-bar-layout')),
      findsNothing,
    );
    expect(desktopLyrics.setDisplayModeCalls, isEmpty);

    // 切到状态栏歌词：仅保存模式偏好；无 appearance 仍不显示布局区/兜底按钮。
    await tester.ensureVisible(statusBarFinder);
    await tester.pumpAndSettle();
    await tester.tap(statusBarFinder);
    await tester.pumpAndSettle();
    expect(desktopLyrics.setDisplayModeCalls, [
      MusicDesktopLyricsMode.statusBar,
    ]);
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
    expect(desktopLyrics.enabled.value, isFalse);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-status-bar-layout')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-status-bar-hint')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
      ),
      findsNothing,
    );
    expect(find.text('状态栏歌词布局'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板显示方式：状态栏歌词芯片可切换并复用关闭态/开启态/失败反馈', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final track = _track('status-mode', title: '状态栏模式');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      final desktopLyrics = _FakeDesktopLyrics();
      addTearDown(desktopLyrics.dispose);
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
      );
      await _openPlaybackSettings(tester);
      final panelFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-panel'),
      );
      final capsuleFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-capsule'),
      );
      final statusBarFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-status-bar'),
      );
      final layoutFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-layout'),
      );
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      await tester.ensureVisible(statusBarFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
      expect(layoutFinder, findsNothing);

      // 关闭态：点击第三芯片仅保存模式偏好，选中并显示布局区。
      await tester.tap(statusBarFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.statusBar,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(
        tester.getSemantics(statusBarFinder).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsOneWidget);
      expect(layoutFinder, findsOneWidget);

      // 开启态切回面板：布局区与关闭态提示隐藏。
      desktopLyrics.setEnabled(true);
      await tester.pump();
      expect(disabledHintFinder, findsNothing);
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-panel');
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.statusBar,
        MusicDesktopLyricsMode.panel,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(layoutFinder, findsNothing);
      expect(feedbackFinder, findsNothing);

      // 再切状态栏成功。
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.statusBar,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(layoutFinder, findsOneWidget);
      expect(feedbackFinder, findsNothing);

      // 注入失败：显示失败反馈、禁用并选中新芯片，布局区仍按当前模式显示。
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.statusBar,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isTrue);
      expect(find.text('桌面歌词开启失败'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);
      expect(layoutFinder, findsOneWidget);

      // 异常同样映射为失败反馈，不抛出。
      desktopLyrics.setDisplayModeOutcome = null;
      desktopLyrics.setDisplayModeError = StateError('channel broke');
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-panel');
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.panel,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(find.text('桌面歌词开启失败'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);

      // 权限拒绝映射沿用现有反馈。
      desktopLyrics.setDisplayModeError = null;
      desktopLyrics.setDisplayModeOutcome =
          MusicDesktopLyricsOutcome.permissionDenied;
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-panel');
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(find.text('未获得悬浮窗权限，桌面歌词未开启'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      expect(layoutFinder, findsNothing);

      // 成功切换后清空反馈。
      desktopLyrics.setDisplayModeOutcome = null;
      desktopLyrics.setEnabled(true);
      await tester.pump();
      await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('状态栏歌词布局区：默认读数/滑杆范围、实时写入持久化，切换模式隐藏', (tester) async {
    final track = _track('status-layout', title: '布局曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final desktopLyrics = _FakeDesktopLyrics(
      enabled: true,
      initialMode: MusicDesktopLyricsMode.statusBar,
    );
    addTearDown(desktopLyrics.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      desktopLyrics: desktopLyrics,
    );
    await _openPlaybackSettings(tester);
    final layoutFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-layout'),
    );
    await tester.ensureVisible(layoutFinder);
    await tester.pumpAndSettle();
    expect(layoutFinder, findsOneWidget);
    expect(find.text('状态栏歌词布局'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-status-bar-hint')),
      findsOneWidget,
    );
    expect(
      find.text('透明文字条悬浮在状态栏区域，可调整位置与宽度避开时间、图标和挖孔；触摸可穿透，不影响下拉通知栏'),
      findsOneWidget,
    );
    expect(find.text('显示宽度'), findsOneWidget);
    expect(find.text('水平位置'), findsOneWidget);
    expect(find.text('垂直位置'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-fallback-hint'),
      ),
      findsOneWidget,
    );
    expect(find.text('若歌词被系统状态栏遮挡或看不清，可改用顶部胶囊兜底'), findsOneWidget);
    expect(find.text('使用顶部胶囊兜底'), findsOneWidget);
    final fallbackFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
    );
    expect(fallbackFinder, findsOneWidget);

    final widthSliderFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
    );
    final horizontalSliderFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-horizontal-slider'),
    );
    final verticalSliderFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-vertical-slider'),
    );
    final widthValueFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-width-value'),
    );
    final horizontalValueFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-horizontal-value'),
    );
    final verticalValueFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-vertical-value'),
    );

    // 默认值：宽度 60%、水平 0 dp、垂直 0 dp。
    final widthSlider = tester.widget<Slider>(widthSliderFinder);
    expect(widthSlider.value, 0.6);
    expect(widthSlider.min, 0.3);
    expect(widthSlider.max, 1.0);
    expect(widthSlider.divisions, 14);
    final horizontalSlider = tester.widget<Slider>(horizontalSliderFinder);
    expect(horizontalSlider.value, 0.0);
    expect(horizontalSlider.min, -120.0);
    expect(horizontalSlider.max, 120.0);
    expect(horizontalSlider.divisions, 24);
    final verticalSlider = tester.widget<Slider>(verticalSliderFinder);
    expect(verticalSlider.value, 0.0);
    expect(verticalSlider.min, -12.0);
    expect(verticalSlider.max, 12.0);
    expect(verticalSlider.divisions, 24);
    expect(widthSlider.label, '显示宽度');
    expect(widthSlider.semanticFormatterCallback?.call(0.6), '60%');
    expect(widthSlider.semanticFormatterCallback?.call(1.0), '100%');
    expect(horizontalSlider.label, '水平位置');
    expect(horizontalSlider.semanticFormatterCallback?.call(30), '+30 dp');
    expect(horizontalSlider.semanticFormatterCallback?.call(-40), '-40 dp');
    expect(horizontalSlider.semanticFormatterCallback?.call(0), '0 dp');
    expect(verticalSlider.label, '垂直位置');
    expect(verticalSlider.semanticFormatterCallback?.call(-3), '-3 dp');
    expect(verticalSlider.semanticFormatterCallback?.call(2), '+2 dp');
    expect(tester.widget<Text>(widthValueFinder).data, '60%');
    expect(tester.widget<Text>(horizontalValueFinder).data, '0 dp');
    expect(tester.widget<Text>(verticalValueFinder).data, '0 dp');
    for (final readout in [
      widthValueFinder,
      horizontalValueFinder,
      verticalValueFinder,
    ]) {
      expect(
        find.ancestor(of: readout, matching: find.byType(ExcludeSemantics)),
        findsOneWidget,
      );
    }
    // 滑杆与兜底按钮触控高度不小于 48dp。
    for (final finder in [
      widthSliderFinder,
      horizontalSliderFinder,
      verticalSliderFinder,
      fallbackFinder,
    ]) {
      expect(tester.getSize(finder).height, greaterThanOrEqualTo(48.0));
    }
    expect(tester.getSize(fallbackFinder).width, greaterThanOrEqualTo(48.0));

    // 宽度：0.6 -> 0.75，读数与持久化同步。
    tester.widget<Slider>(widthSliderFinder).onChanged!(0.75);
    await tester.pumpAndSettle();
    expect(appearance.desktopLyricsStyle.value.statusBarWidthFraction, 0.75);
    expect(tester.widget<Text>(widthValueFinder).data, '75%');
    expect(tester.widget<Slider>(widthSliderFinder).value, 0.75);
    expect(store.savedDesktopLyricsStyles, hasLength(1));
    expect(store.savedDesktopLyricsStyles.last['statusBarWidthFraction'], 0.75);
    expect(store.savedDesktopLyricsStyles.last['fontSize'], 20.0);
    expect(store.savedDesktopLyricsStyles.last['baseColor'], 'auto');

    // 水平：+30 dp / -40 dp，保留宽度且读数带符号格式。
    tester.widget<Slider>(horizontalSliderFinder).onChanged!(30);
    await tester.pumpAndSettle();
    expect(appearance.desktopLyricsStyle.value.statusBarHorizontalOffset, 30.0);
    expect(tester.widget<Text>(horizontalValueFinder).data, '+30 dp');
    expect(tester.widget<Slider>(horizontalSliderFinder).value, 30.0);
    expect(store.savedDesktopLyricsStyles, hasLength(2));
    expect(store.savedDesktopLyricsStyles.last['statusBarWidthFraction'], 0.75);
    expect(
      store.savedDesktopLyricsStyles.last['statusBarHorizontalOffset'],
      30.0,
    );

    tester.widget<Slider>(horizontalSliderFinder).onChanged!(-40);
    await tester.pumpAndSettle();
    expect(
      appearance.desktopLyricsStyle.value.statusBarHorizontalOffset,
      -40.0,
    );
    expect(tester.widget<Text>(horizontalValueFinder).data, '-40 dp');
    expect(
      store.savedDesktopLyricsStyles.last['statusBarHorizontalOffset'],
      -40.0,
    );

    // 垂直：-3 dp / +2 dp。
    tester.widget<Slider>(verticalSliderFinder).onChanged!(-3);
    await tester.pumpAndSettle();
    expect(appearance.desktopLyricsStyle.value.statusBarVerticalOffset, -3.0);
    expect(tester.widget<Text>(verticalValueFinder).data, '-3 dp');
    expect(store.savedDesktopLyricsStyles, hasLength(4));
    expect(
      store.savedDesktopLyricsStyles.last['statusBarVerticalOffset'],
      -3.0,
    );
    expect(
      store.savedDesktopLyricsStyles.last['statusBarHorizontalOffset'],
      -40.0,
    );

    tester.widget<Slider>(verticalSliderFinder).onChanged!(2);
    await tester.pumpAndSettle();
    expect(appearance.desktopLyricsStyle.value.statusBarVerticalOffset, 2.0);
    expect(tester.widget<Text>(verticalValueFinder).data, '+2 dp');
    expect(store.savedDesktopLyricsStyles.last['statusBarVerticalOffset'], 2.0);

    // 外部更新 notifier 时读数与滑杆实时跟随。
    appearance.desktopLyricsStyle.value = appearance.desktopLyricsStyle.value
        .copyWith(statusBarWidthFraction: 0.9, statusBarVerticalOffset: 5);
    await tester.pump();
    expect(tester.widget<Slider>(widthSliderFinder).value, 0.9);
    expect(tester.widget<Text>(widthValueFinder).data, '90%');
    expect(tester.widget<Slider>(verticalSliderFinder).value, 5.0);
    expect(tester.widget<Text>(verticalValueFinder).data, '+5 dp');

    // 切到其他模式隐藏布局区，样式值保持不变。
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-capsule');
    expect(layoutFinder, findsNothing);
    expect(widthSliderFinder, findsNothing);
    expect(horizontalSliderFinder, findsNothing);
    expect(verticalSliderFinder, findsNothing);
    expect(fallbackFinder, findsNothing);
    expect(find.text('状态栏歌词布局'), findsNothing);
    expect(appearance.desktopLyricsStyle.value.statusBarWidthFraction, 0.9);
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-panel');
    expect(layoutFinder, findsNothing);
    // 切回状态栏重新显示并读取最新值。
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
    expect(layoutFinder, findsOneWidget);
    expect(tester.widget<Slider>(widthSliderFinder).value, 0.9);
    expect(tester.widget<Text>(widthValueFinder).data, '90%');
    expect(tester.widget<Slider>(horizontalSliderFinder).value, -40.0);
    expect(tester.widget<Text>(verticalValueFinder).data, '+5 dp');
    expect(tester.takeException(), isNull);
  });

  testWidgets('状态栏歌词布局区：初始值读取样式、兜底按钮切换胶囊并复用失败/权限反馈', (tester) async {
    final track = _track('status-fallback', title: '兜底曲');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialDesktopLyricsStyle: const MusicDesktopLyricsStyle(
        statusBarWidthFraction: 0.8,
        statusBarHorizontalOffset: 50,
        statusBarVerticalOffset: -4,
      ),
    );
    final desktopLyrics = _FakeDesktopLyrics(
      enabled: true,
      initialMode: MusicDesktopLyricsMode.statusBar,
    );
    addTearDown(desktopLyrics.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      desktopLyrics: desktopLyrics,
    );
    await _openPlaybackSettings(tester);
    final layoutFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-layout'),
    );
    await tester.ensureVisible(layoutFinder);
    await tester.pumpAndSettle();
    expect(layoutFinder, findsOneWidget);
    // 初始读数来自 appearance.desktopLyricsStyle。
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-width-value'),
            ),
          )
          .data,
      '80%',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey(
                'music-desktop-lyrics-status-bar-horizontal-value',
              ),
            ),
          )
          .data,
      '+50 dp',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-vertical-value'),
            ),
          )
          .data,
      '-4 dp',
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
            ),
          )
          .value,
      0.8,
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey(
                'music-desktop-lyrics-status-bar-horizontal-slider',
              ),
            ),
          )
          .value,
      50.0,
    );
    expect(
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-vertical-slider'),
            ),
          )
          .value,
      -4.0,
    );

    final fallbackFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
    );
    final capsuleFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-capsule'),
    );
    final statusBarFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-status-bar'),
    );
    final feedbackFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-feedback'),
    );
    final disabledHintFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
    );

    // 兜底按钮：调用 setDisplayMode(capsule)，更新芯片选择并隐藏布局区。
    await tester.ensureVisible(fallbackFinder);
    await tester.pumpAndSettle();
    expect(desktopLyrics.setDisplayModeCalls, isEmpty);
    await tester.tap(fallbackFinder);
    await tester.pumpAndSettle();
    expect(desktopLyrics.setDisplayModeCalls, [MusicDesktopLyricsMode.capsule]);
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
    expect(desktopLyrics.enabled.value, isTrue);
    expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
    expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
    expect(layoutFinder, findsNothing);
    expect(feedbackFinder, findsNothing);
    expect(disabledHintFinder, findsNothing);

    // 失败：复用现有反馈与关闭态提示，仍选中新模式。
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
    expect(layoutFinder, findsOneWidget);
    desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
    await tester.ensureVisible(fallbackFinder);
    await tester.pumpAndSettle();
    await tester.tap(fallbackFinder);
    await tester.pumpAndSettle();
    expect(
      desktopLyrics.setDisplayModeCalls.last,
      MusicDesktopLyricsMode.capsule,
    );
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
    expect(desktopLyrics.enabled.value, isFalse);
    expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
    expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
    expect(find.text('桌面歌词开启失败'), findsOneWidget);
    expect(feedbackFinder, findsOneWidget);
    expect(disabledHintFinder, findsOneWidget);
    expect(layoutFinder, findsNothing);

    // 权限拒绝同样复用现有反馈。
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
    desktopLyrics.setDisplayModeOutcome =
        MusicDesktopLyricsOutcome.permissionDenied;
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
    expect(find.text('未获得悬浮窗权限，桌面歌词未开启'), findsOneWidget);
    await tester.ensureVisible(fallbackFinder);
    await tester.pumpAndSettle();
    await tester.tap(fallbackFinder);
    await tester.pumpAndSettle();
    expect(
      desktopLyrics.setDisplayModeCalls.last,
      MusicDesktopLyricsMode.capsule,
    );
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
    expect(find.text('未获得悬浮窗权限，桌面歌词未开启'), findsOneWidget);
    expect(feedbackFinder, findsOneWidget);
    expect(disabledHintFinder, findsOneWidget);
    expect(layoutFinder, findsNothing);

    // 恢复成功切换后清空反馈，切回状态栏显示布局区。
    desktopLyrics.setDisplayModeOutcome = null;
    desktopLyrics.setEnabled(true);
    await tester.pump();
    await _tapSheetControl(tester, 'music-desktop-lyrics-mode-status-bar');
    expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
    expect(feedbackFinder, findsNothing);
    expect(disabledHintFinder, findsNothing);
    expect(layoutFinder, findsOneWidget);

    // desktopLyrics 为空（即使外观存在）时隐藏显示方式、布局区与兜底按钮。
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: MusicPlaybackSettingsSheet(
            player: player,
            appearance: appearance,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-panel')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-status-bar')),
      findsNothing,
    );
    expect(layoutFinder, findsNothing);
    expect(fallbackFinder, findsNothing);
    expect(
      find.byKey(const ValueKey('music-desktop-lyrics-status-bar-hint')),
      findsNothing,
    );
    expect(find.text('桌面歌词样式'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下播放设置面板显示方式高对比且可读', (tester) async {
    final track = _track('eink-mode', title: '墨水屏模式');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    final desktopLyrics = _FakeDesktopLyrics();
    addTearDown(desktopLyrics.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      desktopLyrics: desktopLyrics,
      eink: true,
    );
    await _openPlaybackSettings(tester);
    final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
    final palette = HomePalette.of(tester.element(sheet));
    expect(palette.eink, isTrue);
    final panelFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-panel'),
    );
    final capsuleFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-capsule'),
    );
    await tester.ensureVisible(panelFinder);
    await tester.pumpAndSettle();
    final panelChip = tester.widget<ChoiceChip>(panelFinder);
    expect(panelChip.selected, isTrue);
    expect(panelChip.selectedColor, Colors.black);
    expect(panelChip.labelStyle?.color, Colors.white);
    expect(panelChip.backgroundColor, Colors.white);
    expect(panelChip.showCheckmark, isFalse);
    final capsuleChip = tester.widget<ChoiceChip>(capsuleFinder);
    expect(capsuleChip.selected, isFalse);
    expect(capsuleChip.labelStyle?.color, Colors.black);
    expect(capsuleChip.backgroundColor, Colors.white);
    final hint = tester.widget<Text>(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-hint')),
    );
    expect(hint.style?.color, palette.muted);
    expect(hint.style?.color, Colors.black);
    final disabledHint = tester.widget<Text>(
      find.byKey(const ValueKey('music-desktop-lyrics-mode-disabled-hint')),
    );
    expect(disabledHint.style?.color, palette.muted);
    expect(disabledHint.style?.color, Colors.black);
    expect(disabledHint.style?.fontSize, 12);

    await tester.tap(capsuleFinder);
    await tester.pumpAndSettle();
    final panelAfter = tester.widget<ChoiceChip>(panelFinder);
    expect(panelAfter.selected, isFalse);
    expect(panelAfter.labelStyle?.color, Colors.black);
    final capsuleAfter = tester.widget<ChoiceChip>(capsuleFinder);
    expect(capsuleAfter.selected, isTrue);
    expect(capsuleAfter.selectedColor, Colors.black);
    expect(capsuleAfter.labelStyle?.color, Colors.white);
    expect(capsuleAfter.backgroundColor, Colors.white);

    // 状态栏歌词：第三芯片高对比选中态、滑杆与兜底按钮沿用墨水屏配色。
    final statusBarFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-mode-status-bar'),
    );
    await tester.ensureVisible(statusBarFinder);
    await tester.pumpAndSettle();
    await tester.tap(statusBarFinder);
    await tester.pumpAndSettle();
    final statusBarChip = tester.widget<ChoiceChip>(statusBarFinder);
    expect(statusBarChip.selected, isTrue);
    expect(statusBarChip.selectedColor, Colors.black);
    expect(statusBarChip.labelStyle?.color, Colors.white);
    expect(statusBarChip.backgroundColor, Colors.white);
    final fallbackFinder = find.byKey(
      const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
    );
    await tester.ensureVisible(fallbackFinder);
    await tester.pumpAndSettle();
    for (final key in const [
      'music-desktop-lyrics-status-bar-width-slider',
      'music-desktop-lyrics-status-bar-horizontal-slider',
      'music-desktop-lyrics-status-bar-vertical-slider',
    ]) {
      final slider = tester.widget<Slider>(find.byKey(ValueKey(key)));
      expect(slider.activeColor, palette.accentFill, reason: key);
      expect(slider.inactiveColor, const Color(0xFFBDBDBD), reason: key);
      expect(slider.thumbColor, palette.accentFill, reason: key);
    }
    final fallbackButton = tester.widget<OutlinedButton>(fallbackFinder);
    expect(
      fallbackButton.style?.foregroundColor?.resolve(<WidgetState>{}),
      palette.ink,
    );
    expect(
      fallbackButton.style?.side?.resolve(<WidgetState>{})?.color,
      Colors.black,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板显示方式 320×360 + 2.0/3.0 字号中英文不溢出且可切换', (tester) async {
    for (final config in <({double scale, Locale locale})>[
      (scale: 2.0, locale: const Locale('zh', 'CN')),
      (scale: 3.0, locale: const Locale('zh', 'CN')),
      (scale: 2.0, locale: const Locale('en', 'US')),
      (scale: 3.0, locale: const Locale('en', 'US')),
    ]) {
      final tag = '${config.locale.languageCode} ${config.scale}';
      final track = _track(
        'mode-narrow-${config.locale.languageCode}-${config.scale.round()}',
        title: config.locale.languageCode == 'en'
            ? 'Narrow mode track'
            : '窄屏模式曲',
      );
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      final desktopLyrics = _FakeDesktopLyrics();
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
        textScale: config.scale,
        size: const Size(320, 360),
        locale: config.locale,
      );
      expect(tester.takeException(), isNull, reason: tag);
      await _openPlaybackSettings(tester);
      final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
      final sheetRect = tester.getRect(sheet);
      expect(sheetRect.width, lessThanOrEqualTo(320.5), reason: tag);
      expect(
        sheetRect.height,
        lessThanOrEqualTo(360 * 0.85 + 0.5),
        reason: tag,
      );
      final panelFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-panel'),
      );
      final capsuleFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-capsule'),
      );
      await tester.ensureVisible(panelFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: tag);
      if (config.locale.languageCode == 'en') {
        expect(find.text('Display mode'), findsOneWidget, reason: tag);
        expect(find.text('Desktop overlay'), findsOneWidget, reason: tag);
        expect(find.text('Top capsule'), findsOneWidget, reason: tag);
        expect(
          find.textContaining('All three modes share the overlay permission'),
          findsOneWidget,
          reason: tag,
        );
        expect(
          find.textContaining('Desktop lyrics are off'),
          findsOneWidget,
          reason: tag,
        );
      } else {
        expect(find.text('显示方式'), findsOneWidget, reason: tag);
        expect(find.text('桌面悬浮歌词'), findsOneWidget, reason: tag);
        expect(find.text('顶部胶囊歌词'), findsOneWidget, reason: tag);
        expect(find.textContaining('三种方式共用悬浮窗权限'), findsOneWidget, reason: tag);
        expect(find.textContaining('桌面歌词当前已关闭'), findsOneWidget, reason: tag);
      }
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      expect(disabledHintFinder, findsOneWidget, reason: tag);
      for (final finder in [panelFinder, capsuleFinder]) {
        final rect = tester.getRect(finder);
        expect(
          rect.left,
          greaterThanOrEqualTo(sheetRect.left - 0.5),
          reason: tag,
        );
        expect(
          rect.right,
          lessThanOrEqualTo(sheetRect.right + 0.5),
          reason: tag,
        );
      }
      await tester.ensureVisible(capsuleFinder);
      await tester.pumpAndSettle();
      final capsuleRect = tester.getRect(capsuleFinder);
      expect(
        capsuleRect.right,
        lessThanOrEqualTo(sheetRect.right + 0.5),
        reason: tag,
      );
      // 注入失败：同时显示失败反馈与关闭态提示，窄屏大字号仍不溢出。
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
      ], reason: tag);
      expect(
        desktopLyrics.mode.value,
        MusicDesktopLyricsMode.capsule,
        reason: tag,
      );
      expect(desktopLyrics.enabled.value, isFalse, reason: tag);
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      await tester.ensureVisible(feedbackFinder);
      await tester.pumpAndSettle();
      expect(feedbackFinder, findsOneWidget, reason: tag);
      expect(
        find.text(
          config.locale.languageCode == 'en'
              ? 'Could not enable desktop lyrics'
              : '桌面歌词开启失败',
        ),
        findsOneWidget,
        reason: tag,
      );
      expect(disabledHintFinder, findsOneWidget, reason: tag);
      final feedbackRect = tester.getRect(feedbackFinder);
      expect(
        feedbackRect.left,
        greaterThanOrEqualTo(sheetRect.left - 0.5),
        reason: tag,
      );
      expect(
        feedbackRect.right,
        lessThanOrEqualTo(sheetRect.right + 0.5),
        reason: tag,
      );
      expect(tester.takeException(), isNull, reason: tag);
      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playback-settings-sheet')),
        findsNothing,
        reason: tag,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      desktopLyrics.dispose();
    }
  });

  testWidgets('播放设置面板状态栏歌词布局 320×360 + 2.0/3.0 字号中/繁/英不溢出且可操作', (tester) async {
    final configs = <({double scale, Locale locale, String tag})>[
      (scale: 2.0, locale: const Locale('zh', 'CN'), tag: 'zh 2.0'),
      (scale: 3.0, locale: const Locale('zh', 'CN'), tag: 'zh 3.0'),
      (
        scale: 2.0,
        locale: AppLocalizations.traditionalChineseLocale,
        tag: 'zh_TW 2.0',
      ),
      (
        scale: 3.0,
        locale: AppLocalizations.traditionalChineseLocale,
        tag: 'zh_TW 3.0',
      ),
      (scale: 2.0, locale: const Locale('en', 'US'), tag: 'en 2.0'),
      (scale: 3.0, locale: const Locale('en', 'US'), tag: 'en 3.0'),
    ];
    for (final config in configs) {
      final tag = config.tag;
      final isEn = config.locale.languageCode == 'en';
      final isHant = config.locale.scriptCode == 'Hant';
      final track = _track(
        'status-narrow-${tag.replaceAll(' ', '-')}',
        title: isEn
            ? 'Narrow status bar track'
            : isHant
            ? '窄屏狀態列歌詞'
            : '窄屏状态栏歌词',
      );
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      final desktopLyrics = _FakeDesktopLyrics(
        initialMode: MusicDesktopLyricsMode.statusBar,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
        textScale: config.scale,
        size: const Size(320, 360),
        locale: config.locale,
      );
      expect(tester.takeException(), isNull, reason: tag);
      await _openPlaybackSettings(tester);
      final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
      final sheetRect = tester.getRect(sheet);
      expect(sheetRect.width, lessThanOrEqualTo(320.5), reason: tag);
      expect(
        sheetRect.height,
        lessThanOrEqualTo(360 * 0.85 + 0.5),
        reason: tag,
      );
      final layoutFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-layout'),
      );
      await tester.ensureVisible(layoutFinder);
      await tester.pumpAndSettle();
      expect(layoutFinder, findsOneWidget, reason: tag);
      expect(tester.takeException(), isNull, reason: tag);
      final layoutRect = tester.getRect(layoutFinder);
      expect(
        layoutRect.left,
        greaterThanOrEqualTo(sheetRect.left - 0.5),
        reason: tag,
      );
      expect(
        layoutRect.right,
        lessThanOrEqualTo(sheetRect.right + 0.5),
        reason: tag,
      );
      // 三语标题/标签/兜底文案。
      if (isEn) {
        expect(
          find.text('Status bar lyrics layout'),
          findsOneWidget,
          reason: tag,
        );
        expect(find.text('Width'), findsOneWidget, reason: tag);
        expect(find.text('Horizontal position'), findsOneWidget, reason: tag);
        expect(find.text('Vertical position'), findsOneWidget, reason: tag);
        expect(find.text('Use top capsule'), findsOneWidget, reason: tag);
        expect(
          find.text(
            'If the system status bar hides the lyrics or they are hard to read, switch to the top capsule as a fallback.',
          ),
          findsOneWidget,
          reason: tag,
        );
      } else if (isHant) {
        expect(find.text('狀態列歌詞佈局'), findsOneWidget, reason: tag);
        expect(find.text('顯示寬度'), findsOneWidget, reason: tag);
        expect(find.text('水平位置'), findsOneWidget, reason: tag);
        expect(find.text('垂直位置'), findsOneWidget, reason: tag);
        expect(find.text('使用頂部膠囊兜底'), findsOneWidget, reason: tag);
        expect(
          find.text('若歌詞被系統狀態列遮擋或看不清，可改用頂部膠囊兜底'),
          findsOneWidget,
          reason: tag,
        );
      } else {
        expect(find.text('状态栏歌词布局'), findsOneWidget, reason: tag);
        expect(find.text('显示宽度'), findsOneWidget, reason: tag);
        expect(find.text('水平位置'), findsOneWidget, reason: tag);
        expect(find.text('垂直位置'), findsOneWidget, reason: tag);
        expect(find.text('使用顶部胶囊兜底'), findsOneWidget, reason: tag);
        expect(
          find.text('若歌词被系统状态栏遮挡或看不清，可改用顶部胶囊兜底'),
          findsOneWidget,
          reason: tag,
        );
      }
      // 三芯片可见且状态栏歌词选中。
      for (final key in const [
        'music-desktop-lyrics-mode-panel',
        'music-desktop-lyrics-mode-capsule',
        'music-desktop-lyrics-mode-status-bar',
      ]) {
        final chipFinder = find.byKey(ValueKey(key));
        await tester.ensureVisible(chipFinder);
        await tester.pumpAndSettle();
        final chipRect = tester.getRect(chipFinder);
        expect(
          chipRect.left,
          greaterThanOrEqualTo(sheetRect.left - 0.5),
          reason: '$tag $key',
        );
        expect(
          chipRect.right,
          lessThanOrEqualTo(sheetRect.right + 0.5),
          reason: '$tag $key',
        );
        expect(tester.getSize(chipFinder).height, greaterThanOrEqualTo(48.0));
      }
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-mode-status-bar'),
              ),
            )
            .selected,
        isTrue,
        reason: tag,
      );
      // 滑杆与读数默认值可见、不超出面板左右边界且触控高度 ≥48dp。
      for (final key in const [
        'music-desktop-lyrics-status-bar-width-slider',
        'music-desktop-lyrics-status-bar-horizontal-slider',
        'music-desktop-lyrics-status-bar-vertical-slider',
      ]) {
        final sliderFinder = find.byKey(ValueKey(key));
        await tester.ensureVisible(sliderFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$tag $key');
        final rect = tester.getRect(sliderFinder);
        expect(
          rect.left,
          greaterThanOrEqualTo(sheetRect.left - 0.5),
          reason: '$tag $key',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(sheetRect.right + 0.5),
          reason: '$tag $key',
        );
        expect(
          rect.bottom,
          lessThanOrEqualTo(sheetRect.bottom + 0.5),
          reason: '$tag $key',
        );
        expect(rect.height, greaterThanOrEqualTo(48.0), reason: '$tag $key');
      }
      final widthValueFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-width-value'),
      );
      expect(tester.widget<Text>(widthValueFinder).data, '60%', reason: tag);
      // 操作宽度滑杆：即时写入并更新读数。
      await tester.ensureVisible(
        find.byKey(
          const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
        ),
      );
      await tester.pumpAndSettle();
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
            ),
          )
          .onChanged!(0.45);
      await tester.pumpAndSettle();
      expect(
        appearance.desktopLyricsStyle.value.statusBarWidthFraction,
        0.45,
        reason: tag,
      );
      expect(tester.widget<Text>(widthValueFinder).data, '45%', reason: tag);
      expect(tester.takeException(), isNull, reason: tag);
      // 兜底按钮可滚动可见、不溢出且可点击切回顶部胶囊。
      final fallbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
      );
      // 大字号下按钮可能高于视口：底部对齐滚动到可见，仍可滚动查看且不溢出。
      await Scrollable.ensureVisible(
        tester.element(fallbackFinder),
        alignment: 1.0,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: tag);
      final fallbackRect = tester.getRect(fallbackFinder);
      expect(
        fallbackRect.left,
        greaterThanOrEqualTo(sheetRect.left - 0.5),
        reason: tag,
      );
      expect(
        fallbackRect.right,
        lessThanOrEqualTo(sheetRect.right + 0.5),
        reason: tag,
      );
      expect(
        fallbackRect.bottom,
        lessThanOrEqualTo(sheetRect.bottom + 0.5),
        reason: tag,
      );
      expect(fallbackRect.height, greaterThanOrEqualTo(48.0), reason: tag);
      expect(fallbackRect.width, greaterThanOrEqualTo(48.0), reason: tag);
      await tester.tap(fallbackFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
      ], reason: tag);
      expect(
        desktopLyrics.mode.value,
        MusicDesktopLyricsMode.capsule,
        reason: tag,
      );
      expect(layoutFinder, findsNothing, reason: tag);
      // 布局区折叠后关闭态提示仍在滚动视口内，而不是被留在底部样式区。
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      expect(disabledHintFinder, findsOneWidget, reason: tag);
      final viewportRect = tester.getRect(
        find.descendant(
          of: sheet,
          matching: find.byType(SingleChildScrollView),
        ),
      );
      final disabledRect = tester.getRect(disabledHintFinder);
      expect(
        disabledRect.top,
        greaterThanOrEqualTo(viewportRect.top - 0.5),
        reason: tag,
      );
      expect(
        disabledRect.top,
        lessThanOrEqualTo(viewportRect.bottom - 0.5),
        reason: tag,
      );
      expect(tester.takeException(), isNull, reason: tag);
      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      expect(sheet, findsNothing, reason: tag);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      desktopLyrics.dispose();
    }
  });

  testWidgets('状态栏兜底切换后窄屏反馈仍在滚动视口内，极值读数不溢出', (tester) async {
    for (final config in <({Locale locale, String tag})>[
      (locale: const Locale('zh', 'CN'), tag: 'zh 3.0'),
      (locale: const Locale('en', 'US'), tag: 'en 3.0'),
    ]) {
      final tag = config.tag;
      final track = _track(
        'status-narrow-feedback-${tag.replaceAll(' ', '-')}',
      );
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(library: store);
      await appearance.setDesktopLyricsStyle(
        appearance.desktopLyricsStyle.value.copyWith(
          statusBarWidthFraction: 1.0,
          statusBarHorizontalOffset: 120,
          statusBarVerticalOffset: -12,
        ),
      );
      final desktopLyrics = _FakeDesktopLyrics(
        enabled: true,
        initialMode: MusicDesktopLyricsMode.statusBar,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
        textScale: 3.0,
        size: const Size(320, 360),
        locale: config.locale,
      );
      expect(tester.takeException(), isNull, reason: tag);
      await _openPlaybackSettings(tester);
      final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
      final layoutFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-layout'),
      );
      await tester.ensureVisible(layoutFinder);
      await tester.pumpAndSettle();
      // 极值读数（100% / +120 dp / -12 dp）在 3.0 字号下不溢出。
      expect(
        find.descendant(of: layoutFinder, matching: find.text('100%')),
        findsOneWidget,
        reason: tag,
      );
      expect(
        find.descendant(of: layoutFinder, matching: find.text('+120 dp')),
        findsOneWidget,
        reason: tag,
      );
      expect(
        find.descendant(of: layoutFinder, matching: find.text('-12 dp')),
        findsOneWidget,
        reason: tag,
      );
      expect(tester.takeException(), isNull, reason: tag);
      final fallbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
      );
      await Scrollable.ensureVisible(
        tester.element(fallbackFinder),
        alignment: 1.0,
        duration: Duration.zero,
      );
      await tester.pumpAndSettle();
      // 开启态兜底失败：反馈出现后应被滚动到视口内可见。
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await tester.tap(fallbackFinder);
      await tester.pumpAndSettle();
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.capsule,
        reason: tag,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(desktopLyrics.enabled.value, isFalse);
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      expect(feedbackFinder, findsOneWidget, reason: tag);
      expect(
        find.text(
          config.locale.languageCode == 'en'
              ? 'Could not enable desktop lyrics'
              : '桌面歌词开启失败',
        ),
        findsOneWidget,
        reason: tag,
      );
      final viewportRect = tester.getRect(
        find.descendant(
          of: sheet,
          matching: find.byType(SingleChildScrollView),
        ),
      );
      final feedbackRect = tester.getRect(feedbackFinder);
      expect(
        feedbackRect.top,
        greaterThanOrEqualTo(viewportRect.top - 0.5),
        reason: tag,
      );
      expect(
        feedbackRect.top,
        lessThanOrEqualTo(viewportRect.bottom - 0.5),
        reason: tag,
      );
      // 大字号下反馈本身可能高于视口：至少开头可见，可继续滚动查看。
      expect(feedbackRect.bottom, greaterThan(viewportRect.top), reason: tag);
      // 关闭态提示紧随反馈；若反馈已占满视口则位于下方可滚动查看，
      // 否则其起始部分也应在视口内可见。
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      expect(disabledHintFinder, findsOneWidget, reason: tag);
      final disabledRect = tester.getRect(disabledHintFinder);
      if (feedbackRect.bottom <= viewportRect.bottom) {
        expect(
          disabledRect.top,
          lessThanOrEqualTo(viewportRect.bottom - 0.5),
          reason: tag,
        );
      }
      expect(tester.takeException(), isNull, reason: tag);
      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      desktopLyrics.dispose();
    }
  });

  testWidgets('桌面歌词样式面板：字号/色板/卡拉OK/行数/位置/重置即时生效并持久化，不改全屏样式', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      const initialLyricsStyle = MusicLyricsStyle(
        fontSize: MusicLyricFontSize.large,
        baseColor: MusicLyricColor.cyan,
        alignment: MusicLyricAlignment.left,
      );
      final track = _track('t1', title: '面板');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(
        library: store,
        initialStyle: initialLyricsStyle,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );
      await _openDesktopLyricsStyleSheet(tester);

      // 三组色板包含 auto + 9 色；初始均选中跟随主题。
      for (final color in MusicLyricColor.values) {
        expect(
          find.byKey(ValueKey('music-desktop-lyrics-base-${color.name}')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('music-desktop-lyrics-highlight-${color.name}')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey('music-desktop-lyrics-gradient-end-${color.name}'),
          ),
          findsOneWidget,
        );
      }
      final redSwatch = find.byKey(
        const ValueKey('music-desktop-lyrics-base-red'),
      );
      final redNode = tester.getSemantics(redSwatch);
      expect(redNode.label, '红色');
      expect(redNode.flagsCollection.isButton, isTrue);
      expect(redNode.flagsCollection.isSelected, Tristate.isFalse);
      expect(redNode.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final autoNode = tester.getSemantics(
        find.byKey(const ValueKey('music-desktop-lyrics-base-auto')),
      );
      expect(autoNode.label, '跟随主题');
      expect(autoNode.flagsCollection.isSelected, Tristate.isTrue);
      expect(find.text('渐变结束色默认跟随高亮颜色；选择其他颜色后，已唱部分呈卡拉OK式渐变'), findsOneWidget);
      expect(find.text('已唱部分从左到右填充；关闭后当前整行显示高亮颜色'), findsOneWidget);
      expect(
        find.text('选择位置后桌面悬浮歌词会重新定位，仍可拖动微调；顶部胶囊固定居中、状态栏歌词使用独立位置，均不受此位置影响'),
        findsOneWidget,
      );

      // 字号滑杆：min/max/divisions 与读数。
      final sliderFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-font-size-slider'),
      );
      final slider = tester.widget<Slider>(sliderFinder);
      expect(slider.min, 12.0);
      expect(slider.max, 40.0);
      expect(slider.divisions, 28);
      expect(slider.value, 20.0);
      slider.onChanged!(30);
      await tester.pump();
      expect(appearance.desktopLyricsStyle.value.fontSize, 30.0);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-font-size-value'),
              ),
            )
            .data,
        '30 sp',
      );
      expect(store.savedDesktopLyricsStyles, hasLength(1));
      expect(
        store.savedDesktopLyricsStyles.last,
        appearance.desktopLyricsStyle.value.toMap(),
      );
      expect(appearance.desktopLyricsStyle.value.toMap()['fontSize'], 30.0);
      expect(appearance.lyricsStyle.value, initialLyricsStyle);
      expect(store.savedStyles, isEmpty);

      // 色板：歌词颜色选红再回跟随主题。
      await _tapSheetControl(tester, 'music-desktop-lyrics-base-red');
      expect(
        appearance.desktopLyricsStyle.value.baseColor,
        MusicLyricColor.red,
      );
      expect(store.savedDesktopLyricsStyles.last['baseColor'], 'red');
      expect(appearance.lyricsStyle.value, initialLyricsStyle);
      expect(
        tester.getSemantics(redSwatch).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester
            .getSemantics(
              find.byKey(const ValueKey('music-desktop-lyrics-base-auto')),
            )
            .flagsCollection
            .isSelected,
        Tristate.isFalse,
      );
      await _tapSheetControl(tester, 'music-desktop-lyrics-base-auto');
      expect(
        appearance.desktopLyricsStyle.value.baseColor,
        MusicLyricColor.auto,
      );
      expect(store.savedDesktopLyricsStyles.last['baseColor'], 'auto');

      // 高亮颜色与渐变结束色。
      await _tapSheetControl(tester, 'music-desktop-lyrics-highlight-cyan');
      expect(
        appearance.desktopLyricsStyle.value.highlightColor,
        MusicLyricColor.cyan,
      );
      expect(store.savedDesktopLyricsStyles.last['highlightColor'], 'cyan');
      await _tapSheetControl(
        tester,
        'music-desktop-lyrics-gradient-end-purple',
      );
      expect(
        appearance.desktopLyricsStyle.value.gradientEndColor,
        MusicLyricColor.purple,
      );
      expect(store.savedDesktopLyricsStyles.last['gradientEndColor'], 'purple');

      // 卡拉OK逐字填充开关。
      expect(find.text('卡拉OK逐字填充'), findsOneWidget);
      await _tapSheetControl(tester, 'music-desktop-lyrics-karaoke-toggle');
      expect(appearance.desktopLyricsStyle.value.karaokeGradient, isFalse);
      expect(store.savedDesktopLyricsStyles.last['karaokeGradient'], false);

      // 行数 1/2/3。
      expect(find.text('1 行'), findsOneWidget);
      expect(find.text('2 行'), findsOneWidget);
      expect(find.text('3 行'), findsOneWidget);
      await _tapSheetControl(tester, 'music-desktop-lyrics-lines-3');
      expect(appearance.desktopLyricsStyle.value.lineCount, 3);
      expect(store.savedDesktopLyricsStyles.last['lineCount'], 3);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-lines-3')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-lines-2')),
            )
            .selected,
        isFalse,
      );
      await _tapSheetControl(tester, 'music-desktop-lyrics-lines-1');
      expect(appearance.desktopLyricsStyle.value.lineCount, 1);

      // 位置 顶部/中部/底部。
      expect(find.text('顶部'), findsOneWidget);
      expect(find.text('中部'), findsOneWidget);
      expect(find.text('底部'), findsOneWidget);
      await _tapSheetControl(tester, 'music-desktop-lyrics-position-bottom');
      expect(
        appearance.desktopLyricsStyle.value.position,
        MusicDesktopLyricsPosition.bottom,
      );
      expect(store.savedDesktopLyricsStyles.last['position'], 'bottom');
      await _tapSheetControl(tester, 'music-desktop-lyrics-position-center');
      expect(
        appearance.desktopLyricsStyle.value.position,
        MusicDesktopLyricsPosition.center,
      );

      // 恢复默认：全部字段回到默认并持久化一次。
      final savesBeforeReset = store.savedDesktopLyricsStyles.length;
      await _tapSheetControl(tester, 'music-desktop-lyrics-reset');
      expect(
        appearance.desktopLyricsStyle.value,
        const MusicDesktopLyricsStyle(),
      );
      expect(store.savedDesktopLyricsStyles, hasLength(savesBeforeReset + 1));
      expect(
        store.savedDesktopLyricsStyles.last,
        const MusicDesktopLyricsStyle().toMap(),
      );
      expect(tester.widget<Slider>(sliderFinder).value, 20.0);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-font-size-value'),
              ),
            )
            .data,
        '20 sp',
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-lines-2')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-desktop-lyrics-position-top')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('music-desktop-lyrics-karaoke-toggle')),
            )
            .value,
        isTrue,
      );
      expect(
        tester
            .getSemantics(
              find.byKey(const ValueKey('music-desktop-lyrics-base-auto')),
            )
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
      expect(appearance.lyricsStyle.value, initialLyricsStyle);
      expect(store.savedStyles, isEmpty);

      // 已为默认时再次重置不重复写盘。
      await _tapSheetControl(tester, 'music-desktop-lyrics-reset');
      expect(store.savedDesktopLyricsStyles, hasLength(savesBeforeReset + 1));
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-style-sheet')),
        findsNothing,
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('桌面歌词样式保存失败被吞掉：仍即时生效并可继续操作', (tester) async {
    final track = _track('t1', title: '失败');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track])
      ..saveDesktopLyricsStyleError = StateError('disk full');
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openDesktopLyricsStyleSheet(tester);
    await _tapSheetControl(tester, 'music-desktop-lyrics-base-green');
    expect(
      appearance.desktopLyricsStyle.value.baseColor,
      MusicLyricColor.green,
    );
    expect(store.savedDesktopLyricsStyles, hasLength(1));
    expect(store.savedDesktopLyricsStyles.last['baseColor'], 'green');
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('music-desktop-lyrics-font-size-slider')),
    );
    slider.onChanged!(34);
    await tester.pumpAndSettle();
    expect(appearance.desktopLyricsStyle.value.fontSize, 34.0);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('music-desktop-lyrics-font-size-value')),
          )
          .data,
      '34 sp',
    );
    expect(store.savedDesktopLyricsStyles, hasLength(2));
    await _tapSheetControl(tester, 'music-desktop-lyrics-karaoke-toggle');
    expect(appearance.desktopLyricsStyle.value.karaokeGradient, isFalse);
    await _tapSheetControl(tester, 'music-desktop-lyrics-reset');
    expect(
      appearance.desktopLyricsStyle.value,
      const MusicDesktopLyricsStyle(),
    );
    await tester.tap(
      find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面歌词样式面板 320×360 + 2.0 字号缩放不溢出且可操作', (tester) async {
    final document = LrcParser.parse(_syncedLines(4));
    final track = _track(
      't1',
      title: '窄屏桌面歌词' * 3,
      artist: '歌手' * 4,
      album: '专辑' * 4,
    );
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      textScale: 2.0,
      size: const Size(320, 360),
    );
    expect(tester.takeException(), isNull);
    await _openPlaybackSettings(tester);
    expect(tester.takeException(), isNull);
    final open = find.byKey(
      const ValueKey('music-desktop-lyrics-settings-open'),
    );
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    final sheet = find.byKey(
      const ValueKey('music-desktop-lyrics-style-sheet'),
    );
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).width, lessThanOrEqualTo(320.5));
    expect(tester.getRect(sheet).height, lessThanOrEqualTo(360 * 0.85 + 0.5));
    expect(tester.takeException(), isNull);
    await _tapSheetControl(tester, 'music-desktop-lyrics-lines-3');
    expect(appearance.desktopLyricsStyle.value.lineCount, 3);
    await _tapSheetControl(tester, 'music-desktop-lyrics-position-bottom');
    expect(
      appearance.desktopLyricsStyle.value.position,
      MusicDesktopLyricsPosition.bottom,
    );
    expect(tester.getRect(sheet).width, lessThanOrEqualTo(320.5));
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面歌词样式面板 320×360 + 3.0 字号缩放不溢出且可关闭', (tester) async {
    final document = LrcParser.parse(_syncedLines(4));
    final track = _track('t1', title: '窄屏大字号', artist: '歌手', album: '专辑');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      textScale: 3.0,
      size: const Size(320, 360),
    );
    expect(tester.takeException(), isNull);
    await _openPlaybackSettings(tester);
    expect(tester.takeException(), isNull);
    final open = find.byKey(
      const ValueKey('music-desktop-lyrics-settings-open'),
    );
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    final sheet = find.byKey(
      const ValueKey('music-desktop-lyrics-style-sheet'),
    );
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).width, lessThanOrEqualTo(320.5));
    expect(tester.getRect(sheet).height, lessThanOrEqualTo(360 * 0.85 + 0.5));
    expect(tester.takeException(), isNull);
    await _tapSheetControl(tester, 'music-desktop-lyrics-reset');
    expect(
      appearance.desktopLyricsStyle.value,
      const MusicDesktopLyricsStyle(),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面歌词样式面板英文窄屏 320×360 + 2.0 不溢出', (tester) async {
    final document = LrcParser.parse(_syncedLines(4));
    final track = _track(
      't1',
      title: 'English narrow',
      artist: 'Artist',
      album: 'Album',
    );
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      textScale: 2.0,
      size: const Size(320, 360),
      locale: const Locale('en'),
    );
    expect(tester.takeException(), isNull);
    await _openDesktopLyricsStyleSheet(tester);
    final sheet = find.byKey(
      const ValueKey('music-desktop-lyrics-style-sheet'),
    );
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).width, lessThanOrEqualTo(320.5));
    expect(tester.takeException(), isNull);
    await _tapSheetControl(tester, 'music-desktop-lyrics-lines-3');
    expect(appearance.desktopLyricsStyle.value.lineCount, 3);
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下桌面歌词样式面板可打开且高对比选中态', (tester) async {
    final track = _track('eink-panel', title: '墨水屏面板');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
    );
    await _openDesktopLyricsStyleSheet(tester);
    final sheet = find.byKey(
      const ValueKey('music-desktop-lyrics-style-sheet'),
    );
    expect(sheet, findsOneWidget);
    expect(tester.widget<Material>(sheet).color, Colors.white);
    final chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-desktop-lyrics-lines-2')),
    );
    expect(chip.selectedColor, Colors.black);
    expect(chip.labelStyle?.color, Colors.white);
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('music-desktop-lyrics-karaoke-toggle')),
    );
    expect(toggle.activeTrackColor, Colors.black);
    expect(toggle.activeThumbColor, Colors.white);
    expect(toggle.inactiveThumbColor, Colors.black);
    expect(toggle.inactiveTrackColor, Colors.white);
    await _tapSheetControl(tester, 'music-desktop-lyrics-position-bottom');
    expect(
      appearance.desktopLyricsStyle.value.position,
      MusicDesktopLyricsPosition.bottom,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-desktop-lyrics-style-close')),
    );
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片默认关闭：保持歌词视图且无唱片切换语义', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(3));
      final track = _track('t1');
      final player = _FakePlayer(
        current: track,
        position: const Duration(seconds: 2),
      );
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-disc')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-classic-cover')),
        findsNothing,
      );
      final surface = find.byKey(const ValueKey('music-now-playing-surface'));
      expect(surface, findsOneWidget);
      expect(find.bySemanticsLabel('切换到歌词'), findsNothing);
      expect(find.bySemanticsLabel('切换到唱片'), findsNothing);
      final rect = tester.getRect(surface);
      await tester.tapAt(Offset(rect.left + 4, rect.bottom - 4));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-now-playing-disc')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('播放外观面板黑胶唱片开关：标题说明、切换持久化、失败吞掉且极简样式可用', (tester) async {
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    await _openBackgroundSheet(tester);
    final toggle = find.byKey(const ValueKey('music-vinyl-disc-toggle'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(find.text('黑胶唱片界面'), findsOneWidget);
    expect(find.text('全屏播放显示旋转唱片，轻触唱片或空白区域切换到歌词'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(tester.widget<SwitchListTile>(toggle).onChanged, isNotNull);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(appearance.vinylDisc.value, isTrue);
    expect(store.savedVinylDiscs.last, const <String, dynamic>{
      'enabled': true,
    });
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    // 开启后页面即时切到唱片视图（播放已暂停，不产生动画）。
    expect(
      find.byKey(const ValueKey('music-now-playing-disc')),
      findsOneWidget,
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(appearance.vinylDisc.value, isFalse);
    expect(store.savedVinylDiscs.last, const <String, dynamic>{
      'enabled': false,
    });
    expect(find.byKey(const ValueKey('music-now-playing-disc')), findsNothing);

    // 持久化失败：仍更新会话状态并吞掉异常。
    store.saveVinylDiscError = StateError('disk');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(appearance.vinylDisc.value, isTrue);
    expect(store.savedVinylDiscs.last, const <String, dynamic>{
      'enabled': true,
    });
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-background-sheet')), findsNothing);

    // 极简纯黑样式下开关仍可用。
    await appearance.setPlaybackStyle(MusicPlaybackStyle.minimal);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsOneWidget,
    );
    await _openBackgroundSheet(tester);
    final minimalToggle = find.byKey(const ValueKey('music-vinyl-disc-toggle'));
    await tester.ensureVisible(minimalToggle);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-background-minimal-note')),
      findsOneWidget,
    );
    expect(tester.widget<SwitchListTile>(minimalToggle).onChanged, isNotNull);
    expect(
      tester
          .widget<InkWell>(
            find.byKey(const ValueKey('music-background-preset-forest')),
          )
          .onTap,
      isNull,
    );
    store.saveVinylDiscError = null;
    await tester.tap(minimalToggle);
    await tester.pumpAndSettle();
    expect(appearance.vinylDisc.value, isFalse);
    expect(store.savedVinylDiscs.last, const <String, dynamic>{
      'enabled': false,
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启黑胶唱片：默认唱片视图与封面，点击唱片/空白切歌词并切回，经典隐藏封面', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final dir = _tempDir('np-disc-');
      final cover = _tempPng(dir, 'cover.png');
      final track = _track('disc-1', title: '唱片', coverPath: cover.path);
      final document = LrcParser.parse(_syncedLines(3));
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['disc-1'] = document;
      final appearance = MusicAppearanceStore(
        library: store,
        initialVinylDisc: true,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
      );

      final disc = find.byKey(const ValueKey('music-now-playing-disc'));
      final surface = find.byKey(const ValueKey('music-now-playing-surface'));
      final rotor = find.byKey(const ValueKey('music-now-playing-disc-rotor'));
      final discCover = find.byKey(
        const ValueKey('music-now-playing-disc-cover'),
      );
      expect(disc, findsOneWidget);
      expect(rotor, findsOneWidget);
      expect(discCover, findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsNothing,
      );
      final coverImage = tester.widget<Image>(
        find.descendant(of: discCover, matching: find.byType(Image)),
      );
      expect(coverImage.fit, BoxFit.cover);
      expect(coverImage.gaplessPlayback, isTrue);
      expect(coverImage.image, isA<ResizeImage>());
      final resize = coverImage.image as ResizeImage;
      expect(resize.width, 384);
      expect((resize.imageProvider as FileImage).file.path, cover.path);
      final coverBox = tester.widget<Container>(discCover);
      expect((coverBox.decoration as BoxDecoration).shape, BoxShape.circle);
      final rotation = tester.widget<RotationTransition>(rotor);
      expect(rotation.turns.value, 0.0);
      final node = tester.getSemantics(surface);
      expect(node.label, '切换到歌词');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(find.bySemanticsLabel('切换到歌词'), findsOneWidget);

      // 点击唱片中心切到歌词。
      await tester.tap(disc);
      await tester.pumpAndSettle();
      expect(disc, findsNothing);
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );
      expect(tester.getSemantics(surface).label, '切换到唱片');

      // 点击歌词视图空白区域切回唱片。
      final rect = tester.getRect(surface);
      await tester.tapAt(Offset(rect.left + 4, rect.bottom - 4));
      await tester.pumpAndSettle();
      expect(disc, findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsNothing,
      );
      expect(tester.getSemantics(surface).label, '切换到歌词');

      // 经典样式：唱片模式隐藏经典封面，切到歌词才显示。
      await appearance.setPlaybackStyle(MusicPlaybackStyle.classic);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-now-playing-classic-cover')),
        findsNothing,
      );
      expect(disc, findsOneWidget);
      await tester.tap(disc);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-now-playing-classic-cover')),
        findsOneWidget,
      );
      expect(disc, findsNothing);
      // 点击经典封面（非控件空白）切回唱片。
      await tester.tap(
        find.byKey(const ValueKey('music-now-playing-classic-cover')),
      );
      await tester.pumpAndSettle();
      expect(disc, findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-now-playing-classic-cover')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('黑胶唱片模式下控件点击不切换，歌词行点击仅 seek', (tester) async {
    final document = LrcParser.parse('[00:00.00]第一行\n[00:04.00]第二行');
    final track = _track('ctl-1', title: '控件');
    final player = _FakePlayer(
      current: track,
      hasPrevious: true,
      hasNext: true,
    );
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['ctl-1'] = document;
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      disableAnimations: true,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    expect(disc, findsOneWidget);

    // 顶栏按钮：歌词样式、播放外观、播放设置均不切换视图。
    await tester.tap(find.byKey(const ValueKey('music-now-playing-style')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-lyrics-style-sheet')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('music-style-close')));
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-background')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-background-sheet')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('music-background-close')));
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);

    await _openPlaybackSettings(tester);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);

    // 底部控制：模式、上一首、下一首、播放/暂停均不切换视图。
    await tester.tap(find.byKey(const ValueKey('music-now-playing-play-mode')));
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.repeatOne);
    expect(disc, findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-now-playing-previous')));
    await tester.pump();
    expect(player.previousCalls, 1);
    expect(disc, findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-now-playing-next')));
    await tester.pump();
    expect(player.nextCalls, 1);
    expect(disc, findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-play-toggle')),
    );
    await tester.pump();
    expect(player.playing, isTrue);
    expect(disc, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(disc, findsOneWidget);

    // 切到歌词后，歌词行点击仅 seek 而不切回唱片。
    await tester.tap(disc);
    await tester.pumpAndSettle();
    expect(disc, findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-line-1')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('music-now-playing-line-1')));
    await tester.pump();
    expect(player.seeks, <Duration>[const Duration(seconds: 4)]);
    expect(disc, findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-line-0')),
      findsOneWidget,
    );
    // 歌词模式点击底部按钮仍不切回唱片。
    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-play-toggle')),
    );
    await tester.pumpAndSettle();
    expect(player.playing, isFalse);
    expect(disc, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片设置关闭强制歌词并隐藏切换语义，重新开启切回唱片', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(3));
      final track = _track('t1');
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      final appearance = MusicAppearanceStore(
        library: store,
        initialVinylDisc: true,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        disableAnimations: true,
      );
      final disc = find.byKey(const ValueKey('music-now-playing-disc'));
      final surface = find.byKey(const ValueKey('music-now-playing-surface'));
      expect(disc, findsOneWidget);

      await _openBackgroundSheet(tester);
      final toggle = find.byKey(const ValueKey('music-vinyl-disc-toggle'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(appearance.vinylDisc.value, isFalse);
      expect(store.savedVinylDiscs.last, const <String, dynamic>{
        'enabled': false,
      });
      await tester.tap(find.byKey(const ValueKey('music-background-close')));
      await tester.pumpAndSettle();

      expect(disc, findsNothing);
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('切换到歌词'), findsNothing);
      expect(find.bySemanticsLabel('切换到唱片'), findsNothing);
      final rect = tester.getRect(surface);
      await tester.tapAt(Offset(rect.left + 4, rect.bottom - 4));
      await tester.pumpAndSettle();
      expect(disc, findsNothing);
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );

      // 重新开启：从歌词切回唱片。
      await _openBackgroundSheet(tester);
      final toggle2 = find.byKey(const ValueKey('music-vinyl-disc-toggle'));
      await tester.ensureVisible(toggle2);
      await tester.pumpAndSettle();
      await tester.tap(toggle2);
      await tester.pumpAndSettle();
      expect(appearance.vinylDisc.value, isTrue);
      expect(store.savedVinylDiscs.last, const <String, dynamic>{
        'enabled': true,
      });
      await tester.tap(find.byKey(const ValueKey('music-background-close')));
      await tester.pumpAndSettle();
      expect(disc, findsOneWidget);
      expect(tester.getSemantics(surface).label, '切换到歌词');
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('黑胶唱片封面占位：空路径与缺失文件回退图标', (tester) async {
    final track = _track('nocover', title: '无封面');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
    );
    final cover = find.byKey(const ValueKey('music-now-playing-disc-cover'));
    expect(cover, findsOneWidget);
    expect(
      find.descendant(of: cover, matching: find.byType(Image)),
      findsNothing,
    );
    expect(
      find.descendant(of: cover, matching: find.byIcon(LucideIcons.disc)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());

    final missing = _track(
      'missing-disc',
      title: '缺失封面',
      coverPath: '/no/such/disc-cover.png',
    );
    final player2 = _FakePlayer(current: missing);
    final store2 = _FakeLibraryStore(tracks: [missing]);
    final appearance2 = MusicAppearanceStore(
      library: store2,
      initialVinylDisc: true,
    );
    await _pumpPage(
      tester,
      player: player2,
      store: store2,
      lyricsStore: _FakeLyricsStore(),
      appearance: appearance2,
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();
    final cover2 = find.byKey(const ValueKey('music-now-playing-disc-cover'));
    expect(
      find.descendant(of: cover2, matching: find.byIcon(LucideIcons.disc)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片沿用页面背景/遮罩/频谱，极简仍为纯黑且不渲染背景', (tester) async {
    final track = _track('bg-disc', title: '背景唱片');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
    );
    final spectrum = _FakeSpectrum(
      initial: MusicSpectrumState(
        active: true,
        bars: List<double>.filled(kSpectrumBarCount, 0.4),
        samplingRate: 44100,
      ),
    );
    addTearDown(spectrum.dispose);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      spectrum: spectrum,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    expect(disc, findsOneWidget);
    expect(
      (_backgroundAssetImage(tester)!.image as AssetImage).assetName,
      'assets/music/backgrounds/aurora.jpg',
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsOneWidget,
    );

    await appearance.setPlaybackStyle(MusicPlaybackStyle.minimal);
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsOneWidget,
    );
    final backdrop = tester.widget<ColoredBox>(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
    );
    expect(backdrop.color, const Color(0xFF0B0C10));
    expect(_backgroundAssetImage(tester), isNull);
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsNothing,
    );

    await appearance.setPlaybackStyle(MusicPlaybackStyle.classic);
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(_backgroundAssetImage(tester), isNotNull);
    expect(
      find.byKey(const ValueKey('music-now-playing-scrim')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-spectrum')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片旋转：播放匀速前进约 18s/圈，暂停/切歌词停住并保留角度，恢复继续', (tester) async {
    final track = _track('spin', title: '旋转');
    final track2 = _track('spin-2', title: '旋转二');
    final player = _FakePlayer(current: track, playing: true);
    final store = _FakeLibraryStore(tracks: [track, track2]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      settle: false,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    final rotor = find.byKey(const ValueKey('music-now-playing-disc-rotor'));
    final surface = find.byKey(const ValueKey('music-now-playing-surface'));
    expect(disc, findsOneWidget);
    final turns = tester.widget<RotationTransition>(rotor).turns;
    final v0 = turns.value;
    await tester.pump(const Duration(seconds: 3));
    expect(turns.value - v0, closeTo(3 / 18, 0.01));
    expect(disc, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(turns.value - v0, closeTo(7 / 18, 0.01));

    // 暂停：角度停住。
    player.setPlaying(false);
    await tester.pump();
    final paused = turns.value;
    await tester.pump(const Duration(seconds: 4));
    expect(turns.value, closeTo(paused, 1e-9));

    // 恢复播放：从停住角度继续。
    player.setPlaying(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(turns.value - paused, closeTo(2 / 18, 0.01));

    // 切到歌词：停止旋转并保留角度。
    await tester.tap(disc);
    await tester.pump();
    expect(disc, findsNothing);
    final inLyrics = turns.value;
    await tester.pump(const Duration(seconds: 3));
    expect(turns.value, closeTo(inLyrics, 1e-9));

    // 切回唱片：从原角度恢复旋转。
    final rect = tester.getRect(surface);
    await tester.tapAt(Offset(rect.left + 4, rect.bottom - 4));
    await tester.pump();
    expect(disc, findsOneWidget);
    final resumed = turns.value;
    await tester.pump(const Duration(seconds: 2));
    expect((turns.value - resumed) % 1.0, closeTo(2 / 18, 0.01));

    // 切曲后继续旋转不崩。
    player.setCurrent(track2);
    await tester.pump();
    await tester.pump();
    expect(disc, findsOneWidget);
    final afterSwitch = turns.value;
    await tester.pump(const Duration(seconds: 2));
    expect((turns.value - afterSwitch) % 1.0, closeTo(2 / 18, 0.01));

    // 卸载释放控制器。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片在 disableAnimations 下静止', (tester) async {
    final track = _track('still', title: '静止');
    final player = _FakePlayer(current: track, playing: true);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      disableAnimations: true,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    expect(disc, findsOneWidget);
    final turns = tester
        .widget<RotationTransition>(
          find.byKey(const ValueKey('music-now-playing-disc-rotor')),
        )
        .turns;
    final v0 = turns.value;
    await tester.pump(const Duration(seconds: 3));
    expect(turns.value, v0);
    await tester.pump(const Duration(seconds: 30));
    expect(turns.value, v0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下黑胶唱片静止且黑白高对比（经典封面隐藏、彩色封面回退占位）', (tester) async {
    final track = _track(
      'eink-disc',
      title: '墨水屏唱片',
      coverPath: '/nonexistent/eink-color-cover.png',
    );
    final player = _FakePlayer(current: track, playing: true);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(
      library: store,
      initialVinylDisc: true,
      initialPlaybackStyle: MusicPlaybackStyle.classic,
    );
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    expect(disc, findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-now-playing-classic-cover')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-minimal-backdrop')),
      findsNothing,
    );
    expect(_backgroundAssetImage(tester), isNull);
    expect(find.byKey(const ValueKey('music-now-playing-scrim')), findsNothing);
    final turns = tester
        .widget<RotationTransition>(
          find.byKey(const ValueKey('music-now-playing-disc-rotor')),
        )
        .turns;
    final v0 = turns.value;
    await tester.pump(const Duration(seconds: 3));
    expect(turns.value, v0);
    final cover = find.byKey(const ValueKey('music-now-playing-disc-cover'));
    expect(
      find.descendant(of: cover, matching: find.byType(Image)),
      findsNothing,
    );
    final icon = tester.widget<Icon>(
      find.descendant(of: cover, matching: find.byIcon(LucideIcons.disc)),
    );
    expect(icon.color, Colors.black);
    final shadowBox = tester.widget<DecoratedBox>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('music-now-playing-disc-rotor')),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );
    expect((shadowBox.decoration as BoxDecoration).boxShadow, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏下可通过播放设置开关黑胶唱片并切入静止唱片视图', (tester) async {
    final track = _track('eink-toggle', title: '墨水屏开关');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final appearance = MusicAppearanceStore(library: store);
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      appearance: appearance,
      eink: true,
      disableAnimations: true,
    );
    final disc = find.byKey(const ValueKey('music-now-playing-disc'));
    expect(disc, findsNothing);
    // e-ink 隐藏顶栏播放外观入口，仍可经底部「播放设置」面板开关唱片。
    expect(
      find.byKey(const ValueKey('music-now-playing-background')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('music-now-playing-playback-settings')),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(
      const ValueKey('music-playback-settings-vinyl-toggle'),
    );
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(toggle, findsOneWidget);
    expect(find.text('黑胶唱片界面'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(appearance.vinylDisc.value, isTrue);
    expect(store.savedVinylDiscs.last, const <String, dynamic>{
      'enabled': true,
    });
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(disc, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无当前曲目时黑胶唱片保持空态且不可切换，出现曲目后按设置显示唱片', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final track = _track('later', title: '后来');
      final player = _FakePlayer();
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore();
      final appearance = MusicAppearanceStore(
        library: store,
        initialVinylDisc: true,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        disableAnimations: true,
      );
      final disc = find.byKey(const ValueKey('music-now-playing-disc'));
      final surface = find.byKey(const ValueKey('music-now-playing-surface'));
      expect(disc, findsNothing);
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(find.bySemanticsLabel('切换到歌词'), findsNothing);
      expect(find.bySemanticsLabel('切换到唱片'), findsNothing);
      final rect = tester.getRect(surface);
      await tester.tapAt(Offset(rect.left + 4, rect.bottom - 4));
      await tester.pump();
      expect(disc, findsNothing);
      expect(find.text('暂无歌词'), findsOneWidget);

      player.setCurrent(track);
      await tester.pumpAndSettle();
      expect(disc, findsOneWidget);
      expect(tester.getSemantics(surface).label, '切换到歌词');
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('从存储加载黑胶唱片开关：自建外观进入即显示唱片', (tester) async {
    final document = LrcParser.parse(_syncedLines(2));
    final track = _track('stored-disc', title: '存储唱片');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(
      tracks: [track],
      vinylDiscConfigData: const <String, dynamic>{'enabled': true},
    );
    final lyricsStore = _FakeLyricsStore()..documents['stored-disc'] = document;
    await _pumpPage(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-disc')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-now-playing-line-0')),
      findsNothing,
    );
    expect(store.savedVinylDiscs, isEmpty);
    await _openBackgroundSheet(tester);
    final toggle = find.byKey(const ValueKey('music-vinyl-disc-toggle'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑胶唱片 320×360 + 2.0/3.0 字号缩放不溢出且唱片位于显示区', (tester) async {
    for (final scale in <double>[2.0, 3.0]) {
      final track = _track(
        'narrow-disc-${scale.round()}',
        title: '窄屏唱片标题' * 3,
        artist: '歌手' * 4,
        album: '专辑' * 4,
      );
      final document = LrcParser.parse(_syncedLines(3));
      final player = _FakePlayer(current: track);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents[track.id] = document;
      final appearance = MusicAppearanceStore(
        library: store,
        initialVinylDisc: true,
      );
      await _pumpPage(
        tester,
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        appearance: appearance,
        textScale: scale,
        size: const Size(320, 360),
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-disc')),
        findsOneWidget,
        reason: 'scale $scale',
      );
      expect(tester.takeException(), isNull, reason: 'scale $scale');
      final surfaceRect = tester.getRect(
        find.byKey(const ValueKey('music-now-playing-surface')),
      );
      final discRect = tester.getRect(
        find.byKey(const ValueKey('music-now-playing-disc')),
      );
      expect(
        surfaceRect.contains(discRect.topLeft),
        isTrue,
        reason: 'scale $scale',
      );
      expect(
        surfaceRect.contains(discRect.bottomRight),
        isTrue,
        reason: 'scale $scale',
      );
      expect(discRect.width, greaterThan(40), reason: 'scale $scale');
      final coverRect = tester.getRect(
        find.byKey(const ValueKey('music-now-playing-disc-cover')),
      );
      expect(discRect.contains(coverRect.topLeft), isTrue);
      expect(discRect.contains(coverRect.bottomRight), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  });
}
