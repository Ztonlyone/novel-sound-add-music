import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/pages/music_lyrics_sheet.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics.dart';
import 'package:fqapp/services/music_lyrics_store.dart';
import 'package:fqapp/services/music_picker.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/home/home_design.dart';

import 'support/temp_dir.dart';

const _emptyMessage = '曲库还是空的。导入本地音频文件后，就能在这里播放。';

const _nativeChannel = 'fqapp/native_player';
const _eventsChannel = 'fqapp/native_player/events';
int _playerIdCounter = 5000;

/// Minimal native-player mock for the §5.4 semantics/highlight test.
class _NativeHost {
  _NativeHost(this._events);

  final StreamController<dynamic> _events;

  Future<dynamic> invoke(String channel, String method, dynamic args) async {
    if (channel != _nativeChannel) return null;
    switch (method) {
      case 'create':
        final playerId = _playerIdCounter++;
        scheduleMicrotask(() {
          if (!_events.isClosed) {
            _events.add({
              'playerId': playerId,
              'type': 'created',
              'value': playerId,
            });
          }
        });
        return <String, dynamic>{'playerId': playerId};
      case 'play':
        final id = (args as Map)['id'] as int;
        if (!_events.isClosed) {
          _events.add({'playerId': id, 'type': 'playing', 'value': true});
        }
        return null;
      case 'pause':
        final id = (args as Map)['id'] as int;
        if (!_events.isClosed) {
          _events.add({'playerId': id, 'type': 'playing', 'value': false});
        }
        return null;
      default:
        return null;
    }
  }
}

Widget _app(Widget home) => MaterialApp(
  theme: AppTheme.createTheme(Brightness.light, style: AppThemeStyle.classic),
  themeAnimationDuration: Duration.zero,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: home,
);

/// In-memory store double; never touches Hive or the real music directory.
class _FakeStore extends MusicLibraryStore {
  _FakeStore({List<MusicTrack> tracks = const <MusicTrack>[]})
    : _tracks = List<MusicTrack>.of(tracks);

  final List<MusicTrack> _tracks;
  final List<List<MusicImportSource>> batches = <List<MusicImportSource>>[];
  MusicImportResult nextResult = const MusicImportResult(
    imported: 1,
    skipped: 0,
  );
  Object? importError;
  Completer<void>? importGate;
  void Function(int done, int total)? lastOnProgress;
  void Function(String name, int copiedBytes, int totalBytes)?
  lastOnFileProgress;
  int removeCalls = 0;

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  @override
  List<MusicTrack> tracks() {
    final rows = List<MusicTrack>.of(_tracks);
    rows.sort((a, b) {
      final byAdded = a.addedAt.compareTo(b.addedAt);
      return byAdded != 0 ? byAdded : a.title.compareTo(b.title);
    });
    return List<MusicTrack>.unmodifiable(rows);
  }

  @override
  MusicTrack? trackById(String id) {
    for (final track in _tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  @override
  Future<MusicImportResult> importSources(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
    void Function(String name, int copiedBytes, int totalBytes)? onFileProgress,
  }) async {
    batches.add(List<MusicImportSource>.of(sources));
    lastOnProgress = onProgress;
    lastOnFileProgress = onFileProgress;
    final gate = importGate;
    if (gate != null) await gate.future;
    final error = importError;
    if (error != null) throw error;
    return nextResult;
  }

  @override
  Future<void> remove(MusicTrack track) async {
    removeCalls++;
    _tracks.removeWhere((item) => item.id == track.id);
    changes.value++;
  }
}

/// Controllable picker double; records every contract call.
class _FakePicker implements MusicPicker {
  MusicPickOutcome outcome = const MusicPickOutcome(cancelled: true);
  Object? pickError;
  Completer<MusicPickOutcome>? pendingPick;
  StreamController<MusicImportProgress>? _progress;
  int pickCalls = 0;
  final List<String?> chooserTitles = <String?>[];
  int cancelCalls = 0;
  final List<List<MusicPickedFile>> discarded = <List<MusicPickedFile>>[];

  StreamController<MusicImportProgress> _controller() =>
      _progress ??= StreamController<MusicImportProgress>.broadcast();

  void emit(MusicImportProgress progress) => _controller().add(progress);

  Future<void> close() async {
    await _progress?.close();
  }

  @override
  Stream<MusicImportProgress> get progress => _controller().stream;

