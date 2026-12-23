import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_lyrics_sheet.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics.dart';
import 'package:fqapp/services/music_lyrics_store.dart';
import 'package:fqapp/services/music_picker.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/widgets/home/home_design.dart';

import 'support/temp_dir.dart';

/// 可驱动的 [MusicPlayer] 测试替身：位置 / 当前曲目手动推进，记录 seek。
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

  _FakePlayer({MusicTrack? current, Duration position = Duration.zero}) {
    _current = current;
    _position = position;
    _syncPositionTick();
  }

  MusicTrack? _current;
  Duration _position = Duration.zero;
  bool _playing = false;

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

  @override
  MusicTrack? get current => _current;

  @override
  List<MusicTrack> get queue =>
      _current == null ? const <MusicTrack>[] : <MusicTrack>[_current!];

  @override
  Duration get position => _position;

  @override
  Duration get duration => Duration.zero;

  @override
  bool get playing => _playing;

  @override
  bool get hasPrevious => false;

  @override
  bool get hasNext => false;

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
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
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

/// 内存曲库替身：不触碰 Hive / 磁盘。
class _FakeLibraryStore extends MusicLibraryStore {
  _FakeLibraryStore({List<MusicTrack> tracks = const <MusicTrack>[]})
    : _tracks = List<MusicTrack>.of(tracks);

  final List<MusicTrack> _tracks;

