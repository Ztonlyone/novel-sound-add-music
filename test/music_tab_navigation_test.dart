// Guards the fifth bottom-navigation destination (本地音乐 / 音乐) across the
// docks, the tablet rail, and the embedded vs pushed MusicLibraryPage contract.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/widgets/classic_shell_dock.dart';
import 'package:fqapp/widgets/minimal_shell_dock.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/tablet_layout.dart';
import 'package:fqapp/widgets/theme_package_dock.dart';
import 'package:fqapp/widgets/wenku/glass_dock.dart';
import 'package:fqapp/widgets/wenku/src/dock_layout.dart';

import 'support/temp_dir.dart';

const _emptyMessage = '曲库还是空的。导入本地音频文件后，就能在这里播放。';
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _fileSelectorChannel = MethodChannel('plugins.flutter.io/file_selector');

Widget _app({Widget? home, GlobalKey<NavigatorState>? navigatorKey}) =>
    MaterialApp(
      navigatorKey: navigatorKey,
      theme: AppTheme.createTheme(
        Brightness.light,
        style: AppThemeStyle.classic,
      ),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: home,
    );

ThemePackage _presentationPackage(ThemePresentation presentation) =>
    ThemePackage(
      id: 'custom.music-tab-dock-test',
      name: '音乐入口测试',
      baseStyle: AppThemeStyle.minimal,
      light: const ThemeColors(
        accent: Color(0xff356952),
        background: Color(0xffeef3ed),
        card: Color(0xfffafcf8),
        text: Color(0xff20372b),
        muted: Color(0xff526a5b),
      ),
      dark: const ThemeColors(
        accent: Color(0xff93c9aa),
        background: Color(0xff14231b),
        card: Color(0xff213329),
        text: Color(0xffe6f0e8),
        muted: Color(0xffa2bbaa),
      ),
      radius: 14,
      extensions: {'presentation': presentation.toJson()},
    );

Widget _dockApp({
  required AppThemeStyle style,
  ThemePackage? package,
  required bool showDrama,
  required ValueChanged<int> onSelected,
}) => MaterialApp(
  theme: AppTheme.createTheme(Brightness.light, style: style, package: package),
  home: Scaffold(
    body: const SizedBox.expand(),
    bottomNavigationBar: ShellDock(
      selectedIndex: 0,
      onSelected: onSelected,
      showDrama: showDrama,
      overVideo: false,
      staticMaterial: true,
    ),
  ),
);

void _expectMusicDestination({required bool showDrama}) {
  for (final label in ['首页', '书架', '音乐', '我的']) {
    expect(find.text(label), findsOneWidget, reason: label);
  }
  if (showDrama) {
    expect(find.text('短剧'), findsOneWidget);
  } else {
    expect(find.text('短剧'), findsNothing);
  }
}

/// Left-to-right slot order: 首页 / 短剧? / 书架 / 音乐 / 我的.
void _expectDockOrder(WidgetTester tester, {required bool showDrama}) {
  double dx(String label) => tester.getCenter(find.text(label)).dx;
  if (showDrama) {
    expect(dx('首页'), lessThan(dx('短剧')));
    expect(dx('短剧'), lessThan(dx('书架')));
  } else {
    expect(dx('首页'), lessThan(dx('书架')));
  }
  expect(dx('书架'), lessThan(dx('音乐')));
  expect(dx('音乐'), lessThan(dx('我的')));
}