  @override
  Future<MusicPickOutcome> pickAudio({String? chooserTitle}) async {
    pickCalls++;
    chooserTitles.add(chooserTitle);
    final pending = pendingPick;
    if (pending != null) return pending.future;
    final error = pickError;
    if (error != null) throw error;
    return outcome;
  }

  @override
  Future<void> cancelCurrent() async {
    cancelCalls++;
  }

  @override
  Future<void> discardStaged(Iterable<MusicPickedFile> files) async {
    discarded.add(List<MusicPickedFile>.of(files));
  }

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
}

/// In-memory [MusicLyricsStore] double; never touches Hive or real files.
class _FakeLyricsStore implements MusicLyricsStore {
  _FakeLyricsStore({Map<String, LrcDocument>? documents})
    : _documents = <String, LrcDocument>{...?documents};

  final Map<String, LrcDocument> _documents;

  @override
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final List<String> loadCalls = <String>[];
  final List<({String trackId, List<int> bytes})> attached =
      <({String trackId, List<int> bytes})>[];

  @override
  Future<LrcDocument?> load(MusicTrack track) async {
    loadCalls.add(track.id);
    return _documents[track.id];
  }

  @override
  Future<MusicTrack?> attachBytes(MusicTrack track, List<int> bytes) async {
    attached.add((trackId: track.id, bytes: List<int>.of(bytes)));
    final document = LrcParser.parseBytes(bytes);
    if (document.isEmpty) return null;
    _documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> attachText(MusicTrack track, String text) async {
    final document = LrcParser.parse(text);
    if (document.isEmpty) return null;
    _documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> importSidecar(MusicTrack track, String lrcPath) async =>
      null;

  @override
  void invalidate(String trackId) {
    _documents.remove(trackId);
    changes.value++;
  }

  @override
  void dispose() {
    changes.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late _FakePicker picker;
  late _FakeStore store;

  setUpAll(() async {
    hiveDir = await Directory.systemTemp.createTemp('fqapp-music-page-');
    Hive.init(hiveDir.path);
    // Open the singleton's box outside the widget test's fake-async zone:
    // MusicPlayer.restore() reads the singleton store's playback state.
    await MusicLibraryStore.instance.warmUp();
  });

  tearDownAll(() async {
    try {
      await Hive.close().timeout(
        const Duration(seconds: 2),
        onTimeout: () => <void>[],
      );
    } catch (_) {}
    await deleteTempDir(hiveDir);
  });

  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    picker = _FakePicker();
    store = _FakeStore();
  });

  tearDown(() async {
    await picker.close();
  });

  Map<String, dynamic> trackMap({
    required String id,
    required String title,
    required String filePath,
    String artist = '',
    String album = '',
    String? sourceName,
    int? sizeBytes,
    int addedAt = 0,
    int durationMs = 0,
  }) => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'filePath': filePath,
    'sourceName': sourceName ?? p.basename(filePath),
    'sizeBytes': sizeBytes ?? File(filePath).lengthSync(),
    'addedAt': addedAt,
    'durationMs': durationMs,
  };

  MusicTrack trackFromMap(Map<String, dynamic> map) => MusicTrack.fromMap(map)!;

  File audioFile(String name, {List<int> bytes = const [1, 2, 3, 4]}) {
    final dir = Directory(p.join(hiveDir.path, 'media'))
      ..createSync(recursive: true);
    final file = File(p.join(dir.path, name));
    file.writeAsBytesSync(bytes, flush: true);
    return file;
  }

  MusicPickedFile picked(String name, {String token = 'tok'}) =>
      MusicPickedFile(
        token: token,
        name: name,
        stagedPath: p.join(hiveDir.path, 'stage', name),
        sizeBytes: 4,
      );