  /// 模拟曲目在列表中可见、但按 id 查询时已被并发删除。
  bool hideTracksFromById = false;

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

MusicTrack _track(
  String id, {
  String? title,
  String? sourceName,
  String? artist,
  String? album,
  String lyricsPath = '',
}) => MusicTrack(
  id: id,
  title: title ?? '曲目$id',
  artist: artist ?? '',
  album: album ?? '',
  filePath: '/tmp/$id.mp3',
  sourceName: sourceName ?? '$id.mp3',
  sizeBytes: 4,
  addedAt: 1,
  lyricsPath: lyricsPath,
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
}) => MaterialApp(
  theme: AppTheme.createTheme(
    Brightness.light,
    style: AppThemeStyle.classic,
    einkMode: eink,
  ),
  themeAnimationDuration: Duration.zero,
  locale: const Locale('zh', 'CN'),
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

/// 通过真实的 `showModalBottomSheet` 路由打开面板的宿主页。
Widget _sheetHost({
  required _FakePlayer player,
  required MusicLibraryStore store,
  required MusicLyricsStore lyricsStore,
  required MusicPicker picker,
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
}) => _app(
  Scaffold(
    body: Builder(
      builder: (context) => Center(
        child: ElevatedButton(
          key: const ValueKey('open-lyrics-sheet'),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: false,
            backgroundColor: Colors.transparent,
            elevation: 0,
            builder: (_) => MusicLyricsSheet(
              player: player,
              store: store,
              lyricsStore: lyricsStore,
              picker: picker,
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  ),
  disableAnimations: disableAnimations,
  eink: eink,
  textScale: textScale,
);

Text _lineText(WidgetTester tester, int index) => tester.widget<Text>(
  find.descendant(
    of: find.byKey(ValueKey('music-lyrics-line-$index')),
    matching: find.byType(Text),
  ),
);

SemanticsNode _lineSemantics(WidgetTester tester, int index) =>
    tester.getSemantics(find.byKey(ValueKey('music-lyrics-line-$index')));

ScrollPosition _scrollPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(MusicLyricsSheet),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

/// 面板子树内可见的反馈文案（不能用被 modal 遮挡的 SnackBar）。
Finder _feedbackInSheet(String message) => find.descendant(
  of: find.byKey(const ValueKey('music-lyrics-sheet')),
  matching: find.text(message),
);

Finder get _feedbackBar => find.descendant(
  of: find.byKey(const ValueKey('music-lyrics-sheet')),
  matching: find.byKey(const ValueKey('music-lyrics-feedback')),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  tearDown(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
  });

  Future<void> mountSheet(
    WidgetTester tester, {
    required _FakePlayer player,
    required _FakeLibraryStore store,
    required _FakeLyricsStore lyricsStore,
    _FakePicker? picker,
    bool disableAnimations = false,
    bool eink = false,
    double textScale = 1.0,
    Size size = const Size(390, 520),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _sheetHost(
        player: player,
        store: store,
        lyricsStore: lyricsStore,
        picker: picker ?? _FakePicker(),
        disableAnimations: disableAnimations,
        eink: eink,
        textScale: textScale,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
    await tester.pumpAndSettle();
  }

  testWidgets('同步歌词随播放位置切换高亮并在下标变化时滚动', (tester) async {
    final document = LrcParser.parse(_syncedLines(24));
    final track = _track('t1', title: '同步曲', artist: '歌手');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    final palette = HomePalette.of(
      tester.element(find.byType(MusicLyricsSheet)),
    );

    // 初始位置 0s：第 0 行高亮。
    var active = _lineText(tester, 0);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, palette.ink);
    var other = _lineText(tester, 1);
    expect(other.style?.fontSize, 14.5);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, palette.muted);

    // 位置推进到 36s：第 18 行高亮，第 0 行恢复普通样式。
    player.setPosition(const Duration(seconds: 36));
    await tester.pumpAndSettle();
    active = _lineText(tester, 18);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, palette.ink);
    other = _lineText(tester, 0);
    expect(other.style?.fontSize, 14.5);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, palette.muted);

    // 自动滚动：列表位置上移且当前行在视口内。
    expect(_scrollPosition(tester).pixels, greaterThan(0));
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    final activeRect = tester.getRect(
      find.byKey(const ValueKey('music-lyrics-line-18')),
    );
    expect(activeRect.top, greaterThanOrEqualTo(viewport.top - 0.5));
    expect(activeRect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));

    // 回到开头：滚回顶部并高亮第 0 行。
    player.setPosition(Duration.zero);
    await tester.pumpAndSettle();
    expect(_scrollPosition(tester).pixels, 0);
    expect(_lineText(tester, 0).style?.color, palette.ink);
    expect(_lineText(tester, 18).style?.color, palette.muted);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击同步歌词行 seek；空文本与负时间行不 seek', (tester) async {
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
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    // 负时间行初始即高亮（timestamp <= 0），点击不 seek。
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    await tester.tap(find.byKey(const ValueKey('music-lyrics-line-0')));
    await tester.pump();
    expect(player.seeks, isEmpty);

    // 正常行点击 seek 到对应时间戳。
    await tester.tap(find.byKey(const ValueKey('music-lyrics-line-1')));
    await tester.pump();
    expect(player.seeks, [const Duration(seconds: 2)]);
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    // 空文本占位行不可点、不 seek、不参与高亮。
    await tester.tap(
      find.byKey(const ValueKey('music-lyrics-line-2')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(player.seeks, hasLength(1));
    expect(_lineText(tester, 2).style?.fontWeight, isNot(FontWeight.w600));
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    await tester.tap(find.byKey(const ValueKey('music-lyrics-line-3')));
    await tester.pump();
    expect(player.seeks, [
      const Duration(seconds: 2),
      const Duration(seconds: 6),
    ]);
    expect(_lineText(tester, 3).style?.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非同步纯文本歌词静态展示：不高亮、不滚动、点击不 seek', (tester) async {
    final plain = <String>[for (var i = 0; i < 30; i++) '纯文本第$i行'].join('\n');
    final document = LrcParser.parse(plain);
    expect(document.synced, isFalse);
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );
    final palette = HomePalette.of(
      tester.element(find.byType(MusicLyricsSheet)),
    );

    for (var i = 0; i < document.lines.length; i++) {
      final text = _lineText(tester, i);
      expect(text.style?.fontSize, 14.5, reason: 'line $i');
      expect(text.style?.fontWeight, FontWeight.w400, reason: 'line $i');
      expect(
        text.style?.color,
        anyOf(palette.ink, palette.muted),
        reason: 'line $i',
      );
    }
    // 非同步行不是 InkWell（无点击处理），不可 seek。
    expect(
      tester.widget(find.byKey(const ValueKey('music-lyrics-line-0'))),
      isNot(isA<InkWell>()),
    );

    player.setPosition(const Duration(seconds: 120));
    await tester.pumpAndSettle();
    expect(_scrollPosition(tester).pixels, 0);
    expect(_lineText(tester, 0).style?.fontSize, 14.5);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);
    expect(
      _lineText(tester, 0).style?.color,
      anyOf(palette.ink, palette.muted),
    );

    await tester.tap(
      find.byKey(const ValueKey('music-lyrics-line-0')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(player.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载中显示静态文案且不出现进度圈；切换曲目防过期结果覆盖', (tester) async {
    final t1 = _track('t1', title: '第一首');
    final t2 = _track('t2', title: '第二首');
    final load1 = Completer<LrcDocument?>();
    final load2 = Completer<LrcDocument?>();
    final lyricsStore = _FakeLyricsStore()
      ..pendingLoads['t1'] = load1
      ..pendingLoads['t2'] = load2;
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2]);
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
    );

    expect(find.text('加载中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('暂无歌词'), findsNothing);
    expect(lyricsStore.loadCalls, ['t1']);

    // 切到第二首：发起新加载，仍处于加载态（标题随当前曲目更新）。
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

    // 新曲目结果生效。
    load2.complete(LrcParser.parse('[00:00.00]新曲歌词'));
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsNothing);
    expect(find.text('新曲歌词'), findsOneWidget);
    expect(find.text('旧曲歌词'), findsNothing);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    expect(tester.takeException(), isNull);
  });

  testWidgets('卸载后迟到的加载与导入结果被安全忽略', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final load = Completer<LrcDocument?>();
    final lyricsStore = _FakeLyricsStore()..pendingLoads['t1'] = load;
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    await tester.binding.setSurfaceSize(const Size(390, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: MusicLyricsSheet(
            player: player,
            store: store,
            lyricsStore: lyricsStore,
            picker: _FakePicker(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('加载中…'), findsOneWidget);

    // 卸载面板后再完成加载：不 setState、不抛异常。
    await tester.pumpWidget(const SizedBox.shrink());
    load.complete(LrcParser.parse('[00:00.00]迟到歌词'));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // 导入选择器挂起时卸载面板，迟到的选择结果不写入、不抛异常。
    final lyricsStore2 = _FakeLyricsStore();
    final pendingPick = Completer<MusicLyricsPick?>();
    final picker2 = _FakePicker()..pendingLyricsPick = pendingPick;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: MusicLyricsSheet(
            player: player,
            store: store,
            lyricsStore: lyricsStore2,
            picker: picker2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pump();
    expect(picker2.lyricsPickCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    pendingPick.complete(_pick('夜曲.lrc', '[00:00.00]迟到导入'));
    await tester.pump();
    expect(lyricsStore2.attached, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无歌词空态显示导入入口；取消选择无变化无提示', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker();
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    expect(find.text('歌词'), findsOneWidget);
    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('导入歌词'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-close')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-handle')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();
    expect(picker.lyricsPickCalls, 1);
    expect(picker.lyricsChooserTitles, ['导入歌词']);
    expect(lyricsStore.attached, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    expect(_feedbackBar, findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const ValueKey('music-lyrics-import')),
          )
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入歌词唯一命中当前曲目：自动绑定并刷新面板显示歌词', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPick = _pick('夜曲.lrc', '[00:01.00]第一句\n[00:03.00]第二句');
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();

    expect(picker.lyricsPickCalls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(lyricsStore.attached, hasLength(1));
    expect(lyricsStore.attached.single.trackId, 't1');
    expect(find.text('暂无歌词'), findsNothing);
    expect(find.byKey(const ValueKey('music-lyrics-line-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-line-1')), findsOneWidget);
    expect(find.text('第一句'), findsOneWidget);
    expect(find.text('第二句'), findsOneWidget);
    expect(_feedbackInSheet('歌词已导入'), findsOneWidget);
    expect(_feedbackBar, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入歌词命中多首：弹选择歌曲对话框，取消无操作，选定后绑定', (tester) async {
    final t1 = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final t2 = _track('t2', title: '夜曲', sourceName: '夜曲.flac');
    final t3 = _track('t3', title: '晴天', sourceName: '晴天.mp3');
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2, t3]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '[00:02.00]新歌词');
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t2')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t3')), findsNothing);
    expect(lyricsStore.attached, isEmpty);

    // 取消：不写入、不提示、保持空态。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(lyricsStore.attached, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    expect(_feedbackBar, findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);

    // 再次导入并选择非当前曲目 t2：写入 t2，当前 t1 仍为空态，提示已导入。
    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-lyrics-pick-t2')));
    await tester.pumpAndSettle();
    expect(lyricsStore.attached, hasLength(1));
    expect(lyricsStore.attached.single.trackId, 't2');
    expect(_feedbackInSheet('歌词已导入'), findsOneWidget);
    expect(_feedbackBar, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-line-0')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入歌词无匹配曲目：列出全部曲目，选择当前曲目后刷新面板', (tester) async {
    final t1 = _track('t1', title: '晴天', sourceName: '晴天.mp3');
    final t2 = _track('t2', title: '七里香', sourceName: '七里香.flac');
    final player = _FakePlayer(current: t1);
    final store = _FakeLibraryStore(tracks: [t1, t2]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPick = _pick('未匹配.lrc', '[00:00.00]未匹配歌词');
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-lyrics-pick-t2')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-lyrics-pick-t1')));
    await tester.pumpAndSettle();
    expect(lyricsStore.attached.single.trackId, 't1');
    expect(find.text('未匹配歌词'), findsOneWidget);
    expect(find.text('暂无歌词'), findsNothing);
    expect(_feedbackInSheet('歌词已导入'), findsOneWidget);
    expect(_feedbackBar, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入进行中按钮禁用且不重复触发选择器', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final pending = Completer<MusicLyricsPick?>();
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()..pendingLyricsPick = pending;
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    final importButton = find.byKey(const ValueKey('music-lyrics-import'));
    await tester.tap(importButton);
    await tester.pump();
    expect(picker.lyricsPickCalls, 1);
    expect(tester.widget<OutlinedButton>(importButton).onPressed, isNull);

    await tester.tap(importButton, warnIfMissed: false);
    await tester.pump();
    expect(picker.lyricsPickCalls, 1);

    pending.complete(null);
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(importButton).onPressed, isNotNull);
    expect(find.byType(SnackBar), findsNothing);
    expect(_feedbackBar, findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('导入歌词失败提示', () {
    Future<void> expectImportFailure(
      WidgetTester tester, {
      required _FakePicker picker,
      required String expectedMessage,
      _FakeLibraryStore? store,
      _FakeLyricsStore? lyricsStore,
      _FakePlayer? player,
      List<MusicTrack> tracks = const <MusicTrack>[],
      bool attachAttempted = false,
    }) async {
      final track = tracks.isNotEmpty
          ? tracks.first
          : _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
      final allTracks = tracks.isNotEmpty ? tracks : [track];
      final actualPlayer = player ?? _FakePlayer(current: track);
      final actualStore = store ?? _FakeLibraryStore(tracks: allTracks);
      final actualLyricsStore = lyricsStore ?? _FakeLyricsStore();
      await mountSheet(
        tester,
        player: actualPlayer,
        store: actualStore,
        lyricsStore: actualLyricsStore,
        picker: picker,
      );
      final button = find.byKey(const ValueKey('music-lyrics-import'));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(_feedbackInSheet(expectedMessage), findsOneWidget);
      expect(_feedbackBar, findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<OutlinedButton>(button).onPressed, isNotNull);
      if (!attachAttempted) {
        expect(actualLyricsStore.attached, isEmpty);
      }
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    testWidgets('LYRICS_TOO_LARGE 映射为歌词文件过大', (tester) async {
      final picker = _FakePicker()
        ..lyricsPickError = PlatformException(
          code: 'LYRICS_TOO_LARGE',
          message: 'too big',
        );
      await expectImportFailure(
        tester,
        picker: picker,
        expectedMessage: '导入歌词失败：歌词文件过大',
      );
    });

    testWidgets('其他 PlatformException 使用 message 或 code', (tester) async {
      final picker = _FakePicker()
        ..lyricsPickError = PlatformException(
          code: 'READ_FAILED',
          message: '磁盘错误',
        );
      await expectImportFailure(
        tester,
        picker: picker,
        expectedMessage: '导入歌词失败：磁盘错误',
      );
    });

    testWidgets('PlatformException 无 message 时回退 code', (tester) async {
      final picker = _FakePicker()
        ..lyricsPickError = PlatformException(code: 'PICKER_BUSY');
      await expectImportFailure(
        tester,
        picker: picker,
        expectedMessage: '导入歌词失败：PICKER_BUSY',
      );
    });

    testWidgets('其他异常同样提示失败', (tester) async {
      final picker = _FakePicker()..lyricsPickError = StateError('boom');
      await expectImportFailure(
        tester,
        picker: picker,
        expectedMessage: '导入歌词失败：Bad state: boom',
      );
    });

    testWidgets('解析为空文档时提示暂无歌词', (tester) async {
      final picker = _FakePicker()..lyricsPick = _pick('夜曲.lrc', '  \n \n');
      await expectImportFailure(
        tester,
        picker: picker,
        expectedMessage: '导入歌词失败：暂无歌词',
      );
    });

    testWidgets('attachBytes 返回 null 时提示曲目已不存在', (tester) async {
      final picker = _FakePicker()
        ..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
      final lyricsStore = _FakeLyricsStore()..attachReturnsNull = true;
      await expectImportFailure(
        tester,
        picker: picker,
        lyricsStore: lyricsStore,
        expectedMessage: '导入歌词失败：曲目已不存在',
        tracks: [_track('t1', title: '夜曲', sourceName: '夜曲.mp3')],
        attachAttempted: true,
      );
      expect(lyricsStore.attached, hasLength(1));
    });

    testWidgets('attachBytes 抛异常时提示失败', (tester) async {
      final picker = _FakePicker()
        ..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
      final lyricsStore = _FakeLyricsStore()
        ..attachError = PlatformException(code: 'IO', message: '写盘失败');
      await expectImportFailure(
        tester,
        picker: picker,
        lyricsStore: lyricsStore,
        expectedMessage: '导入歌词失败：写盘失败',
        tracks: [_track('t1', title: '夜曲', sourceName: '夜曲.mp3')],
        attachAttempted: true,
      );
      expect(lyricsStore.attached, hasLength(1));
    });

    testWidgets('曲库为空时提示曲库为空且不写入', (tester) async {
      final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
      final picker = _FakePicker()
        ..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
      final player = _FakePlayer(current: track);
      // 通过自定义 store 让 tracks() 为空，但 player 仍有当前曲目。
      final store = _FakeLibraryStore();
      await expectImportFailure(
        tester,
        picker: picker,
        player: player,
        store: store,
        expectedMessage: '导入歌词失败：曲库为空，请先导入音乐',
      );
      expect(find.text('选择歌曲'), findsNothing);
    });

    testWidgets('歌词文本超过 512 KiB 时写入前失败', (tester) async {
      final picker = _FakePicker()
        ..lyricsPick = _pickBytes(
          '夜曲.lrc',
          List<int>.filled(LrcParser.maxFileBytes + 1, 0x61),
        );
      final lyricsStore = _FakeLyricsStore();
      await expectImportFailure(
        tester,
        picker: picker,
        lyricsStore: lyricsStore,
        expectedMessage: '导入歌词失败：歌词文件过大',
        tracks: [_track('t1', title: '夜曲', sourceName: '夜曲.mp3')],
      );
      expect(lyricsStore.attached, isEmpty);
    });

    testWidgets('选曲后曲目已不存在时提示曲目已不存在', (tester) async {
      final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
      final store = _FakeLibraryStore(tracks: [track])
        ..hideTracksFromById = true;
      final lyricsStore = _FakeLyricsStore();
      final picker = _FakePicker()
        ..lyricsPick = _pick('夜曲.lrc', '[00:00.00]第一句');
      await expectImportFailure(
        tester,
        picker: picker,
        store: store,
        lyricsStore: lyricsStore,
        expectedMessage: '导入歌词失败：曲目已不存在',
        tracks: [track],
      );
      expect(lyricsStore.attached, isEmpty);
    });
  });

  testWidgets('墨水屏：无进度圈，高亮靠字重与颜色，位置变化单帧跳转无动画', (tester) async {
    einkModeNotifier.value = true;
    final document = LrcParser.parse(_syncedLines(24));
    expect(document.synced, isTrue);
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      eink: true,
    );
    final sheetContext = tester.element(find.byType(MusicLyricsSheet));
    final palette = HomePalette.of(sheetContext);
    expect(palette.eink, isTrue);
    expect(palette.ink, Colors.black);
    expect(palette.muted, Colors.black);
    expect(Theme.of(sheetContext).colorScheme.primary, Colors.black);
    expect(Theme.of(sheetContext).scaffoldBackgroundColor, Colors.white);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    final active = _lineText(tester, 0);
    expect(active.style?.fontSize, 18);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(active.style?.color, palette.ink);
    final other = _lineText(tester, 1);
    expect(other.style?.fontSize, 14.5);
    expect(other.style?.fontWeight, FontWeight.w400);
    expect(other.style?.color, palette.muted);
    // 无彩色高亮：当前行与非当前行都是中性黑，仅字号/字重区分。
    expect(active.style?.color, Colors.black);
    expect(other.style?.color, Colors.black);

    // 单帧 pump：帧后回调里直接 jumpTo，若走动画此时位置仍应为 0。
    player.setPosition(const Duration(seconds: 36));
    await tester.pump();
    expect(_scrollPosition(tester).pixels, greaterThan(0));
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    final activeRect = tester.getRect(
      find.byKey(const ValueKey('music-lyrics-line-18')),
    );
    expect(activeRect.top, greaterThanOrEqualTo(viewport.top - 0.5));
    expect(activeRect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
    expect(_lineText(tester, 18).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 18).style?.fontSize, 18);
    expect(_lineText(tester, 18).style?.color, Colors.black);
    expect(_lineText(tester, 0).style?.color, palette.muted);
    expect(tester.takeException(), isNull);
  });

  testWidgets('禁用动画时位置变化直接跳转滚动', (tester) async {
    final document = LrcParser.parse(_syncedLines(24));
    final track = _track('t1');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      disableAnimations: true,
    );
    final palette = HomePalette.of(
      tester.element(find.byType(MusicLyricsSheet)),
    );
    expect(palette.eink, isFalse);

    player.setPosition(const Duration(seconds: 36));
    await tester.pump();
    expect(_scrollPosition(tester).pixels, greaterThan(0));
    expect(_lineText(tester, 18).style?.fontWeight, FontWeight.w600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('更换 player 后监听正确切换', (tester) async {
    final track = _track('t1');
    final document = LrcParser.parse('[00:00.00]第一行\n[00:04.00]第二行');
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
    final playerA = _FakePlayer(current: track);
    final playerB = _FakePlayer(
      current: track,
      position: const Duration(seconds: 5),
    );
    final picker = _FakePicker();
    await tester.binding.setSurfaceSize(const Size(390, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Widget build(_FakePlayer player) => _app(
      Scaffold(
        body: MusicLyricsSheet(
          key: const ValueKey('sheet'),
          player: player,
          store: store,
          lyricsStore: lyricsStore,
          picker: picker,
        ),
      ),
    );

    await tester.pumpWidget(build(playerA));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);

    await tester.pumpWidget(build(playerB));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w400);

    // 旧 player 不再驱动面板。
    playerA.setPosition(const Duration(seconds: 1));
    await tester.pump();
    expect(_lineText(tester, 1).style?.fontWeight, FontWeight.w600);

    // 新 player 驱动高亮与点击 seek。
    playerB.setPosition(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(_lineText(tester, 0).style?.fontWeight, FontWeight.w600);
    await tester.tap(find.byKey(const ValueKey('music-lyrics-line-1')));
    await tester.pump();
    expect(playerB.seeks, [const Duration(seconds: 4)]);
    expect(playerA.seeks, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    playerA.setPosition(const Duration(seconds: 2));
    playerB.setPosition(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌词挂载路径变化时 lyricsStore.changes 触发重载', (tester) async {
    final track = _track('t1', title: '曲目一');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    await mountSheet(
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

  testWidgets('窄屏 320dp、平板 768dp 与宽屏 1280dp 下歌词面板与选曲对话框均不溢出', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final longTitle = '很长的歌曲标题' * 8;
    final longArtist = '很长的歌手名' * 6;
    final longTrack = _track(
      'long',
      title: longTitle,
      sourceName: 'long.mp3',
      artist: longArtist,
      album: '专辑',
    );
    final document = LrcParser.parse(
      '[00:00.00]${'很长的歌词内容' * 12}\n'
      '[00:02.00]第二行\n'
      '[00:04.00]${'Long lyric token ' * 16}',
    );
    final lyricsStore = _FakeLyricsStore()..documents['long'] = document;
    final emptyLyricsStore = _FakeLyricsStore();
    final store = _FakeLibraryStore(tracks: [longTrack]);

    for (final size in const <Size>[
      Size(320, 640),
      Size(768, 1024),
      Size(1280, 800),
    ]) {
      await tester.binding.setSurfaceSize(size);
      for (final lyrics in <_FakeLyricsStore>[lyricsStore, emptyLyricsStore]) {
        final player = _FakePlayer(current: longTrack);
        await tester.pumpWidget(
          _sheetHost(
            player: player,
            store: store,
            lyricsStore: lyrics,
            picker: _FakePicker(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicLyricsSheet), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'size $size');
        final sheetRect = tester.getRect(
          find.byKey(const ValueKey('music-lyrics-sheet')),
        );
        expect(sheetRect.width, lessThanOrEqualTo(640.5), reason: 'size $size');
        expect(sheetRect.width, greaterThan(0), reason: 'size $size');
        if (size.width > 640) {
          expect(sheetRect.left, closeTo((size.width - 640) / 2, 0.5));
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }

    // 320dp 下打开选曲对话框（长标题）同样不溢出。
    await tester.binding.setSurfaceSize(const Size(320, 640));
    final another = _track(
      'other',
      title: '另一首很长的歌曲标题' * 4,
      sourceName: 'other.flac',
      artist: '歌手',
    );
    final dialogStore = _FakeLibraryStore(tracks: [longTrack, another]);
    final dialogLyricsStore = _FakeLyricsStore();
    final dialogPlayer = _FakePlayer(current: longTrack);
    final picker = _FakePicker()
      ..lyricsPick = _pick('未匹配.lrc', '[00:00.00]对话框歌词');
    await tester.pumpWidget(
      _sheetHost(
        player: dialogPlayer,
        store: dialogStore,
        lyricsStore: dialogLyricsStore,
        picker: picker,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
    await tester.pumpAndSettle();
    expect(find.text('选择歌曲'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-lyrics-pick-long')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-lyrics-pick-other')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('矮视口 + 大字号下加载态与空态可滚动不溢出', (tester) async {
    final track = _track('t1', title: '矮屏曲标题', sourceName: '夜曲.mp3');
    final store = _FakeLibraryStore(tracks: [track]);
    final pending = Completer<LrcDocument?>();
    final loadingStore = _FakeLyricsStore()..pendingLoads['t1'] = pending;
    final player = _FakePlayer(current: track);

    // 加载态：矮视口 + 2.0 字号缩放 + 模态面板。
    await tester.binding.setSurfaceSize(const Size(640, 180));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _sheetHost(
        player: player,
        store: store,
        lyricsStore: loadingStore,
        picker: _FakePicker(),
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);

    // 空态：矮视口 + 1.5 字号缩放 + 模态面板。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(const Size(640, 260));
    final emptyPlayer = _FakePlayer(current: track);
    final emptyStore = _FakeLyricsStore();
    await tester.pumpWidget(
      _sheetHost(
        player: emptyPlayer,
        store: store,
        lyricsStore: emptyStore,
        picker: _FakePicker(),
        textScale: 1.5,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
    await tester.pumpAndSettle();
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    // 可滚动到导入按钮，按钮可点。
    await tester.ensureVisible(
      find.byKey(const ValueKey('music-lyrics-import')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('同步歌词行语义暴露选中状态且仅朗读一次文本', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final document = LrcParser.parse(_syncedLines(6));
      final track = _track('t1');
      final player = _FakePlayer(current: track, position: Duration.zero);
      final store = _FakeLibraryStore(tracks: [track]);
      final lyricsStore = _FakeLyricsStore()..documents['t1'] = document;
      await mountSheet(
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
      expect(otherNode.label, '第1行');

      // 切换位置后选中态迁移到新行。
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
      // 文字断言仍保留。
      expect(find.text('第0行'), findsOneWidget);
      expect(find.text('第2行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('面板内联反馈 4 秒后自动清除，重复设置重置计时', (tester) async {
    final track = _track('t1', title: '夜曲', sourceName: '夜曲.mp3');
    final player = _FakePlayer(current: track);
    final store = _FakeLibraryStore(tracks: [track]);
    final lyricsStore = _FakeLyricsStore();
    final picker = _FakePicker()
      ..lyricsPickError = PlatformException(
        code: 'LYRICS_TOO_LARGE',
        message: 'too big',
      );
    await mountSheet(
      tester,
      player: player,
      store: store,
      lyricsStore: lyricsStore,
      picker: picker,
    );

    Future<void> triggerFailure() async {
      await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
      await tester.pumpAndSettle();
    }

    const message = '导入歌词失败：歌词文件过大';
    await triggerFailure();
    expect(_feedbackInSheet(message), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(_feedbackInSheet(message), findsOneWidget);

    // 再次触发同文案：计时重置，2 秒后仍可见。
    await triggerFailure();
    expect(_feedbackInSheet(message), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(_feedbackInSheet(message), findsOneWidget);
    expect(_feedbackBar, findsOneWidget);

    // 超过 4 秒后自动清除。
    await tester.pump(const Duration(seconds: 3));
    expect(_feedbackInSheet(message), findsNothing);
    expect(_feedbackBar, findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('真实 MusicLibraryStore / MusicLyricsStore 写盘', () {
    Future<void> pumpUntilReal(
      WidgetTester tester,
      bool Function() condition, {
      int attempts = 400,
    }) async {
      for (var i = 0; i < attempts; i++) {
        if (condition()) {
          await tester.pump();
          return;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
      fail('condition was not met after $attempts attempts');
    }

    testWidgets('经 modal 导入：真实落盘 lyrics/<id>.lrc、更新 lyricsPath 并刷新歌词', (
      tester,
    ) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final setup = await tester.runAsync(() async {
        final temp = await Directory.systemTemp.createTemp(
          'fqapp-lyrics-real-',
        );
        Directory(p.join(temp.path, 'hive')).createSync(recursive: true);
        Hive.init(p.join(temp.path, 'hive'));
        final srcDir = Directory(p.join(temp.path, 'src'))
          ..createSync(recursive: true);
        final src1 = File(p.join(srcDir.path, 'lyrics_demo_track.mp3'))
          ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
        final src2 = File(p.join(srcDir.path, 'other_track.mp3'))
          ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
        final libraryRoot = Directory(p.join(temp.path, 'library'));
        final library = MusicLibraryStore(
          directoryResolver: () async => libraryRoot,
        );
        await library.warmUp();
        final first = await library.importSources([
          MusicImportSource(path: src1.path, name: 'lyrics_demo_track.mp3'),
        ]);
        final second = await library.importSources([
          MusicImportSource(path: src2.path, name: 'other_track.mp3'),
        ]);
        expect(first.imported, 1);
        expect(second.imported, 1);
        final track = library.tracks().firstWhere(
          (item) => item.sourceName == 'lyrics_demo_track.mp3',
        );
        final lyricsStore = MusicLyricsStore(library: library);
        return (temp, library, lyricsStore, track);
      });
      final (temp, library, lyricsStore, track) = setup!;
      final libraryRoot = p.join(temp.path, 'library');

      try {
        final picker = _FakePicker()
          ..lyricsPick = _pick('other_track.lrc', '[00:02.00]跨曲歌词');
        final player = _FakePlayer(current: track);
        await tester.binding.setSurfaceSize(const Size(390, 640));
        await tester.pumpWidget(
          _sheetHost(
            player: player,
            store: library,
            lyricsStore: lyricsStore,
            picker: picker,
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('open-lyrics-sheet')));
        await tester.pumpAndSettle();
        expect(find.text('暂无歌词'), findsOneWidget);

        // 跨曲导入：命中另一首曲目，当前曲目仍为空态，反馈在面板内可见。
        await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
        await pumpUntilReal(
          tester,
          () =>
              picker.lyricsPickCalls >= 1 &&
              library
                  .tracks()
                  .firstWhere((item) => item.sourceName == 'other_track.mp3')
                  .lyricsPath
                  .isNotEmpty &&
              find
                  .byKey(const ValueKey('music-lyrics-feedback'))
                  .evaluate()
                  .isNotEmpty,
        );
        await tester.pumpAndSettle();
        final other = library.tracks().firstWhere(
          (item) => item.sourceName == 'other_track.mp3',
        );
        final otherPath = p.join(
          libraryRoot,
          'music',
          'lyrics',
          '${other.id}.lrc',
        );
        expect(other.lyricsPath, otherPath);
        expect(File(otherPath).existsSync(), isTrue);
        expect(
          await tester.runAsync(() => File(otherPath).readAsString()),
          '[00:02.00]跨曲歌词',
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('music-lyrics-sheet')),
            matching: find.text('跨曲歌词'),
          ),
          findsNothing,
        );
        expect(find.text('暂无歌词'), findsOneWidget);
        expect(_feedbackInSheet('歌词已导入'), findsOneWidget);
        expect(_feedbackBar, findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('music-lyrics-import')),
              )
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);

        // 当前曲目导入：真实落盘 lyrics/<id>.lrc、更新 lyricsPath 并刷新面板。
        picker.lyricsPick = _pick(
          'lyrics_demo_track.lrc',
          '[00:01.00]真实写盘歌词\n[00:03.00]第二句',
        );
        await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
        await pumpUntilReal(
          tester,
          () =>
              picker.lyricsPickCalls >= 2 &&
              library.trackById(track.id)?.lyricsPath.isNotEmpty == true &&
              find.text('真实写盘歌词').evaluate().isNotEmpty &&
              find
                  .byKey(const ValueKey('music-lyrics-feedback'))
                  .evaluate()
                  .isNotEmpty,
        );
        await tester.pumpAndSettle();

        final updated = library.trackById(track.id)!;
        final expectedPath = p.join(
          libraryRoot,
          'music',
          'lyrics',
          '${track.id}.lrc',
        );
        expect(updated.lyricsPath, expectedPath);
        expect(File(expectedPath).existsSync(), isTrue);
        expect(
          await tester.runAsync(() => File(expectedPath).readAsString()),
          '[00:01.00]真实写盘歌词\n[00:03.00]第二句',
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('music-lyrics-sheet')),
            matching: find.text('真实写盘歌词'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('music-lyrics-line-1')),
          findsOneWidget,
        );
        expect(find.text('暂无歌词'), findsNothing);
        expect(_feedbackInSheet('歌词已导入'), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        lyricsStore.dispose();
        // Hive 的写队列由 fake-async 区发起的写入持有，close() 需交替让出
        // 真实事件循环与 fake 微任务才会完成（不能在 runAsync 里直接 await）。
        var cleaned = false;
        Object? cleanupError;
        unawaited(
          Hive.close()
              .then((_) => deleteTempDir(temp))
              .then(
                (_) {
                  cleaned = true;
                },
                onError: (Object error) {
                  cleanupError = error;
                  cleaned = true;
                },
              ),
        );
        for (var i = 0; i < 800 && !cleaned; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await tester.pump(const Duration(milliseconds: 2));
        }
        if (cleanupError != null) throw cleanupError!;
        expect(cleaned, isTrue, reason: 'real store cleanup did not finish');
      }
    });
  });
}
