import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/app_locale_service.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/drama_feature_preferences.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/widgets/mine/classic_mine_entries.dart';
import 'package:fqapp/widgets/mine/mine_entries.dart';
import 'package:fqapp/widgets/settings/settings_home_list.dart';

import 'support/app_ui_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDirectory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.light;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;

    // Warm the singleton store up outside the fake-async widget clock so
    // MusicLibraryPage's initState reload resolves without real I/O stalls.
    hiveDirectory = await Directory.systemTemp.createTemp('fqapp-music-entry-');
    Hive.init(hiveDirectory.path);
    await MusicLibraryStore.instance.warmUp();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    AppLocaleService.instance.resetForTest();
    DramaFeaturePreferences.instance.enabled.value = true;
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    themeModeNotifier.value = ThemeMode.system;
    AppThemeStyleStore.instance.value = AppThemeStyle.classic;

    await Hive.close();
    try {
      await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
    } catch (_) {}
    try {
      await hiveDirectory.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets('classic mine entries opens local music', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        const Scaffold(
          body: SingleChildScrollView(child: ClassicMineEntries()),
        ),
        style: AppThemeStyle.classic,
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.text('本地音乐');
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('archive mine entries opens local music', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        Scaffold(body: ListView(children: const [MineEntries()])),
        style: AppThemeStyle.archive,
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('mine-music'));
    expect(entry, findsOneWidget);
    expect(
      find.descendant(of: entry, matching: find.text('本地音乐')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: entry, matching: find.text('导入本地音频并播放')),
      findsOneWidget,
    );
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('settings local music category opens local music', (
    tester,
  ) async {
    // Pin the mobile layout on every host so the category list is built by
    // SettingsHomeList instead of the Windows two-pane body.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final store = AppThemeStyleStore()..value = AppThemeStyle.classic;
    addTearDown(store.dispose);

    await tester.pumpWidget(
      AppUiHost(
        store: store,
        home: Theme(
          data: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          child: Localizations(
            locale: const Locale('zh', 'CN'),
            delegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            child: const SettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('settings-entry-本地音乐'));
    expect(row, findsOneWidget);
    final categoryRow = tester.widget<SettingsCategoryRow>(row);
    expect(categoryRow.category.id, 'music');
    expect(categoryRow.category.title, '本地音乐');
    expect(
      find.descendant(of: row, matching: find.text('本地音乐')),
      findsOneWidget,
    );

    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.byType(MusicLibraryPage), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Widget _app(Widget home, {AppThemeStyle style = AppThemeStyle.classic}) =>
    MaterialApp(
      theme: AppTheme.createTheme(Brightness.light, style: style),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: home,
    );
