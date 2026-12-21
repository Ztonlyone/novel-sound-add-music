import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';

import 'support/temp_dir.dart';

const _emptyMessage = '曲库还是空的。导入本地音频文件后，就能在这里播放。';
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _fileSelectorChannel = MethodChannel('plugins.flutter.io/file_selector');

Widget _app(Widget home) => MaterialApp(
  theme: AppTheme.createTheme(Brightness.light, style: AppThemeStyle.classic),
  themeAnimationDuration: Duration.zero,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: home,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late Directory supportDir;
  late Box<dynamic> box;
  late TestDefaultBinaryMessenger messenger;

  setUpAll(() async {
    hiveDir = await Directory.systemTemp.createTemp('fqapp-music-page-');
    supportDir = await Directory.systemTemp.createTemp(
      'fqapp-music-page-support-',
    );
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // MusicLibraryStore copies imported files into
    // <application support>/music; keep that directory alive for the whole
    // file because the singleton caches its resolved directory.
    messenger.setMockMethodCallHandler(_pathProviderChannel, (call) async {
      return switch (call.method) {
        'getApplicationSupportDirectory' ||
        'getApplicationDocumentsDirectory' ||
        'getTemporaryDirectory' => supportDir.path,
        _ => null,
      };
    });
    Hive.init(hiveDir.path);
    // Open the singleton's box outside the widget test's fake-async zone so
    // the page's initState warmUp() completes without real I/O.
    await MusicLibraryStore.instance.warmUp();
    box = Hive.box<dynamic>(MusicLibraryStore.boxName);
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
    // Hive's box change stream may still hold a listener scheduled in the
    // last widget test's fake zone; do not let close() block the test run.
    try {
      await Hive.close().timeout(
        const Duration(seconds: 2),
        onTimeout: () => <void>[],
      );
    } catch (_) {}
    await deleteTempDir(hiveDir);
    await deleteTempDir(supportDir);
  });

  setUp(() async {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    // Reuse one open Hive box for the whole file, clearing records between
    // tests in the real zone. Tests must not trigger Hive writes from the
    // widget test's fake-async zone: an unresolved write future there leaves
    // Hive's write lock held and stalls the next test's setUp / Hive.close().
    final keys = box.keys.toList();
    if (keys.isNotEmpty) await box.deleteAll(keys);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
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

  File audioFile(String name, {List<int> bytes = const [1, 2, 3, 4]}) {
    final dir = Directory(p.join(hiveDir.path, 'media'))
      ..createSync(recursive: true);
    final file = File(p.join(dir.path, name));
    file.writeAsBytesSync(bytes, flush: true);
    return file;
  }

  Future<void> seedTracks(
    WidgetTester tester,
    List<Map<String, dynamic>> tracks,
  ) async {
    await tester.runAsync(() async {
      for (final track in tracks) {
        await box.put('track:${track['id']}', track);
      }
    });
  }

  Future<void> mountPage(WidgetTester tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(_app(const MusicLibraryPage()));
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
    await seedTracks(tester, [
      trackMap(
        id: 't1',
        title: '夜曲',
        artist: '周杰伦',
        album: '十一月的萧邦',
        filePath: first.path,
        addedAt: 1,
        durationMs: 65000,
      ),
      trackMap(
        id: 't2',
        title: '无标签纯音乐',
        filePath: second.path,
        addedAt: 2,
        durationMs: 0,
      ),
      trackMap(
        id: 't3',
        title: '只有歌手',
        artist: '久石让',
        filePath: third.path,
        addedAt: 3,
        durationMs: 5000,
      ),
    ]);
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
    await seedTracks(tester, [
      trackMap(
        id: 'long',
        title: longTitle,
        artist: longArtist,
        album: longAlbum,
        filePath: file.path,
        addedAt: 1,
        durationMs: 360000000,
      ),
    ]);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final configurations = <(TargetPlatform, Size)>[
      (TargetPlatform.android, const Size(390, 844)),
      (TargetPlatform.windows, const Size(1280, 800)),
    ];
    for (final (platform, size) in configurations) {
      debugDefaultTargetPlatformOverride = platform;
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(_app(const MusicLibraryPage()));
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
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
      calls.add(call);
      return <String>[];
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_fileSelectorChannel, null),
    );
    await mountPage(tester);
    final changesBefore = MusicLibraryStore.instance.changes.value;

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await pumpUntil(tester, () => calls.isNotEmpty);
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    expect(calls.single.method, 'openFile');
    final args = calls.single.arguments as Map;
    expect(args['multiple'], isTrue);
    expect(args['confirmButtonText'], '导入');
    final groups = args['acceptedTypeGroups'] as List;
    expect(groups, hasLength(1));
    final group = groups.single as Map;
    expect(group['label'], '音频');
    expect(
      group['extensions'],
      containsAll(<String>['mp3', 'flac', 'm4a', 'wav']),
    );
    expect(group['mimeTypes'], contains('audio/*'));
    expect(group['uniformTypeIdentifiers'], contains('public.audio'));

    expect(MusicLibraryStore.instance.tracks(), isEmpty);
    expect(MusicLibraryStore.instance.changes.value, changesBefore);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // 空状态里的「导入音频」按钮也走同一套选择流程。
    await tester.tap(find.widgetWithText(FilledButton, '导入音频'));
    await pumpUntil(tester, () => calls.length == 2);
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.method), everyElement('openFile'));
    expect(MusicLibraryStore.instance.tracks(), isEmpty);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('重复导入已存在的同文件提示没有新增音频', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final mediaDir = Directory(p.join(hiveDir.path, 'media'))
      ..createSync(recursive: true);
    final source = File(p.join(mediaDir.path, '01 夜曲.mp3'));
    source.writeAsBytesSync(const [1, 2, 3], flush: true);
    final existing = audioFile('existing.mp3');
    await seedTracks(tester, [
      trackMap(
        id: 'existing',
        title: '已存在',
        filePath: existing.path,
        sourceName: '01 夜曲.mp3',
        sizeBytes: 3,
        addedAt: 1,
        durationMs: 3000,
      ),
    ]);
    messenger.setMockMethodCallHandler(
      _fileSelectorChannel,
      (call) async => <String>[source.path],
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(_fileSelectorChannel, null),
    );
    await mountPage(tester);
    final store = MusicLibraryStore.instance;
    final changesBefore = store.changes.value;

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await pumpUntil(
      tester,
      () =>
          find.text('没有新增音频').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('music-import')).evaluate().isNotEmpty,
      reason: '重复文件应被跳过并提示没有新增音频',
    );
    await tester.pumpAndSettle();

    expect(find.text('没有新增音频'), findsOneWidget);
    expect(store.tracks(), hasLength(1));
    expect(store.trackById('existing'), isNotNull);
    expect(store.changes.value, changesBefore);
    expect(find.text('已存在'), findsOneWidget);
    expect(find.text('00:03'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-track-existing')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('文件选择器失败时提示无法打开文件选择器', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
      throw PlatformException(code: 'picker_unavailable');
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(_fileSelectorChannel, null),
    );
    await mountPage(tester);
    final changesBefore = MusicLibraryStore.instance.changes.value;

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await pumpUntil(
      tester,
      () => find.text('无法打开文件选择器').evaluate().isNotEmpty,
      reason: '选择器异常应被捕获并提示',
    );
    await tester.pumpAndSettle();

    expect(find.text('无法打开文件选择器'), findsOneWidget);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(MusicLibraryStore.instance.tracks(), isEmpty);
    expect(MusicLibraryStore.instance.changes.value, changesBefore);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });
}
