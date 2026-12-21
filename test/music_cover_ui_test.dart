import 'dart:convert';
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
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/widgets/home/home_design.dart';

/// 合法的 1x1 透明 PNG，供 Image.file 解码封面文件。
final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

const _coveredId = 'music_cover_ok';
const _plainId = 'music_cover_none';
const _missingId = 'music_cover_missing';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempDirectory;
  String? coverPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;

    tempDirectory = await Directory.systemTemp.createTemp('fqapp-music-cover-');
    Hive.init(tempDirectory!.path);
    await MusicLibraryStore.instance.warmUp();
    coverPath = await _seedTracks(tempDirectory!);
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

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(
          Brightness.light,
          style: AppThemeStyle.values.first,
        ),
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
    // 让 FileImage 的真实文件 IO / 解码有机会完成。
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('rows show cover thumbnail only when coverPath resolves', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpPage(tester);

      final coveredRow = find.byKey(const ValueKey('music-track-$_coveredId'));
      expect(coveredRow, findsOneWidget);
      final coveredImages = find.descendant(
        of: coveredRow,
        matching: find.byType(Image),
      );
      expect(coveredImages, findsOneWidget);
      final coveredImage = tester.widget<Image>(coveredImages);
      // cacheWidth 会让 Image.file 把 FileImage 包进 ResizeImage。
      final provider = coveredImage.image;
      final fileProvider = provider is ResizeImage
          ? provider.imageProvider
          : provider;
      expect(fileProvider, isA<FileImage>());
      expect((fileProvider as FileImage).file.path, coverPath);
      if (provider is ResizeImage) expect(provider.width, 96);
      expect(coveredImage.fit, BoxFit.cover);
      expect(coveredImage.width, 44);
      expect(coveredImage.height, 44);

      final plainRow = find.byKey(const ValueKey('music-track-$_plainId'));
      expect(plainRow, findsOneWidget);
      expect(
        find.descendant(of: plainRow, matching: find.byType(Image)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: plainRow,
          matching: find.byIcon(LucideIcons.headphones),
        ),
        findsOneWidget,
      );

      // 缺失文件：errorBuilder 回退为原有图标，且不抛出异常。
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      final missingRow = find.byKey(const ValueKey('music-track-$_missingId'));
      expect(missingRow, findsOneWidget);
      expect(
        find.descendant(
          of: missingRow,
          matching: find.byIcon(LucideIcons.headphones),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('wide Windows layout keeps cover rows without overflow', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpPage(tester);

      final coveredRow = find.byKey(const ValueKey('music-track-$_coveredId'));
      expect(
        find.descendant(of: coveredRow, matching: find.byType(Image)),
        findsOneWidget,
      );
      final context = tester.element(find.byType(MusicLibraryPage));
      final palette = HomePalette.of(context);
      final plainRow = find.byKey(const ValueKey('music-track-$_plainId'));
      final icon = tester.widget<Icon>(
        find.descendant(
          of: plainRow,
          matching: find.byIcon(LucideIcons.headphones),
        ),
      );
      expect(icon.color, palette.muted);
      expect(
        find.byKey(const ValueKey('music-delete-$_coveredId')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-delete-$_plainId')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

Future<String> _seedTracks(Directory root) async {
  final musicDirectory = Directory(p.join(root.path, 'music'))
    ..createSync(recursive: true);
  final coversDirectory = Directory(p.join(musicDirectory.path, 'covers'))
    ..createSync(recursive: true);
  final cover = File(p.join(coversDirectory.path, 'cover_ok.png'))
    ..writeAsBytesSync(_pngBytes);
  final missingCover = p.join(coversDirectory.path, 'does_not_exist.png');
  final exists = File(missingCover).existsSync();
  expect(exists, isFalse, reason: '缺失封面测试文件不应存在');

  final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
  File trackFile(String id) =>
      File(p.join(musicDirectory.path, '$id.mp3'))
        ..writeAsBytesSync(const [0, 1, 2, 3]);

  await box.putAll(<String, dynamic>{
    'track:$_coveredId': <String, dynamic>{
      'id': _coveredId,
      'title': 'Covered Song',
      'artist': 'Artist',
      'album': 'Album',
      'filePath': trackFile(_coveredId).path,
      'sourceName': '$_coveredId.mp3',
      'sizeBytes': 4,
      'addedAt': 100,
      'durationMs': 120000,
      'coverPath': cover.path,
    },
    'track:$_plainId': <String, dynamic>{
      'id': _plainId,
      'title': 'Plain Song',
      'artist': '',
      'album': '',
      'filePath': trackFile(_plainId).path,
      'sourceName': '$_plainId.mp3',
      'sizeBytes': 4,
      'addedAt': 200,
      'durationMs': 0,
      'coverPath': '',
    },
    'track:$_missingId': <String, dynamic>{
      'id': _missingId,
      'title': 'Missing Cover Song',
      'artist': 'Ghost',
      'album': '',
      'filePath': trackFile(_missingId).path,
      'sourceName': '$_missingId.mp3',
      'sizeBytes': 4,
      'addedAt': 300,
      'durationMs': 60000,
      'coverPath': missingCover,
    },
  });
  return cover.path;
}