  Future<void> mountPage(
    WidgetTester tester, {
    MusicPlayer? player,
    MusicLibraryStore? customStore,
    _FakePicker? customPicker,
    MusicLyricsStore? lyricsStore,
  }) async {
    final page = MusicLibraryPage(
      picker: customPicker ?? picker,
      store: customStore ?? store,
      player: player ?? MusicPlayer.forTesting(),
      lyricsStore: lyricsStore,
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(_app(page));
    await tester.pumpAndSettle();
  }

  Future<void> unmountPage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  /// Pumps fake frames while giving real file/box/plugin I/O event-loop turns.
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    String? reason,
    int attempts = 200,
  }) async {
    for (var i = 0; i < attempts; i++) {
      if (condition()) {
        await tester.pump();
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    if (condition()) {
      await tester.pump();
      return;
    }
    fail(reason ?? 'Condition was not met after $attempts attempts');
  }

  /// Waits until an import run finished (picker.discarded got a new entry and
  /// the plus button is back), giving real I/O/microtask turns via runAsync.
  Future<void> waitForImportIdle(
    WidgetTester tester, {
    required int discardedCount,
  }) async {
    await pumpUntil(
      tester,
      () =>
          picker.discarded.length >= discardedCount &&
          find.byKey(const ValueKey('music-import')).evaluate().isNotEmpty,
      reason: 'import should finish and restore the plus action',
    );
    await tester.pumpAndSettle();
  }

  group('mergeImportProgress', () {
    test('weights native copy 0-60% and store import 60-100%', () {
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(stage: MusicImportStage.picking),
        ).fraction,
        isNull,
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(
            stage: MusicImportStage.copying,
            copiedBytes: 50,
            totalBytes: 100,
          ),
        ).fraction,
        closeTo(0.3, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(
            stage: MusicImportStage.copying,
            copiedBytes: 50,
            totalBytes: 100,
          ),
          store: const MusicImportProgress(
            stage: MusicImportStage.importing,
            done: 1,
            total: 2,
          ),
        ).fraction,
        closeTo(0.8, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(),
          store: const MusicImportProgress(
            stage: MusicImportStage.importing,
            done: 0,
            total: 2,
            copiedBytes: 50,
            totalBytes: 100,
          ),
        ).fraction,
        closeTo(0.7, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(),
          store: const MusicImportProgress(
            stage: MusicImportStage.done,
            done: 2,
            total: 2,
          ),
        ).fraction,
        1.0,
      );
      // MusicImportProgress.fraction contract.
      expect(
        const MusicImportProgress(
          stage: MusicImportStage.importing,
          done: 1,
          total: 2,
        ).fraction,
        0.5,
      );
      expect(
        const MusicImportProgress(
          stage: MusicImportStage.copying,
          copiedBytes: 10,
          totalBytes: 0,
        ).fraction,
        isNull,
      );
      expect(
        const MusicImportProgress(copiedBytes: 200, totalBytes: 100).fraction,
        1.0,
      );
    });
  });

  testWidgets('空曲库显示引导文案、导入入口与标题', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mountPage(tester);

    expect(find.text('本地音乐'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byTooltip('导入音频'), findsOneWidget);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '导入音频'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-play-toggle')), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('曲目列表渲染标题、副标题、时长与删除按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final first = audioFile('first.mp3');
    final second = audioFile('second.m4a');
    final third = audioFile('third.flac');
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 't1',
            title: '夜曲',
            artist: '周杰伦',
            album: '十一月的萧邦',
            filePath: first.path,
            addedAt: 1,
            durationMs: 65000,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 't2',
            title: '无标签纯音乐',
            filePath: second.path,
            addedAt: 2,
            durationMs: 0,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 't3',
            title: '只有歌手',
            artist: '久石让',
            filePath: third.path,
            addedAt: 3,
            durationMs: 5000,
          ),
        ),
      ],
    );
    await mountPage(tester);

    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('无标签纯音乐'), findsOneWidget);
    expect(find.text('只有歌手'), findsOneWidget);

    // 副标题：artist · album，空时隐藏。
    expect(find.text('周杰伦 · 十一月的萧邦'), findsOneWidget);
    expect(find.text('久石让'), findsOneWidget);
    final unbrandedTexts = find.descendant(
      of: find.byKey(const ValueKey('music-track-t2')),
      matching: find.byType(Text),
    );
    expect(unbrandedTexts, findsOneWidget);

    // 时长：有 durationMs 才显示；65000ms → 01:05，5000ms → 00:05。
    expect(find.text('01:05'), findsOneWidget);
    expect(find.text('00:05'), findsOneWidget);
    expect(find.text('00:00'), findsNothing);

    for (final id in ['t1', 't2', 't3']) {
      final row = find.byKey(ValueKey('music-track-$id'));
      expect(row, findsOneWidget);
      expect(tester.widget<InkWell>(row).onTap, isNotNull);
      final delete = find.byKey(ValueKey('music-delete-$id'));
      expect(delete, findsOneWidget);
      final deleteButton = tester.widget<IconButton>(delete);
      expect(deleteButton.tooltip, '删除');
      expect(deleteButton.onPressed, isNotNull);
    }

    // addedAt 升序排列。
    final firstY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t1')))
        .dy;
    final secondY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t2')))
        .dy;
    final thirdY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t3')))
        .dy;
    expect(firstY, lessThan(secondY));
    expect(secondY, lessThan(thirdY));

    expect(find.byKey(const ValueKey('music-play-toggle')), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('超长标题与超长时长在窄屏与 Windows 宽屏下都不溢出', (tester) async {
    final file = audioFile('long.mp3');
    final longTitle = '很长的歌曲标题' * 12;
    final longArtist = '很长的歌手名' * 8;
    final longAlbum = '很长的专辑名' * 8;
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 'long',
            title: longTitle,
            artist: longArtist,
            album: longAlbum,
            filePath: file.path,
            addedAt: 1,
            durationMs: 360000000,
          ),
        ),
      ],
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final configurations = <(TargetPlatform, Size)>[
      (TargetPlatform.android, const Size(390, 844)),
      (TargetPlatform.windows, const Size(1280, 800)),
    ];
    for (final (platform, size) in configurations) {
      debugDefaultTargetPlatformOverride = platform;
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: MusicPlayer.forTesting(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(longTitle), findsOneWidget);
      expect(find.text('$longArtist · $longAlbum'), findsOneWidget);
      expect(find.text('6000:00'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-long')), findsOneWidget);

      final title = tester.widget<Text>(find.text(longTitle));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final subtitle = tester.widget<Text>(
        find.text('$longArtist · $longAlbum'),
      );
      expect(subtitle.maxLines, 1);
      expect(subtitle.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);

      await unmountPage(tester);
    }
  });

  testWidgets('取消选择文件时不导入也不报错，且空态按钮同样接线', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(picker.pickCalls, 1);
    expect(picker.chooserTitles, ['导入']);
    expect(store.batches, isEmpty);
    expect(picker.discarded, hasLength(1));
    expect(picker.discarded.single, isEmpty);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // 空状态里的「导入音频」按钮也走同一套选择流程。
    await tester.tap(find.widgetWithText(FilledButton, '导入音频'));
    await waitForImportIdle(tester, discardedCount: 2);
    expect(picker.pickCalls, 2);
    expect(picker.chooserTitles, ['导入', '导入']);
    expect(picker.discarded, hasLength(2));
    expect(store.batches, isEmpty);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('重复导入已存在的同文件提示没有新增音频', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final existing = audioFile('existing.mp3');
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 'existing',
            title: '已存在',
            filePath: existing.path,
            sourceName: '01 夜曲.mp3',
            sizeBytes: 3,
            addedAt: 1,
            durationMs: 3000,
          ),
        ),
      ],
    )..nextResult = const MusicImportResult(imported: 0, skipped: 1);
    final staged = picked('01 夜曲.mp3', token: 'tok-dup');
    picker.outcome = MusicPickOutcome(files: [staged]);
    await mountPage(tester);
    final changesBefore = store.changes.value;

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(find.text('没有新增音频'), findsOneWidget);
    expect(store.tracks(), hasLength(1));
    expect(store.trackById('existing'), isNotNull);
    expect(store.changes.value, changesBefore);
    expect(find.text('已存在'), findsOneWidget);
    expect(find.text('00:03'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-track-existing')), findsOneWidget);
    expect(store.batches, hasLength(1));
    expect(store.batches.single.single.name, '01 夜曲.mp3');
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      '01 夜曲.mp3',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  for (final code in const [
    'PICKER_UNAVAILABLE',
    'PICKER_BUSY',
    'NO_ACTIVITY',
  ]) {
    testWidgets('文件选择器失败 $code 时提示无法打开文件选择器', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      picker.pickError = PlatformException(code: code);
      await mountPage(tester);
      final changesBefore = store.changes.value;

      await tester.tap(find.byKey(const ValueKey('music-import')));
      await waitForImportIdle(tester, discardedCount: 1);

      expect(
        find.text('无法打开文件选择器'),
        findsOneWidget,
        reason: 'code $code should map to picker failure text',
      );
      expect(picker.pickCalls, 1);
      expect(store.batches, isEmpty);
      expect(picker.discarded, hasLength(1));
      expect(picker.discarded.single, isEmpty);
      expect(find.text(_emptyMessage), findsOneWidget);
      expect(store.tracks(), isEmpty);
      expect(store.changes.value, changesBefore);
      expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });
  }

  testWidgets('不支持的格式给出拒绝提示且不发送给 store', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    picker.outcome = const MusicPickOutcome(
      rejected: [
        MusicRejectedFile(name: 'old.ape', reason: 'unsupported'),
        MusicRejectedFile(name: 'radio.wma', reason: 'unsupported'),
        MusicRejectedFile(name: 'huge.flac', reason: 'too_large'),
        MusicRejectedFile(name: 'broken.mp3', reason: 'read_failed'),
      ],
    );
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(store.batches, isEmpty);
    expect(find.textContaining('2 个文件格式不支持'), findsOneWidget);
    expect(find.textContaining('不支持的格式：old.ape, radio.wma'), findsOneWidget);
    expect(find.textContaining('「huge.flac」过大，已跳过'), findsOneWidget);
    expect(find.textContaining('无法读取「broken.mp3」'), findsOneWidget);
    expect(picker.discarded, hasLength(1));
    expect(picker.discarded.single, isEmpty);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('导入中显示进度条并随 picker 与 store 进度推进', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<MusicPickOutcome>();
    picker.pendingPick = pending;
    store.importGate = Completer<void>();
    store.nextResult = const MusicImportResult(imported: 1, skipped: 0);
    final staged = picked('01 - 长歌.flac', token: 'tok-progress');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await tester.pump();
    await tester.pump();

    // Picking stage: cancel button replaces plus, progress is indeterminate.
    expect(picker.chooserTitles, ['导入']);
    expect(find.byKey(const ValueKey('music-import')), findsNothing);
    expect(find.byKey(const ValueKey('music-import-cancel')), findsOneWidget);
    expect(find.byTooltip('取消导入'), findsOneWidget);
    var bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNull);

    // Native copy progress: first file 50/100 bytes, 2 files total
    // -> 0.6 * ((0 + 0.5) / 2) = 0.15.
    picker.emit(
      const MusicImportProgress(
        stage: MusicImportStage.copying,
        copiedBytes: 50,
        totalBytes: 100,
        done: 0,
        total: 2,
      ),
    );
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.15, 1e-9));

    // Unknown byte total -> indeterminate.
    picker.emit(
      const MusicImportProgress(
        stage: MusicImportStage.copying,
        done: 0,
        total: 2,
      ),
    );
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNull);

    // Finish picking; store import begins and blocks on the gate.
    pending.complete(MusicPickOutcome(files: [staged]));
    await pumpUntil(tester, () => store.batches.isNotEmpty);
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.6, 1e-9));

    // Byte progress within the first of one file -> 0.6 + 0.4 * 0.5 = 0.8.
    store.lastOnFileProgress!.call('01 - 长歌.flac', 50, 100);
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.8, 1e-9));

    // File count progress 1/1 -> 1.0.
    store.lastOnProgress!.call(1, 1);
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(1.0, 1e-9));

    store.importGate!.complete();
    await pumpUntil(tester, () => find.text('已导入 1 首').evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    expect(find.text('已导入 1 首'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(picker.discarded.single.map((file) => file.token).toList(), [
      'tok-progress',
    ]);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('导入中取消按钮调用 cancelCurrent 并在结束时复位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<MusicPickOutcome>();
    picker.pendingPick = pending;
    final staged = picked('half.flac', token: 'tok-cancel');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await tester.pump();
    await tester.pump();
    final cancel = find.byKey(const ValueKey('music-import-cancel'));
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await tester.pump();
    expect(picker.cancelCalls, 1);

    // Native already finished one file before honouring the cancel.
    pending.complete(MusicPickOutcome(files: [staged], cancelled: true));
    await pumpUntil(
      tester,
      () =>
          find.textContaining('已取消，已导入 1 首').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('music-import')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();

    expect(store.batches, hasLength(1));
    expect(find.textContaining('已导入 1 首'), findsOneWidget);
    expect(find.textContaining('已取消，已导入 1 首'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      'half.flac',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('store 失败时提示导入失败并清理暂存文件', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final staged = picked('broken.flac', token: 'tok-fail');
    picker.outcome = MusicPickOutcome(files: [staged]);
    store.importError = StateError('disk unavailable');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(store.batches, hasLength(1));
    expect(find.textContaining('导入失败：'), findsOneWidget);
    expect(find.textContaining('disk unavailable'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.token).toList(), [
      'tok-fail',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('store 返回的失败归因汇总进提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final staged = picked('ok.mp3', token: 'tok-summary');
    picker.outcome = MusicPickOutcome(files: [staged]);
    store.nextResult = const MusicImportResult(
      imported: 1,
      skipped: 3,
      failures: [
        MusicImportFailure(name: 'bad.ape', reason: 'unsupported'),
        MusicImportFailure(name: 'less.flac', reason: 'storage'),
        MusicImportFailure(name: 'broken.mp3', reason: 'read_failed'),
      ],
    );
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(find.textContaining('已导入 1 首，跳过 3 个'), findsOneWidget);
    expect(find.textContaining('不支持的格式：bad.ape'), findsOneWidget);
    expect(find.textContaining('存储空间不足或文件过大'), findsOneWidget);
    expect(find.textContaining('无法读取「broken.mp3」'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      'ok.mp3',
    ]);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  group('当前曲目行的高亮语义（§5.4）', () {
    Semantics rowSemantics(WidgetTester tester, String id) =>
        tester.widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(ValueKey('music-track-$id')),
                matching: find.byType(Semantics),
              )
              .first,
        );

    testWidgets('restored current track is selected, bold and accented', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final firstFile = audioFile('highlight-first.mp3');
      final secondFile = audioFile('highlight-second.mp3');
      final tracks = [
        trackFromMap(
          trackMap(
            id: 'h1',
            title: '第一首',
            filePath: firstFile.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 'h2',
            title: '当前曲',
            filePath: secondFile.path,
            addedAt: 2,
            durationMs: 90000,
          ),
        ),
      ];
      store = _FakeStore(tracks: tracks);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final player = MusicPlayer.forTesting();

      await tester.runAsync(() async {
        await box.putAll({
          'track:h1': tracks[0].toMap(),
          'track:h2': tracks[1].toMap(),
          'state:playback': {
            'queueIds': ['h1', 'h2'],
            'index': 1,
            'positionMs': 0,
          },
        });
      });
      try {
        await mountPage(tester, player: player);
        await tester.pumpAndSettle();
        expect(player.current?.id, 'h2');

        final context = tester.element(find.byType(MusicLibraryPage));
        final palette = HomePalette.of(context);

        final activeSemantics = rowSemantics(tester, 'h2');
        expect(activeSemantics.properties.selected, isTrue);
        expect(activeSemantics.properties.button, isTrue);
        // 标题由子树 Text 提供，避免 TalkBack 重复朗读。
        expect(activeSemantics.properties.label, isNull);
        expect(rowSemantics(tester, 'h1').properties.selected, isFalse);

        // Paused/restored track keeps the active highlight but uses the
        // paused headphones glyph rather than the playing waveform.
        final activeRow = find.byKey(const ValueKey('music-track-h2'));
        final activeTitle = tester.widget<Text>(
          find.descendant(of: activeRow, matching: find.text('当前曲')),
        );
        expect(activeTitle.style?.fontWeight, FontWeight.w600);
        expect(activeTitle.style?.color, palette.accentFill);
        final inactiveRow = find.byKey(const ValueKey('music-track-h1'));
        final inactiveTitle = tester.widget<Text>(
          find.descendant(of: inactiveRow, matching: find.text('第一首')),
        );
        expect(inactiveTitle.style?.fontWeight, FontWeight.w400);
        expect(inactiveTitle.style?.color, palette.ink);
        final activeIcon = tester.widget<Icon>(
          find.descendant(
            of: activeRow,
            matching: find.byIcon(LucideIcons.headphones),
          ),
        );
        expect(activeIcon.color, palette.accentFill);
        final inactiveIcon = tester.widget<Icon>(
          find.descendant(
            of: inactiveRow,
            matching: find.byIcon(LucideIcons.headphones),
          ),
        );
        expect(inactiveIcon.color, palette.muted);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        await tester.runAsync(() async {
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
        });
      }
    });

    testWidgets('playing row switches icon to waveform and back on pause', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('highlight-playing.mp3');
      final tracks = [
        trackFromMap(
          trackMap(
            id: 'p1',
            title: '正在播放',
            filePath: file.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        ),
      ];
      store = _FakeStore(tracks: tracks);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final eventBus = StreamController<dynamic>.broadcast(sync: true);
      final host = _NativeHost(eventBus);
      PlatformChannels.invoke = host.invoke;
      PlatformChannels.events = (name) =>
          name == _eventsChannel ? eventBus.stream : const Stream.empty();
      PlatformChannels.callbacks.clear();
      NativePlayer.clearRemoteCommandHandler();
      final player = MusicPlayer.forTesting();
      await tester.runAsync(() async {
        await player.playQueue(tracks, 0);
      });
      try {
        expect(player.playing, isTrue);
        await mountPage(tester, player: player);
        await tester.pumpAndSettle();

        final row = find.byKey(const ValueKey('music-track-p1'));
        expect(row, findsOneWidget);
        expect(rowSemantics(tester, 'p1').properties.selected, isTrue);
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.audio_lines),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.headphones),
          ),
          findsNothing,
        );

        // Pause: highlight stays on the row, icon switches back to headphones.
        await tester.runAsync(() async {
          await player.pause();
        });
        await tester.pumpAndSettle();
        expect(player.playing, isFalse);
        expect(rowSemantics(tester, 'p1').properties.selected, isTrue);
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.headphones),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.audio_lines),
          ),
          findsNothing,
        );
        final title = tester.widget<Text>(
          find.descendant(of: row, matching: find.text('正在播放')),
        );
        expect(title.style?.fontWeight, FontWeight.w600);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        await tester.runAsync(() async {
          try {
            await player.stop();
          } catch (_) {}
          NativePlayer.clearRemoteCommandHandler();
          PlatformChannels.invoke = null;
          PlatformChannels.events = null;
          PlatformChannels.callbacks.clear();
          if (!eventBus.isClosed) await eventBus.close();
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
        });
      }
    });
  });

  testWidgets('播放条标题区打开歌词面板、点击歌词跳转并可关闭', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('bar-lyrics.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'lyric1',
        title: '歌词曲',
        artist: '歌手',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    final lyricsStore = _FakeLyricsStore(
      documents: {'lyric1': LrcParser.parse('[00:01.00]第一句\n[00:05.00]第二句')},
    );
    store = _FakeStore(tracks: [track]);
    final player = MusicPlayer.forTesting();
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await tester.runAsync(() async {
      await box.putAll({
        'track:lyric1': track.toMap(),
        'state:playback': {
          'queueIds': ['lyric1'],
          'index': 0,
          'positionMs': 0,
        },
      });
    });
    try {
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: player,
            lyricsStore: lyricsStore,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.current?.id, 'lyric1');
      final openLyrics = find.byKey(const ValueKey('music-open-lyrics'));
      expect(openLyrics, findsOneWidget);
      expect(find.byTooltip('歌词'), findsOneWidget);

      // 原有播放条按钮保持存在。
      expect(find.byKey(const ValueKey('music-play-toggle')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-previous')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-next')), findsOneWidget);

      await tester.tap(openLyrics);
      await tester.pumpAndSettle();
      expect(find.byType(MusicLyricsSheet), findsOneWidget);
      expect(lyricsStore.loadCalls, contains('lyric1'));
      expect(find.byKey(const ValueKey('music-lyrics-line-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-lyrics-line-1')), findsOneWidget);
      expect(find.text('第一句'), findsOneWidget);
      expect(find.text('第二句'), findsOneWidget);

      // 点击歌词行调用 player.seek（无原生播放器时更新待播放位置）。
      await tester.tap(find.byKey(const ValueKey('music-lyrics-line-0')));
      await tester.pump();
      expect(player.position, const Duration(seconds: 1));

      // 关闭面板回到页面，播放条仍在。
      await tester.tap(find.byKey(const ValueKey('music-lyrics-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicLyricsSheet), findsNothing);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(find.byKey(const ValueKey('music-open-lyrics')), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
      await tester.runAsync(() async {
        final keys = box.keys.toList();
        if (keys.isNotEmpty) await box.deleteAll(keys);
      });
    }
  });

  testWidgets('播放条打开歌词面板后跨曲导入反馈在面板内可见', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('modal-feedback.mp3');
    final t1 = trackFromMap(
      trackMap(
        id: 'fb1',
        title: '当前曲',
        sourceName: '当前曲.mp3',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    final t2 = trackFromMap(
      trackMap(
        id: 'fb2',
        title: '第二首',
        sourceName: '第二首.mp3',
        filePath: file.path,
        addedAt: 2,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [t1, t2]);
    final lyricsStore = _FakeLyricsStore();
    final player = MusicPlayer.forTesting();
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await tester.runAsync(() async {
      await box.putAll({
        'track:fb1': t1.toMap(),
        'track:fb2': t2.toMap(),
        'state:playback': {
          'queueIds': ['fb1', 'fb2'],
          'index': 0,
          'positionMs': 0,
        },
      });
    });
    try {
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: player,
            lyricsStore: lyricsStore,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.current?.id, 'fb1');
      await tester.tap(find.byKey(const ValueKey('music-open-lyrics')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicLyricsSheet), findsOneWidget);
      expect(find.text('暂无歌词'), findsOneWidget);

      // 跨曲导入（第二首非当前曲目）：反馈必须在 modal 面板子树内可见，
      // 而不是被面板挡住的底层 Scaffold SnackBar。
      picker.lyricsPick = MusicLyricsPick(
        name: '第二首.lrc',
        bytes: Uint8List.fromList(utf8.encode('[00:00.00]跨曲歌词')),
      );
      await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
      await tester.pumpAndSettle();
      expect(lyricsStore.attached, hasLength(1));
      expect(lyricsStore.attached.single.trackId, 'fb2');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('music-lyrics-sheet')),
          matching: find.text('歌词已导入'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('music-lyrics-sheet')),
          matching: find.byKey(const ValueKey('music-lyrics-feedback')),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(find.text('跨曲歌词'), findsNothing);

      // 导入失败同样在面板内可见。
      picker.lyricsPickError = PlatformException(
        code: 'LYRICS_TOO_LARGE',
        message: 'too big',
      );
      await tester.tap(find.byKey(const ValueKey('music-lyrics-import')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('music-lyrics-sheet')),
          matching: find.text('导入歌词失败：歌词文件过大'),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
      await tester.runAsync(() async {
        final keys = box.keys.toList();
        if (keys.isNotEmpty) await box.deleteAll(keys);
      });
    }
  });

  testWidgets('桌面/iOS 导入音频后自动匹配同目录同名 .lrc 外挂歌词', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('fqapp-sidecar-'),
    );
    final root = Directory(p.join(temp!.path, 'library'));
    final srcDir = Directory(p.join(temp.path, 'src'))
      ..createSync(recursive: true);
    const lrcContent = '[00:01.00]同目录歌词\n[00:03.00]第二句';
    final srcMp3 = File(p.join(srcDir.path, 'sidecar_song.mp3'))
      ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
    File(p.join(srcDir.path, 'sidecar_song.lrc')).writeAsStringSync(lrcContent);
    final library = MusicLibraryStore(directoryResolver: () async => root);
    final lyricsStore = MusicLyricsStore(library: library);
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await tester.runAsync(() async {
      final keys = box.keys.toList();
      if (keys.isNotEmpty) await box.deleteAll(keys);
      await library.warmUp();
    });
    picker.outcome = MusicPickOutcome(
      files: [
        MusicPickedFile(
          token: '',
          name: 'sidecar_song.mp3',
          stagedPath: srcMp3.path,
          sizeBytes: 4,
        ),
      ],
    );
    try {
      await mountPage(
        tester,
        customStore: library,
        lyricsStore: lyricsStore,
        player: MusicPlayer.forTesting(),
      );
      await tester.tap(find.byKey(const ValueKey('music-import')));
      await pumpUntil(
        tester,
        () {
          final tracks = library.tracks();
          if (tracks.isEmpty) return false;
          final track = tracks.first;
          return track.sourceName == 'sidecar_song.mp3' &&
              track.lyricsPath.isNotEmpty &&
              picker.discarded.isNotEmpty &&
              find
                  .byKey(ValueKey('music-track-${track.id}'))
                  .evaluate()
                  .isNotEmpty;
        },
        attempts: 600,
        reason: 'import and sidecar lyrics attach should finish',
      );
      await tester.pumpAndSettle();

      final track = library.tracks().single;
      final expectedLyrics = p.join(
        root.path,
        'music',
        'lyrics',
        '${track.id}.lrc',
      );
      expect(track.lyricsPath, expectedLyrics);
      expect(File(expectedLyrics).existsSync(), isTrue);
      expect(File(expectedLyrics).readAsStringSync(), lrcContent);
      expect(File(track.filePath).existsSync(), isTrue);
      expect(find.byKey(ValueKey('music-track-${track.id}')), findsOneWidget);
      expect(find.textContaining('已导入 1 首'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
      // 共享 Hive box 的写队列由 fake-async 区发起的导入持有：清理操作在
      // fake 区发起并交替让出真实事件循环与 fake 微任务，避免互相等待。
      var cleaned = false;
      Object? cleanupError;
      unawaited(() async {
        try {
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
          lyricsStore.dispose();
          await deleteTempDir(temp);
        } catch (error) {
          cleanupError = error;
        }
        cleaned = true;
      }());
      for (var i = 0; i < 800 && !cleaned; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 2));
      }
      if (cleanupError != null) throw cleanupError!;
      expect(cleaned, isTrue, reason: 'sidecar test cleanup did not finish');
    }
  });
}
