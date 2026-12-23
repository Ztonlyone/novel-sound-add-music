import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/widgets/home/home_design.dart';

/// 本地音乐页只读 [HomePalette]，因此四套主题风格、浅 / 深色与墨水屏都应
/// 跟随主题画布、正文、次级文字与分隔线颜色，并且窄屏 / Windows 宽屏都不溢出。
/// 断言只依赖曲目数据、结构 key、widget 类型与调色板取值，不依赖会被本地化的文案。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempDirectory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;

    tempDirectory = await Directory.systemTemp.createTemp('fqapp-music-theme-');
    Hive.init(tempDirectory!.path);
    await MusicLibraryStore.instance.warmUp();
    await _seedTracks(tempDirectory!);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    AppLocaleService.instance.resetForTest();
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;

    await Hive.close();
    try {
      await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
    } catch (_) {}
    try {
      await tempDirectory?.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    required AppThemeStyle style,
    required Brightness brightness,
    bool eink = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(brightness, style: style, einkMode: eink),
        themeAnimationDuration: Duration.zero,
        locale: const Locale('zh', 'CN'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child ?? const SizedBox.shrink(),
        ),
        home: const MusicLibraryPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectPalette(
    WidgetTester tester, {
    required AppThemeStyle style,
    required Brightness brightness,
    bool eink = false,
  }) {
    final context = tester.element(find.byType(MusicLibraryPage));
    final palette = HomePalette.of(context);
    expect(palette.style, style);
    expect(palette.eink, eink);
    expect(palette.dark, !eink && brightness == Brightness.dark);
    expect(palette.canvas, Theme.of(context).scaffoldBackgroundColor);
    expect(AppStyleTokens.of(context).style, style);
  }

  void expectTrackList(WidgetTester tester) {
    final context = tester.element(find.byType(MusicLibraryPage));
    final palette = HomePalette.of(context);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, palette.canvas);
    final appBar = tester.widget<AppBar>(find.byType(AppBar).first);
    expect(appBar.backgroundColor, palette.canvas);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(CustomScrollView), findsOneWidget);

    for (final spec in _trackSpecs) {
      final row = find.byKey(ValueKey('music-track-${spec.id}'));
      expect(row, findsOneWidget, reason: spec.title);
      expect(
        find.descendant(of: row, matching: find.text(spec.title)),
        findsOneWidget,
        reason: spec.title,
      );
      if (spec.subtitle.isNotEmpty) {
        expect(
          find.descendant(of: row, matching: find.text(spec.subtitle)),
          findsOneWidget,
          reason: spec.title,
        );
      }

      // Every text in the row follows the palette: title uses ink, subtitle
      // and duration use muted.
      final texts = tester
          .widgetList<Text>(
            find.descendant(of: row, matching: find.byType(Text)),
          )
          .toList();
      expect(texts, isNotEmpty, reason: spec.title);
      for (final text in texts) {
        expect(
          text.style?.color,
          text.data == spec.title ? palette.ink : palette.muted,
          reason: '${spec.title}: ${text.data}',
        );
      }

      // Leading headphones glyph and delete affordance both use muted.
      final icons = tester
          .widgetList<Icon>(
            find.descendant(of: row, matching: find.byType(Icon)),
          )
          .toList();
      expect(icons, isNotEmpty, reason: spec.title);
      expect(
        icons.every((icon) => icon.color == palette.muted),
        isTrue,
        reason: spec.title,
      );

      final delete = find.byKey(ValueKey('music-delete-${spec.id}'));
      expect(delete, findsOneWidget, reason: spec.title);
    }

    final dividers = tester.widgetList<Divider>(find.byType(Divider)).toList();
    expect(dividers, hasLength(_trackSpecs.length - 1));
    expect(dividers.every((divider) => divider.color == palette.line), isTrue);
  }

  testWidgets('mobile 390x844 renders four theme styles in light and dark', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      for (final style in AppThemeStyle.values) {
        for (final brightness in Brightness.values) {
          await pumpPage(tester, style: style, brightness: brightness);
          expectPalette(tester, style: style, brightness: brightness);
          expectTrackList(tester);
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Windows 1280x800 renders four theme styles without overflow', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final style in AppThemeStyle.values) {
        for (final brightness in Brightness.values) {
          await pumpPage(tester, style: style, brightness: brightness);
          expectPalette(tester, style: style, brightness: brightness);
          expectTrackList(tester);
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('eink mode keeps the page black on white across styles', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    einkModeNotifier.value = true;
    try {
      for (final style in AppThemeStyle.values) {
        for (final brightness in Brightness.values) {
          await pumpPage(
            tester,
            style: style,
            brightness: brightness,
            eink: true,
          );
          final context = tester.element(find.byType(MusicLibraryPage));
          final palette = HomePalette.of(context);
          expectPalette(
            tester,
            style: style,
            brightness: brightness,
            eink: true,
          );
          // 墨水屏恒为白底纯黑，即使主题请求深色也不会反色。
          expect(palette.canvas, Colors.white);
          expect(palette.surface, Colors.white);
          expect(palette.ink, Colors.black);
          expect(palette.muted, Colors.black);
          expect(palette.line, Colors.black);
          expect(Theme.of(context).colorScheme.primary, Colors.black);
          expectTrackList(tester);
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      einkModeNotifier.value = false;
    }
  });

  testWidgets('empty library notice renders in every theme style', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 清除曲目是真实的 Hive I/O，必须放到 fake-async 之外的 runAsync 中。
    await tester.runAsync(() async {
      await Hive.box<dynamic>(MusicLibraryStore.boxName).clear();
    });
    for (final style in AppThemeStyle.values) {
      for (final brightness in Brightness.values) {
        await pumpPage(tester, style: style, brightness: brightness);
        expectPalette(tester, style: style, brightness: brightness);
        final context = tester.element(find.byType(MusicLibraryPage));
        final palette = HomePalette.of(context);

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.backgroundColor, palette.canvas);
        final appBar = tester.widget<AppBar>(find.byType(AppBar).first);
        expect(appBar.backgroundColor, palette.canvas);
        expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
        expect(find.byType(ListView), findsNothing);
        expect(find.byType(CustomScrollView), findsNothing);

        final noticeIcon = find.byIcon(LucideIcons.audio_lines);
        expect(noticeIcon, findsOneWidget);
        expect(tester.widget<Icon>(noticeIcon).color, palette.muted);
        final mutedTexts = find.byWidgetPredicate(
          (widget) => widget is Text && widget.style?.color == palette.muted,
        );
        expect(mutedTexts, findsWidgets);
        expect(find.byType(FilledButton), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _TrackSpec {
  const _TrackSpec({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.addedAt,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int addedAt;

  String get subtitle =>
      [artist, album].where((value) => value.trim().isNotEmpty).join(' · ');
}

const _trackSpecs = <_TrackSpec>[
  _TrackSpec(
    id: 'music_theme_a',
    title: 'Alpha Song',
    artist: 'Artist One',
    album: 'Album One',
    durationMs: 185000,
    addedAt: 100,
  ),
  _TrackSpec(
    id: 'music_theme_b',
    title: 'Beta Song',
    artist: '',
    album: '',
    durationMs: 0,
    addedAt: 200,
  ),
  _TrackSpec(
    id: 'music_theme_c',
    title: 'Gamma Song',
    artist: 'Artist Three',
    album: '',
    durationMs: 61000,
    addedAt: 300,
  ),
];

Future<void> _seedTracks(Directory root) async {
  final musicDirectory = Directory(p.join(root.path, 'music'))
    ..createSync(recursive: true);
  final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
  final entries = <String, dynamic>{};
  for (final spec in _trackSpecs) {
    final file = File(p.join(musicDirectory.path, '${spec.id}.mp3'))
      ..writeAsBytesSync(const [0, 1, 2, 3]);
    entries['track:${spec.id}'] = <String, dynamic>{
      'id': spec.id,
      'title': spec.title,
      'artist': spec.artist,
      'album': spec.album,
      'filePath': file.path,
      'sourceName': '${spec.id}.mp3',
      'sizeBytes': 4,
      'addedAt': spec.addedAt,
      'durationMs': spec.durationMs,
    };
  }
  await box.putAll(entries);
}