/// Top-to-bottom rail order: 首页 / 短剧? / 书架 / 音乐 / 我的.
void _expectRailOrder(WidgetTester tester, {required bool showDrama}) {
  double dy(String label) => tester.getCenter(find.text(label)).dy;
  if (showDrama) {
    expect(dy('首页'), lessThan(dy('短剧')));
    expect(dy('短剧'), lessThan(dy('书架')));
  } else {
    expect(dy('首页'), lessThan(dy('书架')));
  }
  expect(dy('书架'), lessThan(dy('音乐')));
  expect(dy('音乐'), lessThan(dy('我的')));
}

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

  group('ShellDock 音乐 destination', () {
    for (final showDrama in [true, false]) {
      for (final style in [
        AppThemeStyle.classic,
        AppThemeStyle.minimal,
        AppThemeStyle.archive,
      ]) {
        testWidgets('${style.name} dock exposes 音乐 and selects logical 3 '
            '(showDrama=$showDrama)', (tester) async {
          final selections = <int>[];
          await tester.pumpWidget(
            _dockApp(
              style: style,
              showDrama: showDrama,
              onSelected: selections.add,
            ),
          );
          await tester.pumpAndSettle();

          switch (style) {
            case AppThemeStyle.classic:
              expect(find.byType(ClassicShellDock), findsOneWidget);
            case AppThemeStyle.minimal:
              expect(find.byType(MinimalShellDock), findsOneWidget);
            case AppThemeStyle.archive:
              expect(find.byType(GlassDock), findsOneWidget);
            case AppThemeStyle.study:
              fail('unhandled style');
          }
          _expectMusicDestination(showDrama: showDrama);
          _expectDockOrder(tester, showDrama: showDrama);
          await tester.tap(find.text('音乐'));
          await tester.pumpAndSettle();
          expect(selections, [3]);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('theme package dock exposes 音乐 and selects logical 3 '
          '(showDrama=$showDrama)', (tester) async {
        final selections = <int>[];
        final package = _presentationPackage(
          const ThemePresentation(
            dock: ThemeDockSpec(floating: false, bottomInset: 0),
          ),
        );
        await tester.pumpWidget(
          _dockApp(
            style: AppThemeStyle.minimal,
            package: package,
            showDrama: showDrama,
            onSelected: selections.add,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ThemePackageDock), findsOneWidget);
        _expectMusicDestination(showDrama: showDrama);
        _expectDockOrder(tester, showDrama: showDrama);
        await tester.tap(find.text('音乐'));
        await tester.pumpAndSettle();
        expect(selections, [3]);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('classic dock highlights 音乐 between 书架 and 我的 at index 3', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 900),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: ClassicShellDock(
              selectedIndex: 3,
              onSelected: (_) {},
              overVideo: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('音乐'), findsOneWidget);
    final dock = tester.getRect(
      find.byKey(const ValueKey('classic-dock-surface')),
    );
    final selection = tester.getRect(
      find.byKey(const ValueKey('classic-dock-selection')),
    );
    final shelf = tester.getRect(find.text('书架'));
    final music = tester.getRect(find.text('音乐'));
    final mine = tester.getRect(find.text('我的'));
    expect(shelf.center.dx, lessThan(music.center.dx));
    expect(music.center.dx, lessThan(mine.center.dx));
    expect(selection.center.dx, moreOrLessEquals(music.center.dx, epsilon: 1));
    expect(selection.right, lessThanOrEqualTo(dock.right - 4 + 0.01));
    expect(selection.left, greaterThan(dock.left + 4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('classic dock highlights the last slot 我的 when index is 4', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 900),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: ClassicShellDock(
              selectedIndex: 4,
              onSelected: (_) {},
              overVideo: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dock = tester.getRect(
      find.byKey(const ValueKey('classic-dock-surface')),
    );
    final selection = tester.getRect(
      find.byKey(const ValueKey('classic-dock-selection')),
    );
    final mine = tester.getRect(find.text('我的'));
    expect(selection.center.dx, moreOrLessEquals(mine.center.dx, epsilon: 1));
    expect(selection.right, moreOrLessEquals(dock.right - 4, epsilon: 0.01));
    expect(selection.left, greaterThan(dock.left + 4));
    expect(tester.takeException(), isNull);
  });

  group('TabletNavigation 音乐 destination', () {
    Widget rail({
      required bool showDrama,
      required ValueChanged<int> onSelected,
    }) => _app(
      home: Scaffold(
        body: Row(
          children: [
            TabletNavigation(
              selected: 0,
              onSelected: onSelected,
              showDrama: showDrama,
            ),
            const Expanded(child: SizedBox.expand()),
          ],
        ),
      ),
    );

    testWidgets('showDrama true exposes five destinations and selects 3', (
      tester,
    ) async {
      final selections = <int>[];
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        rail(showDrama: true, onSelected: selections.add),
      );
      await tester.pumpAndSettle();

      for (final label in ['首页', '短剧', '书架', '音乐', '我的']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      _expectRailOrder(tester, showDrama: true);
      await tester.tap(find.text('音乐'));
      await tester.pumpAndSettle();
      expect(selections, [3]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('showDrama false omits 短剧 and keeps logical indexes', (
      tester,
    ) async {
      final selections = <int>[];
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        rail(showDrama: false, onSelected: selections.add),
      );
      await tester.pumpAndSettle();

      for (final label in ['首页', '书架', '音乐', '我的']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('短剧'), findsNothing);
      _expectRailOrder(tester, showDrama: false);
      await tester.tap(find.text('音乐'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      expect(selections, [3, 4]);
      expect(tester.takeException(), isNull);
    });
  });

  group('MusicLibraryPage embeddedInShell', () {
    late Directory hiveDir;
    late Directory supportDir;
    late Box<dynamic> box;
    late TestDefaultBinaryMessenger messenger;

    setUpAll(() async {
      hiveDir = await Directory.systemTemp.createTemp('fqapp-music-tab-');
      supportDir = await Directory.systemTemp.createTemp(
        'fqapp-music-tab-support-',
      );
      messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_pathProviderChannel, (call) async {
        return switch (call.method) {
          'getApplicationSupportDirectory' ||
          'getApplicationDocumentsDirectory' ||
          'getTemporaryDirectory' => supportDir.path,
          _ => null,
        };
      });
      Hive.init(hiveDir.path);
      await MusicLibraryStore.instance.warmUp();
      box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    });

    tearDownAll(() async {
      messenger.setMockMethodCallHandler(_pathProviderChannel, null);
      messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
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
      final keys = box.keys.toList();
      if (keys.isNotEmpty) await box.deleteAll(keys);
    });

    tearDown(() async {
      messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
    });

    testWidgets('embedded page hides back button and clears the dock area', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // 模拟 RootShell 的 extendBody 壳层：dock 占位 90dp 会进入 body 的
      // MediaQuery.padding.bottom，页面用它加 8dp 作为收尾留白，且内部
      // SafeArea 不应再次消费该底部 inset。
      await tester.pumpWidget(
        _app(
          home: Scaffold(
            extendBody: true,
            bottomNavigationBar: const SizedBox(height: 90),
            body: const MusicLibraryPage(embeddedInShell: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      final clearance = find.byKey(const ValueKey('music-dock-clearance'));
      expect(clearance, findsOneWidget);
      expect(tester.getSize(clearance).height, 90.0);
      final message = find.text(_emptyMessage);
      expect(message, findsOneWidget);
      final notice = tester.getRect(
        find.ancestor(of: message, matching: find.byType(Center)).first,
      );
      final gap = 800 - notice.bottom;
      expect(gap, greaterThanOrEqualTo(DockLayout.height));
      expect(notice.bottom, lessThanOrEqualTo(800 - 90));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('pushed route keeps back button and no bottom clearance', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _app(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const MusicLibraryPage()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(find.byType(BackButton), findsOneWidget);
      expect(find.byKey(const ValueKey('music-dock-clearance')), findsNothing);
      final message = find.text(_emptyMessage);
      expect(message, findsOneWidget);
      final notice = tester.getRect(
        find.ancestor(of: message, matching: find.byType(Center)).first,
      );
      final gap = 800 - notice.bottom;
      expect(gap, lessThan(1));
      expect(gap, lessThan(DockLayout.height));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
