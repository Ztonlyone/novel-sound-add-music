import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Typed localization resources synchronized with `lib/l10n/app_zh.arb`,
/// `lib/l10n/app_zh_TW.arb`, and `lib/l10n/app_en.arb`.
///
/// Every lookup guarantees a human-readable string (falling back to Simplified
/// Chinese rather than ever displaying a raw key).
@immutable
class AppLocalizations {
  const AppLocalizations(this.locale, this._messages);

  final Locale locale;
  final Map<String, String> _messages;

  static const Locale traditionalChineseLocale = Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hant',
    countryCode: 'TW',
  );

  static const List<Locale> supportedLocales = <Locale>[
    Locale('zh', 'CN'),
    traditionalChineseLocale,
    Locale('en', 'US'),
  ];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static const AppLocalizations zh = AppLocalizations(
    Locale('zh', 'CN'),
    _zhMessages,
  );
  static const AppLocalizations zhHant = AppLocalizations(
    traditionalChineseLocale,
    _zhHantMessages,
  );
  static const AppLocalizations en = AppLocalizations(
    Locale('en', 'US'),
    _enMessages,
  );

  static bool isTraditionalChineseLocale(Locale? locale) {
    if (locale == null || locale.languageCode.toLowerCase() != 'zh') {
      return false;
    }
    if (locale.scriptCode?.toLowerCase() == 'hant') return true;
    const traditionalCountries = <String>{'TW', 'HK', 'MO'};
    return traditionalCountries.contains(locale.countryCode?.toUpperCase());
  }

  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ?? zh;

  static AppLocalizations forLocale(Locale locale) {
    if (locale.languageCode.toLowerCase() == 'en') return en;
    if (isTraditionalChineseLocale(locale)) return zhHant;
    return zh;
  }

  String lookup(String key) {
    final direct = _messages[key];
    if (direct != null && direct.trim().isNotEmpty) return direct;
    final fallback = _zhMessages[key];
    if (fallback != null && fallback.trim().isNotEmpty) return fallback;
    throw StateError('Unknown localization key: $key');
  }

  String _formatMessage(String key, Map<String, String> args) {
    var message = lookup(key);
    for (final entry in args.entries) {
      message = message.replaceAll('{${entry.key}}', entry.value);
    }
    return message;
  }

  @visibleForTesting
  static Set<String> get messageKeys => _zhMessages.keys.toSet();

  @visibleForTesting
  static Map<String, String> messagesForLocale(String languageCode) {
    final normalized = languageCode.toLowerCase();
    if (normalized == 'en') return _enMessages;
    if (normalized == 'zh_tw' ||
        normalized == 'zh-tw' ||
        normalized == 'zh_hant') {
      return _zhHantMessages;
    }
    return _zhMessages;
  }

  String get appTitle => lookup('appTitle');
  String get navHome => lookup('navHome');
  String get navDrama => lookup('navDrama');
  String get navBookshelf => lookup('navBookshelf');
  String get navMine => lookup('navMine');
  String get navMusic => lookup('navMusic');
  String get settingsTitle => lookup('settingsTitle');
  String get settingsAppearanceTitle => lookup('settingsAppearanceTitle');
  String get settingsAppearanceSubtitle => lookup('settingsAppearanceSubtitle');
  String get settingsReadingTitle => lookup('settingsReadingTitle');
  String get settingsListeningTitle => lookup('settingsListeningTitle');
  String get settingsDramaTitle => lookup('settingsDramaTitle');
  String get settingsFeaturesTitle => lookup('settingsFeaturesTitle');
  String get settingsDataSyncTitle => lookup('settingsDataSyncTitle');
  String get settingsExtensionsTitle => lookup('settingsExtensionsTitle');
  String get settingsNetworkTitle => lookup('settingsNetworkTitle');
  String get settingsMusicTitle => lookup('settingsMusicTitle');
  String get settingsAboutTitle => lookup('settingsAboutTitle');
  String get settingsGroupPreferences => lookup('settingsGroupPreferences');
  String get settingsGroupDataAndExtensions =>
      lookup('settingsGroupDataAndExtensions');
  String get settingsGroupOther => lookup('settingsGroupOther');
  String get settingsLanguageTitle => lookup('settingsLanguageTitle');
  String get settingsLanguageSubtitle => lookup('settingsLanguageSubtitle');
  String get languagePageTitle => lookup('languagePageTitle');
  String get languageSectionTitle => lookup('languageSectionTitle');
  String get languageSimplifiedChinese => lookup('languageSimplifiedChinese');
  String get languageSimplifiedChineseDesc =>
      lookup('languageSimplifiedChineseDesc');
  String get languageTraditionalChinese => lookup('languageTraditionalChinese');
  String get languageTraditionalChineseDesc =>
      lookup('languageTraditionalChineseDesc');
  String get languageEnglish => lookup('languageEnglish');
  String get languageEnglishDesc => lookup('languageEnglishDesc');
  String get languageFollowSystem => lookup('languageFollowSystem');
  String get languageFollowSystemDesc => lookup('languageFollowSystemDesc');
  String get languageCoverageNotice => lookup('languageCoverageNotice');
  String get languagePreviewTitle => lookup('languagePreviewTitle');
  String get languageSavedToast => lookup('languageSavedToast');
  String get actionCancel => lookup('actionCancel');
  String get actionConfirm => lookup('actionConfirm');
  String get actionDelete => lookup('actionDelete');
  String get actionSave => lookup('actionSave');
  String get actionBack => lookup('actionBack');
  String get musicLibraryImportLabel => lookup('musicLibraryImportLabel');
  String get musicLibraryImportConfirm => lookup('musicLibraryImportConfirm');
  String get musicLibraryAudioTypeLabel => lookup('musicLibraryAudioTypeLabel');
  String get musicLibraryEmptyNotice => lookup('musicLibraryEmptyNotice');
  String get musicLibraryRetry => lookup('musicLibraryRetry');
  String musicLibraryUnavailable(String error) =>
      _formatMessage('musicLibraryUnavailable', {'error': error});
  String get musicLibraryPickerFailed => lookup('musicLibraryPickerFailed');
  String get musicLibraryImportNone => lookup('musicLibraryImportNone');
  String musicLibraryImported(int count) =>
      _formatMessage('musicLibraryImported', {'count': '$count'});
  String musicLibraryImportSkipped(int count) =>
      _formatMessage('musicLibraryImportSkipped', {'count': '$count'});
  String musicLibraryImportFailed(String error) =>
      _formatMessage('musicLibraryImportFailed', {'error': error});
  String get musicLibraryDeleteTitle => lookup('musicLibraryDeleteTitle');
  String musicLibraryDeleteConfirmBody(String title) =>
      _formatMessage('musicLibraryDeleteConfirmBody', {'title': title});
  String get musicLibraryPrevious => lookup('musicLibraryPrevious');
  String get musicLibraryPlay => lookup('musicLibraryPlay');
  String get musicLibraryPause => lookup('musicLibraryPause');
  String get musicLibraryNext => lookup('musicLibraryNext');
  String get musicPlayModeList => lookup('musicPlayModeList');
  String get musicPlayModeRepeatOne => lookup('musicPlayModeRepeatOne');
  String get musicPlayModeShuffle => lookup('musicPlayModeShuffle');
  String musicPlayModeCurrent(String mode) =>
      _formatMessage('musicPlayModeCurrent', {'mode': mode});
  String get musicPlaybackSettingsTitle => lookup('musicPlaybackSettingsTitle');
  String get musicPlaybackModeSection => lookup('musicPlaybackModeSection');
  String get musicPlaybackRateTitle => lookup('musicPlaybackRateTitle');
  String musicPlaybackRateCurrent(String rate) =>
      _formatMessage('musicPlaybackRateCurrent', {'rate': rate});
  String get musicPlaybackRateCustom => lookup('musicPlaybackRateCustom');
  String get musicPlaybackRateDialogTitle =>
      lookup('musicPlaybackRateDialogTitle');
  String get musicPlaybackRateLabel => lookup('musicPlaybackRateLabel');
  String get musicPlaybackRateHint => lookup('musicPlaybackRateHint');
  String get musicPlaybackRateInvalidRange =>
      lookup('musicPlaybackRateInvalidRange');
  String get musicSongFadeTitle => lookup('musicSongFadeTitle');
  String get musicSongFadeHint => lookup('musicSongFadeHint');
  String get musicVolumeFadeTitle => lookup('musicVolumeFadeTitle');
  String get musicVolumeFadeHint => lookup('musicVolumeFadeHint');
  String get musicVolumeLabel => lookup('musicVolumeLabel');
  String get musicSleepTimerTitle => lookup('musicSleepTimerTitle');
  String get musicSleepTimerOff => lookup('musicSleepTimerOff');
  String get musicSleepTimerEndOfTrack => lookup('musicSleepTimerEndOfTrack');
  String get musicSleepTimerCustom => lookup('musicSleepTimerCustom');
  String get musicSleepTimerDialogTitle => lookup('musicSleepTimerDialogTitle');
  String get musicSleepTimerMinutesLabel =>
      lookup('musicSleepTimerMinutesLabel');
  String get musicSleepTimerMinutesHint => lookup('musicSleepTimerMinutesHint');
  String get musicSleepTimerInvalidRange =>
      lookup('musicSleepTimerInvalidRange');
  String get musicSleepTimerEndNote => lookup('musicSleepTimerEndNote');
  String musicSleepTimerRemaining(String time) =>
      _formatMessage('musicSleepTimerRemaining', {'time': time});
  String get musicLibraryImportCancel => lookup('musicLibraryImportCancel');
  String musicLibraryImportCancelled(int count) =>
      _formatMessage('musicLibraryImportCancelled', {'count': '$count'});
  String musicLibraryImportUnsupported(int count) =>
      _formatMessage('musicLibraryImportUnsupported', {'count': '$count'});
  String musicLibraryImportUnsupportedList(String names) =>
      _formatMessage('musicLibraryImportUnsupportedList', {'names': names});
  String get musicLibraryImportStorageFull =>
      lookup('musicLibraryImportStorageFull');
  String musicLibraryImportReadFailed(String name) =>
      _formatMessage('musicLibraryImportReadFailed', {'name': name});
  String musicLibraryImportTooLarge(String name) =>
      _formatMessage('musicLibraryImportTooLarge', {'name': name});
  String get musicLyricsTitle => lookup('musicLyricsTitle');
  String get musicLyricsClose => lookup('musicLyricsClose');
  String get musicLyricsEmpty => lookup('musicLyricsEmpty');
  String get musicLyricsLoading => lookup('musicLyricsLoading');
  String get musicLyricsImport => lookup('musicLyricsImport');
  String musicLyricsImportFailed(String error) =>
      _formatMessage('musicLyricsImportFailed', {'error': error});
  String get musicLyricsPickTrack => lookup('musicLyricsPickTrack');
  String get musicLyricsImported => lookup('musicLyricsImported');
  String get musicLyricsTooLarge => lookup('musicLyricsTooLarge');
  String get musicLyricsLibraryEmpty => lookup('musicLyricsLibraryEmpty');
  String get musicLyricsTrackMissing => lookup('musicLyricsTrackMissing');
  String get musicTabSongs => lookup('musicTabSongs');
  String get musicTabPlaylists => lookup('musicTabPlaylists');
  String get musicTabRecent => lookup('musicTabRecent');
  String get musicRecentEmpty => lookup('musicRecentEmpty');
  String get musicRecentEmptyHint => lookup('musicRecentEmptyHint');
  String get musicRecentClear => lookup('musicRecentClear');
  String get musicRecentCleared => lookup('musicRecentCleared');
  String get musicRecentClearFailed => lookup('musicRecentClearFailed');
  String get musicPlaylistFavorites => lookup('musicPlaylistFavorites');
  String get musicPlaylistCreate => lookup('musicPlaylistCreate');
  String get musicPlaylistNameHint => lookup('musicPlaylistNameHint');
  String musicPlaylistTrackCount(int count) =>
      _formatMessage('musicPlaylistTrackCount', {'count': '$count'});
  String get musicPlaylistEmptyNotice => lookup('musicPlaylistEmptyNotice');
  String get musicPlaylistEmptyHint => lookup('musicPlaylistEmptyHint');
  String get musicPlaylistPlayAll => lookup('musicPlaylistPlayAll');
  String get musicPlaylistRename => lookup('musicPlaylistRename');
  String get musicPlaylistDeleteTitle => lookup('musicPlaylistDeleteTitle');
  String musicPlaylistDeleteBody(String name) =>
      _formatMessage('musicPlaylistDeleteBody', {'name': name});
  String get musicPlaylistAddTo => lookup('musicPlaylistAddTo');
  String get musicPlaylistAddTracks => lookup('musicPlaylistAddTracks');
  String get musicPlaylistRemoveTrack => lookup('musicPlaylistRemoveTrack');
  String get musicPlaylistTrackUnavailable =>
      lookup('musicPlaylistTrackUnavailable');
  String musicPlaylistAdded(int count) =>
      _formatMessage('musicPlaylistAdded', {'count': '$count'});
  String get musicPlaylistAlreadyAdded => lookup('musicPlaylistAlreadyAdded');
  String musicPlaylistCreateFailed(String error) =>
      _formatMessage('musicPlaylistCreateFailed', {'error': error});
  String get musicPlaylistSearchHint => lookup('musicPlaylistSearchHint');
  String get musicPlaylistSearchClear => lookup('musicPlaylistSearchClear');
  String get musicPlaylistSearchEmpty => lookup('musicPlaylistSearchEmpty');
  String get musicPlaylistSearchEmptyHint =>
      lookup('musicPlaylistSearchEmptyHint');
  String musicPlaylistSearchCount(int count) =>
      _formatMessage('musicPlaylistSearchCount', {'count': '$count'});
  String get musicPlaylistSortTitle => lookup('musicPlaylistSortTitle');
  String musicPlaylistSortCurrent(String mode) =>
      _formatMessage('musicPlaylistSortCurrent', {'mode': mode});
  String get musicPlaylistSortPlaylistOrder =>
      lookup('musicPlaylistSortPlaylistOrder');
  String get musicPlaylistSortTitleInitial =>
      lookup('musicPlaylistSortTitleInitial');
  String get musicPlaylistSortArtist => lookup('musicPlaylistSortArtist');
  String get musicPlaylistSortAlbum => lookup('musicPlaylistSortAlbum');
  String get musicPlaylistSortDurationShort =>
      lookup('musicPlaylistSortDurationShort');
  String get musicPlaylistSortDurationLong =>
      lookup('musicPlaylistSortDurationLong');
  String get musicPlaylistSortRecentlyAdded =>
      lookup('musicPlaylistSortRecentlyAdded');
  String get musicLibraryFavoriteOn => lookup('musicLibraryFavoriteOn');
  String get musicLibraryFavoriteOff => lookup('musicLibraryFavoriteOff');
  String get musicPlaylistNotFound => lookup('musicPlaylistNotFound');
  String get musicEqualizerTitle => lookup('musicEqualizerTitle');
  String get musicEqualizerEnable => lookup('musicEqualizerEnable');
  String get musicEqualizerUnavailable => lookup('musicEqualizerUnavailable');
  String get musicEqualizerLoading => lookup('musicEqualizerLoading');
  String get musicEqualizerReset => lookup('musicEqualizerReset');
  String get musicEqualizerClose => lookup('musicEqualizerClose');
  String get musicEqualizerPresetFlat => lookup('musicEqualizerPresetFlat');
  String get musicEqualizerPresetPop => lookup('musicEqualizerPresetPop');
  String get musicEqualizerPresetRock => lookup('musicEqualizerPresetRock');
  String get musicEqualizerPresetClassical =>
      lookup('musicEqualizerPresetClassical');
  String get musicEqualizerPresetVocal => lookup('musicEqualizerPresetVocal');
  String get musicEqualizerPresetBass => lookup('musicEqualizerPresetBass');
  String get musicEqualizerPresetCustom => lookup('musicEqualizerPresetCustom');
  String musicEqualizerBandHz(String hz) =>
      _formatMessage('musicEqualizerBandHz', {'hz': hz});
  String musicEqualizerDb(String value) =>
      _formatMessage('musicEqualizerDb', {'value': value});

  String get musicSpectrumTitle => lookup('musicSpectrumTitle');
  String get musicSpectrumEnable => lookup('musicSpectrumEnable');
  String get musicSpectrumPermissionNote =>
      lookup('musicSpectrumPermissionNote');
  String get musicSpectrumRequesting => lookup('musicSpectrumRequesting');
  String get musicSpectrumPermissionDenied =>
      lookup('musicSpectrumPermissionDenied');
  String get musicSpectrumUnavailable => lookup('musicSpectrumUnavailable');

  String get musicNowPlayingTitle => lookup('musicNowPlayingTitle');
  String get musicNowPlayingOpen => lookup('musicNowPlayingOpen');
  String get musicNowPlayingClose => lookup('musicNowPlayingClose');
  String get musicNowPlayingBackground => lookup('musicNowPlayingBackground');
  String get musicNowPlayingAppearanceTitle =>
      lookup('musicNowPlayingAppearanceTitle');
  String get musicNowPlayingBackgroundTitle =>
      lookup('musicNowPlayingBackgroundTitle');
  String get musicNowPlayingBackgroundAurora =>
      lookup('musicNowPlayingBackgroundAurora');
  String get musicNowPlayingBackgroundDusk =>
      lookup('musicNowPlayingBackgroundDusk');
  String get musicNowPlayingBackgroundOcean =>
      lookup('musicNowPlayingBackgroundOcean');
  String get musicNowPlayingBackgroundForest =>
      lookup('musicNowPlayingBackgroundForest');
  String get musicNowPlayingBackgroundSunset =>
      lookup('musicNowPlayingBackgroundSunset');
  String get musicNowPlayingBackgroundMidnight =>
      lookup('musicNowPlayingBackgroundMidnight');
  String get musicNowPlayingBackgroundSakura =>
      lookup('musicNowPlayingBackgroundSakura');
  String get musicNowPlayingBackgroundMist =>
      lookup('musicNowPlayingBackgroundMist');
  String get musicPlaybackStyleTitle => lookup('musicPlaybackStyleTitle');
  String get musicPlaybackStyleHint => lookup('musicPlaybackStyleHint');
  String get musicPlaybackStyleImmersive =>
      lookup('musicPlaybackStyleImmersive');
  String get musicPlaybackStyleClassic => lookup('musicPlaybackStyleClassic');
  String get musicPlaybackStyleMinimal => lookup('musicPlaybackStyleMinimal');
  String get musicPlaybackStyleMinimalBackgroundNote =>
      lookup('musicPlaybackStyleMinimalBackgroundNote');
  String get musicNowPlayingBackgroundCover =>
      lookup('musicNowPlayingBackgroundCover');
  String get musicNowPlayingBackgroundCustom =>
      lookup('musicNowPlayingBackgroundCustom');
  String get musicNowPlayingBackgroundPickFailed =>
      lookup('musicNowPlayingBackgroundPickFailed');
  String get musicNowPlayingBackgroundTooLarge =>
      lookup('musicNowPlayingBackgroundTooLarge');
  String get musicNowPlayingBackgroundBlurNote =>
      lookup('musicNowPlayingBackgroundBlurNote');
  String get musicNowPlayingStyleTitle => lookup('musicNowPlayingStyleTitle');
  String get musicNowPlayingStyleFont => lookup('musicNowPlayingStyleFont');
  String get musicNowPlayingStyleFontSystem =>
      lookup('musicNowPlayingStyleFontSystem');
  String get musicNowPlayingStyleFontSerif =>
      lookup('musicNowPlayingStyleFontSerif');
  String get musicNowPlayingStyleFontMono =>
      lookup('musicNowPlayingStyleFontMono');
  String get musicNowPlayingStyleAlign => lookup('musicNowPlayingStyleAlign');
  String get musicNowPlayingStyleAlignLeft =>
      lookup('musicNowPlayingStyleAlignLeft');
  String get musicNowPlayingStyleAlignCenter =>
      lookup('musicNowPlayingStyleAlignCenter');
  String get musicNowPlayingStyleAlignRight =>
      lookup('musicNowPlayingStyleAlignRight');
  String get musicNowPlayingStyleFontSize =>
      lookup('musicNowPlayingStyleFontSize');
  String get musicNowPlayingStyleSizeSmall =>
      lookup('musicNowPlayingStyleSizeSmall');
  String get musicNowPlayingStyleSizeMedium =>
      lookup('musicNowPlayingStyleSizeMedium');
  String get musicNowPlayingStyleSizeLarge =>
      lookup('musicNowPlayingStyleSizeLarge');
  String get musicNowPlayingStyleBaseColor =>
      lookup('musicNowPlayingStyleBaseColor');
  String get musicNowPlayingStyleHighlightColor =>
      lookup('musicNowPlayingStyleHighlightColor');
  String get musicNowPlayingStyleKaraoke =>
      lookup('musicNowPlayingStyleKaraoke');
  String get musicNowPlayingStyleKaraokeHint =>
      lookup('musicNowPlayingStyleKaraokeHint');
  String get musicNowPlayingStyleBackground =>
      lookup('musicNowPlayingStyleBackground');
  String get musicNowPlayingStyleBackgroundHint =>
      lookup('musicNowPlayingStyleBackgroundHint');
  String get musicNowPlayingStyleReset => lookup('musicNowPlayingStyleReset');
  String get musicNowPlayingNoLyricsHint =>
      lookup('musicNowPlayingNoLyricsHint');
  String get musicNowPlayingColorAuto => lookup('musicNowPlayingColorAuto');
  String get musicNowPlayingColorWhite => lookup('musicNowPlayingColorWhite');
  String get musicNowPlayingColorPink => lookup('musicNowPlayingColorPink');
  String get musicNowPlayingColorRed => lookup('musicNowPlayingColorRed');
  String get musicNowPlayingColorOrange => lookup('musicNowPlayingColorOrange');
  String get musicNowPlayingColorYellow => lookup('musicNowPlayingColorYellow');
  String get musicNowPlayingColorGreen => lookup('musicNowPlayingColorGreen');
  String get musicNowPlayingColorCyan => lookup('musicNowPlayingColorCyan');
  String get musicNowPlayingColorBlue => lookup('musicNowPlayingColorBlue');
  String get musicNowPlayingColorPurple => lookup('musicNowPlayingColorPurple');

  String get musicDesktopLyricsTitle => lookup('musicDesktopLyricsTitle');
  String get musicDesktopLyricsEnabled => lookup('musicDesktopLyricsEnabled');
  String get musicDesktopLyricsDisabled => lookup('musicDesktopLyricsDisabled');
  String get musicDesktopLyricsPermissionNeeded =>
      lookup('musicDesktopLyricsPermissionNeeded');
  String get musicDesktopLyricsPermissionDenied =>
      lookup('musicDesktopLyricsPermissionDenied');
  String get musicDesktopLyricsUnsupported =>
      lookup('musicDesktopLyricsUnsupported');
  String get musicDesktopLyricsFailed => lookup('musicDesktopLyricsFailed');
  String get musicDesktopLyricsModeTitle =>
      lookup('musicDesktopLyricsModeTitle');
  String get musicDesktopLyricsModePanel =>
      lookup('musicDesktopLyricsModePanel');
  String get musicDesktopLyricsModeCapsule =>
      lookup('musicDesktopLyricsModeCapsule');
  String get musicDesktopLyricsModeStatusBar =>
      lookup('musicDesktopLyricsModeStatusBar');
  String get musicDesktopLyricsStatusBarLayoutTitle =>
      lookup('musicDesktopLyricsStatusBarLayoutTitle');
  String get musicDesktopLyricsStatusBarHint =>
      lookup('musicDesktopLyricsStatusBarHint');
  String get musicDesktopLyricsStatusBarWidth =>
      lookup('musicDesktopLyricsStatusBarWidth');
  String get musicDesktopLyricsStatusBarHorizontal =>
      lookup('musicDesktopLyricsStatusBarHorizontal');
  String get musicDesktopLyricsStatusBarVertical =>
      lookup('musicDesktopLyricsStatusBarVertical');
  String get musicDesktopLyricsStatusBarFallback =>
      lookup('musicDesktopLyricsStatusBarFallback');
  String get musicDesktopLyricsStatusBarFallbackAction =>
      lookup('musicDesktopLyricsStatusBarFallbackAction');
  String get musicDesktopLyricsModeHint => lookup('musicDesktopLyricsModeHint');
  String get musicDesktopLyricsModeDisabledHint =>
      lookup('musicDesktopLyricsModeDisabledHint');
  String get musicDesktopLyricsStyleTitle =>
      lookup('musicDesktopLyricsStyleTitle');
  String get musicDesktopLyricsStyleOpen =>
      lookup('musicDesktopLyricsStyleOpen');
  String get musicDesktopLyricsStyleHint =>
      lookup('musicDesktopLyricsStyleHint');
  String get musicDesktopLyricsFontSize => lookup('musicDesktopLyricsFontSize');
  String musicDesktopLyricsFontSizeValue(String size) =>
      _formatMessage('musicDesktopLyricsFontSizeValue', {'size': size});
  String get musicDesktopLyricsGradientEndColor =>
      lookup('musicDesktopLyricsGradientEndColor');
  String get musicDesktopLyricsGradientHint =>
      lookup('musicDesktopLyricsGradientHint');
  String get musicDesktopLyricsKaraoke => lookup('musicDesktopLyricsKaraoke');
  String get musicDesktopLyricsKaraokeHint =>
      lookup('musicDesktopLyricsKaraokeHint');
  String get musicDesktopLyricsLineCount =>
      lookup('musicDesktopLyricsLineCount');
  String musicDesktopLyricsLineCountValue(int count) =>
      _formatMessage('musicDesktopLyricsLineCountValue', {'count': '$count'});
  String get musicDesktopLyricsPosition => lookup('musicDesktopLyricsPosition');
  String get musicDesktopLyricsPositionTop =>
      lookup('musicDesktopLyricsPositionTop');
  String get musicDesktopLyricsPositionCenter =>
      lookup('musicDesktopLyricsPositionCenter');
  String get musicDesktopLyricsPositionBottom =>
      lookup('musicDesktopLyricsPositionBottom');
  String get musicDesktopLyricsPositionHint =>
      lookup('musicDesktopLyricsPositionHint');
  String get musicDesktopLyricsReset => lookup('musicDesktopLyricsReset');
  String get musicVinylDiscTitle => lookup('musicVinylDiscTitle');
  String get musicVinylDiscHint => lookup('musicVinylDiscHint');
  String get musicVinylShowLyrics => lookup('musicVinylShowLyrics');
  String get musicVinylShowRecord => lookup('musicVinylShowRecord');

  String get musicSpectrumFormLabel => lookup('musicSpectrumFormLabel');
  String get musicSpectrumFormNeonBars => lookup('musicSpectrumFormNeonBars');
  String get musicSpectrumFormClassicMirror =>
      lookup('musicSpectrumFormClassicMirror');
  String get musicSpectrumFormDotMatrix => lookup('musicSpectrumFormDotMatrix');
  String get musicSpectrumFormFlowWave => lookup('musicSpectrumFormFlowWave');
  String get musicSpectrumFormRadialAurora =>
      lookup('musicSpectrumFormRadialAurora');
  String get musicSpectrumColorLabel => lookup('musicSpectrumColorLabel');
  String get musicSpectrumColorTheme => lookup('musicSpectrumColorTheme');
  String get musicSpectrumColorNeon => lookup('musicSpectrumColorNeon');
  String get musicSpectrumColorRainbow => lookup('musicSpectrumColorRainbow');
  String get musicSpectrumColorAurora => lookup('musicSpectrumColorAurora');
  String get musicSpectrumColorCover => lookup('musicSpectrumColorCover');

  static const Map<String, String> _zhMessages = <String, String>{
    'appTitle': '什锦铺',
    'navHome': '首页',
    'navDrama': '短剧',
    'navBookshelf': '书架',
    'navMine': '我的',
    'navMusic': '音乐',
    'settingsTitle': '设置',
    'settingsAppearanceTitle': '外观与显示',
    'settingsAppearanceSubtitle': '主题风格、语言与显示效果',
    'settingsReadingTitle': '阅读设置',
    'settingsListeningTitle': '听书与短剧',
    'settingsDramaTitle': '短剧设置',
    'settingsFeaturesTitle': '通用与安全',
    'settingsDataSyncTitle': '数据与同步',
    'settingsExtensionsTitle': '书源与扩展',
    'settingsNetworkTitle': '网络与服务',
    'settingsMusicTitle': '本地音乐',
    'settingsAboutTitle': '关于',
    'settingsGroupPreferences': '偏好设置',
    'settingsGroupDataAndExtensions': '数据与扩展',
    'settingsGroupOther': '其他',
    'settingsLanguageTitle': '语言设置',
    'settingsLanguageSubtitle': '切换界面语言或跟随系统（当前覆盖核心入口与设置流程）',
    'languagePageTitle': '语言设置',
    'languageSectionTitle': '界面语言',
    'languageSimplifiedChinese': '简体中文',
    'languageSimplifiedChineseDesc': '默认完整中文界面',
    'languageTraditionalChinese': '繁體中文',
    'languageTraditionalChineseDesc': '完整繁體中文介面，並同步切換閱讀器簡繁顯示',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': '跟随系统',
    'languageFollowSystemDesc': '根据系统语言自动选择简体中文、繁體中文或英语，其余语言自动回退简体中文',
    'languageCoverageNotice':
        '当前已支持简体中文、繁體中文与英语；繁體中文自动转换全应用界面并同步阅读器简繁显示，不会显示原始占位键。',
    'languagePreviewTitle': '当前语言预览',
    'languageSavedToast': '语言设置已保存',
    'actionCancel': '取消',
    'actionConfirm': '确定',
    'actionDelete': '删除',
    'actionSave': '保存',
    'actionBack': '返回',
    'musicLibraryImportLabel': '导入音频',
    'musicLibraryImportConfirm': '导入',
    'musicLibraryAudioTypeLabel': '音频',
    'musicLibraryEmptyNotice': '曲库还是空的。导入本地音频文件后，就能在这里播放。',
    'musicLibraryRetry': '重试',
    'musicLibraryUnavailable': '音乐库不可用：{error}',
    'musicLibraryPickerFailed': '无法打开文件选择器',
    'musicLibraryImportNone': '没有新增音频',
    'musicLibraryImported': '已导入 {count} 首',
    'musicLibraryImportSkipped': '，跳过 {count} 个',
    'musicLibraryImportFailed': '导入失败：{error}',
    'musicLibraryDeleteTitle': '删除歌曲',
    'musicLibraryDeleteConfirmBody': '从曲库移除「{title}」并删除已导入的文件？',
    'musicLibraryPrevious': '上一首',
    'musicLibraryPlay': '播放',
    'musicLibraryPause': '暂停',
    'musicLibraryNext': '下一首',
    'musicPlayModeList': '列表播放',
    'musicPlayModeRepeatOne': '单曲循环',
    'musicPlayModeShuffle': '随机播放',
    'musicPlayModeCurrent': '播放模式：{mode}',
    'musicPlaybackSettingsTitle': '播放设置',
    'musicPlaybackModeSection': '播放模式',
    'musicPlaybackRateTitle': '播放速度',
    'musicPlaybackRateCurrent': '播放速度：{rate}×',
    'musicPlaybackRateCustom': '自定义…',
    'musicPlaybackRateDialogTitle': '自定义播放速度',
    'musicPlaybackRateLabel': '倍数',
    'musicPlaybackRateHint': '0.5–3.0 倍，最多两位小数',
    'musicPlaybackRateInvalidRange': '请输入 0.5–3.0 之间的倍数（最多两位小数）',
    'musicSongFadeTitle': '歌曲渐入渐出',
    'musicSongFadeHint': '播放、暂停、停止与切歌时平滑升降音量',
    'musicVolumeFadeTitle': '音量渐入渐出',
    'musicVolumeFadeHint': '调节音量时平滑过渡，避免音量突变',
    'musicVolumeLabel': '音量',
    'musicSleepTimerTitle': '定时关闭',
    'musicSleepTimerOff': '关闭',
    'musicSleepTimerEndOfTrack': '播完当前曲后关闭',
    'musicSleepTimerCustom': '自定义时长…',
    'musicSleepTimerDialogTitle': '自定义定时关闭',
    'musicSleepTimerMinutesLabel': '分钟数',
    'musicSleepTimerMinutesHint': '1–600 分钟',
    'musicSleepTimerInvalidRange': '请输入 1–600 之间的分钟数',
    'musicSleepTimerEndNote': '当前曲目播完后停止播放',
    'musicSleepTimerRemaining': '剩余 {time} 后关闭播放',
    'musicLibraryImportCancel': '取消导入',
    'musicLibraryImportCancelled': '已取消，已导入 {count} 首',
    'musicLibraryImportUnsupported': '{count} 个文件格式不支持',
    'musicLibraryImportUnsupportedList': '不支持的格式：{names}',
    'musicLibraryImportStorageFull': '存储空间不足或文件过大',
    'musicLibraryImportReadFailed': '无法读取「{name}」',
    'musicLibraryImportTooLarge': '「{name}」过大，已跳过',
    'musicLyricsTitle': '歌词',
    'musicLyricsClose': '关闭',
    'musicLyricsEmpty': '暂无歌词',
    'musicLyricsLoading': '加载中…',
    'musicLyricsImport': '导入歌词',
    'musicLyricsImportFailed': '导入歌词失败：{error}',
    'musicLyricsPickTrack': '选择歌曲',
    'musicLyricsImported': '歌词已导入',
    'musicLyricsTooLarge': '歌词文件过大',
    'musicLyricsLibraryEmpty': '曲库为空，请先导入音乐',
    'musicLyricsTrackMissing': '曲目已不存在',
    'musicTabSongs': '歌曲',
    'musicTabPlaylists': '歌单',
    'musicTabRecent': '最近播放',
    'musicRecentEmpty': '还没有播放记录',
    'musicRecentEmptyHint': '播放过的歌曲会按最近顺序显示在这里',
    'musicRecentClear': '清空记录',
    'musicRecentCleared': '已清空播放记录',
    'musicRecentClearFailed': '清空播放记录失败，请重试',
    'musicPlaylistFavorites': '我的收藏',
    'musicPlaylistCreate': '新建歌单',
    'musicPlaylistNameHint': '歌单名称',
    'musicPlaylistTrackCount': '{count} 首',
    'musicPlaylistEmptyNotice': '歌单还没有歌曲',
    'musicPlaylistEmptyHint': '还没有歌单，新建一个来整理你的音乐吧',
    'musicPlaylistPlayAll': '播放全部',
    'musicPlaylistRename': '重命名',
    'musicPlaylistDeleteTitle': '删除歌单',
    'musicPlaylistDeleteBody': '删除歌单「{name}」？歌曲文件不会被删除',
    'musicPlaylistAddTo': '加入歌单',
    'musicPlaylistAddTracks': '添加歌曲',
    'musicPlaylistRemoveTrack': '从歌单移除',
    'musicPlaylistTrackUnavailable': '文件不可用',
    'musicPlaylistAdded': '已加入 {count} 首',
    'musicPlaylistAlreadyAdded': '已在歌单中',
    'musicPlaylistCreateFailed': '操作失败：{error}',
    'musicPlaylistSearchHint': '搜索歌曲、歌手或专辑',
    'musicPlaylistSearchClear': '清空搜索',
    'musicPlaylistSearchEmpty': '没有找到匹配的歌曲',
    'musicPlaylistSearchEmptyHint': '换个关键词试试，中英文均可搜索',
    'musicPlaylistSearchCount': '找到 {count} 首歌曲',
    'musicPlaylistSortTitle': '排序方式',
    'musicPlaylistSortCurrent': '排序：{mode}',
    'musicPlaylistSortPlaylistOrder': '歌单顺序',
    'musicPlaylistSortTitleInitial': '首字母 A–Z',
    'musicPlaylistSortArtist': '歌手 A–Z',
    'musicPlaylistSortAlbum': '专辑 A–Z',
    'musicPlaylistSortDurationShort': '时长 短→长',
    'musicPlaylistSortDurationLong': '时长 长→短',
    'musicPlaylistSortRecentlyAdded': '最近添加（曲库）',
    'musicLibraryFavoriteOn': '收藏',
    'musicLibraryFavoriteOff': '取消收藏',
    'musicPlaylistNotFound': '歌单不存在',
    'musicEqualizerTitle': '均衡器',
    'musicEqualizerEnable': '启用均衡器',
    'musicEqualizerUnavailable': '当前设备不支持均衡器',
    'musicEqualizerLoading': '加载中…',
    'musicEqualizerReset': '重置',
    'musicEqualizerClose': '关闭',
    'musicEqualizerPresetFlat': '平直',
    'musicEqualizerPresetPop': '流行',
    'musicEqualizerPresetRock': '摇滚',
    'musicEqualizerPresetClassical': '古典',
    'musicEqualizerPresetVocal': '人声',
    'musicEqualizerPresetBass': '低音增强',
    'musicEqualizerPresetCustom': '自定义',
    'musicEqualizerBandHz': '{hz} Hz',
    'musicEqualizerDb': '{value} dB',
    'musicSpectrumTitle': '频谱',
    'musicSpectrumEnable': '显示频谱',
    'musicSpectrumPermissionNote': '显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存',
    'musicSpectrumRequesting': '等待授权…',
    'musicSpectrumPermissionDenied': '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限',
    'musicSpectrumUnavailable': '当前设备不支持频谱显示',
    'musicNowPlayingTitle': '正在播放',
    'musicNowPlayingOpen': '打开播放页',
    'musicNowPlayingClose': '返回',
    'musicNowPlayingBackground': '播放背景',
    'musicNowPlayingBackgroundTitle': '播放背景',
    'musicNowPlayingBackgroundAurora': '极光',
    'musicNowPlayingBackgroundDusk': '暮色',
    'musicNowPlayingBackgroundOcean': '海洋',
    'musicNowPlayingAppearanceTitle': '播放外观',
    'musicNowPlayingBackgroundForest': '森野',
    'musicNowPlayingBackgroundSunset': '落日',
    'musicNowPlayingBackgroundMidnight': '午夜',
    'musicNowPlayingBackgroundSakura': '樱雾',
    'musicNowPlayingBackgroundMist': '晨雾',
    'musicPlaybackStyleTitle': '播放样式',
    'musicPlaybackStyleHint': '沉浸带背景与频谱，经典显示封面，极简纯黑',
    'musicPlaybackStyleImmersive': '沉浸',
    'musicPlaybackStyleClassic': '经典封面',
    'musicPlaybackStyleMinimal': '极简纯黑',
    'musicPlaybackStyleMinimalBackgroundNote': '极简纯黑样式不显示播放背景，切换其它播放样式后生效',
    'musicNowPlayingBackgroundCover': '歌曲封面',
    'musicNowPlayingBackgroundCustom': '从相册选择…',
    'musicNowPlayingBackgroundPickFailed': '无法读取所选图片',
    'musicNowPlayingBackgroundTooLarge': '图片过大（上限 8 MB）',
    'musicNowPlayingBackgroundBlurNote':
        '歌词样式背景透明度 > 0：正在叠加专辑封面模糊层，所选背景在 0% 时完全显示',
    'musicNowPlayingStyleTitle': '歌词样式',
    'musicNowPlayingStyleFont': '字体',
    'musicNowPlayingStyleFontSystem': '跟随系统',
    'musicNowPlayingStyleFontSerif': '衬线',
    'musicNowPlayingStyleFontMono': '等宽',
    'musicNowPlayingStyleAlign': '对齐方式',
    'musicNowPlayingStyleAlignLeft': '左对齐',
    'musicNowPlayingStyleAlignCenter': '居中',
    'musicNowPlayingStyleAlignRight': '右对齐',
    'musicNowPlayingStyleFontSize': '字号',
    'musicNowPlayingStyleSizeSmall': '小',
    'musicNowPlayingStyleSizeMedium': '标准',
    'musicNowPlayingStyleSizeLarge': '大',
    'musicNowPlayingStyleBaseColor': '歌词颜色',
    'musicNowPlayingStyleHighlightColor': '高亮颜色',
    'musicNowPlayingStyleKaraoke': '逐字渐变',
    'musicNowPlayingStyleKaraokeHint': '当前歌词从左到右渐变填充',
    'musicNowPlayingStyleBackground': '背景透明度',
    'musicNowPlayingStyleBackgroundHint': '调高后透出专辑封面模糊背景（无封面时模糊当前背景）',
    'musicNowPlayingStyleReset': '恢复默认',
    'musicNowPlayingNoLyricsHint': '这首歌还没有歌词，导入 .lrc 后即可在此全屏显示',
    'musicNowPlayingColorAuto': '跟随主题',
    'musicNowPlayingColorWhite': '白色',
    'musicNowPlayingColorPink': '粉色',
    'musicNowPlayingColorRed': '红色',
    'musicNowPlayingColorOrange': '橙色',
    'musicNowPlayingColorYellow': '黄色',
    'musicNowPlayingColorGreen': '绿色',
    'musicNowPlayingColorCyan': '青色',
    'musicNowPlayingColorBlue': '蓝色',
    'musicNowPlayingColorPurple': '紫色',
    'musicDesktopLyricsTitle': '桌面歌词',
    'musicDesktopLyricsEnabled': '桌面歌词已开启',
    'musicDesktopLyricsDisabled': '桌面歌词已关闭',
    'musicDesktopLyricsPermissionNeeded': '请在系统设置中允许「显示在其他应用上层」以开启桌面歌词',
    'musicDesktopLyricsPermissionDenied': '未获得悬浮窗权限，桌面歌词未开启',
    'musicDesktopLyricsUnsupported': '当前设备不支持桌面歌词',
    'musicDesktopLyricsFailed': '桌面歌词开启失败',
    'musicSpectrumFormLabel': '形态',
    'musicSpectrumFormNeonBars': '霓虹柱状',
    'musicSpectrumFormClassicMirror': '经典镜像',
    'musicSpectrumFormDotMatrix': '圆点矩阵',
    'musicSpectrumFormFlowWave': '流光曲线',
    'musicSpectrumFormRadialAurora': '环形极光',
    'musicSpectrumColorLabel': '配色',
    'musicSpectrumColorTheme': '跟随主题',
    'musicSpectrumColorNeon': '霓虹',
    'musicSpectrumColorRainbow': '彩虹',
    'musicSpectrumColorAurora': '极光',
    'musicSpectrumColorCover': '封面取色',
    'musicDesktopLyricsStyleTitle': '桌面歌词样式',
    'musicDesktopLyricsStyleOpen': '桌面歌词样式…',
    'musicDesktopLyricsStyleHint':
        '桌面悬浮、顶部胶囊与状态栏歌词共用样式：字号、颜色、渐变和行数，不影响全屏歌词样式；状态栏宽度/位置在显示方式下方单独调整',
    'musicDesktopLyricsModeTitle': '显示方式',
    'musicDesktopLyricsModePanel': '桌面悬浮歌词',
    'musicDesktopLyricsModeCapsule': '顶部胶囊歌词',
    'musicDesktopLyricsModeHint':
        '三种方式共用悬浮窗权限与下方样式；桌面悬浮可拖动，顶部胶囊固定在状态栏下方（仿灵动岛），状态栏歌词为悬浮在状态栏区域的透明文字条；跨应用显示，轻触胶囊展开或收起',
    'musicDesktopLyricsModeDisabledHint':
        '桌面歌词当前已关闭；选择显示方式后，请在播放页点顶栏「桌面歌词」按钮开启',
    'musicDesktopLyricsModeStatusBar': '状态栏歌词',
    'musicDesktopLyricsStatusBarLayoutTitle': '状态栏歌词布局',
    'musicDesktopLyricsStatusBarHint':
        '透明文字条悬浮在状态栏区域，可调整位置与宽度避开时间、图标和挖孔；触摸可穿透，不影响下拉通知栏',
    'musicDesktopLyricsStatusBarWidth': '显示宽度',
    'musicDesktopLyricsStatusBarHorizontal': '水平位置',
    'musicDesktopLyricsStatusBarVertical': '垂直位置',
    'musicDesktopLyricsStatusBarFallback': '若歌词被系统状态栏遮挡或看不清，可改用顶部胶囊兜底',
    'musicDesktopLyricsStatusBarFallbackAction': '使用顶部胶囊兜底',
    'musicDesktopLyricsFontSize': '字号',
    'musicDesktopLyricsFontSizeValue': '{size} sp',
    'musicDesktopLyricsGradientEndColor': '渐变结束色',
    'musicDesktopLyricsGradientHint': '渐变结束色默认跟随高亮颜色；选择其他颜色后，已唱部分呈卡拉OK式渐变',
    'musicDesktopLyricsKaraoke': '卡拉OK逐字填充',
    'musicDesktopLyricsKaraokeHint': '已唱部分从左到右填充；关闭后当前整行显示高亮颜色',
    'musicDesktopLyricsLineCount': '歌词行数',
    'musicDesktopLyricsLineCountValue': '{count} 行',
    'musicDesktopLyricsPosition': '位置',
    'musicDesktopLyricsPositionTop': '顶部',
    'musicDesktopLyricsPositionCenter': '中部',
    'musicDesktopLyricsPositionBottom': '底部',
    'musicDesktopLyricsPositionHint':
        '选择位置后桌面悬浮歌词会重新定位，仍可拖动微调；顶部胶囊固定居中、状态栏歌词使用独立位置，均不受此位置影响',
    'musicDesktopLyricsReset': '恢复默认',
    'musicVinylDiscTitle': '黑胶唱片界面',
    'musicVinylDiscHint': '全屏播放显示旋转唱片，轻触唱片或空白区域切换到歌词',
    'musicVinylShowLyrics': '切换到歌词',
    'musicVinylShowRecord': '切换到唱片',
  };

  static const Map<String, String> _zhHantMessages = <String, String>{
    'appTitle': '什錦鋪',
    'navHome': '首頁',
    'navDrama': '短劇',
    'navBookshelf': '書架',
    'navMine': '我的',
    'navMusic': '音樂',
    'settingsTitle': '設定',
    'settingsAppearanceTitle': '外觀與顯示',
    'settingsAppearanceSubtitle': '主題風格、語言與顯示效果',
    'settingsReadingTitle': '閱讀設定',
    'settingsListeningTitle': '聽書與短劇',
    'settingsDramaTitle': '短劇設定',
    'settingsFeaturesTitle': '通用與安全',
    'settingsDataSyncTitle': '資料與同步',
    'settingsExtensionsTitle': '書源與擴充',
    'settingsNetworkTitle': '網路與服務',
    'settingsMusicTitle': '本地音樂',
    'settingsAboutTitle': '關於',
    'settingsGroupPreferences': '偏好設定',
    'settingsGroupDataAndExtensions': '資料與擴充',
    'settingsGroupOther': '其他',
    'settingsLanguageTitle': '語言設定',
    'settingsLanguageSubtitle': '切換介面語言或跟隨系統（支援繁體中文全域轉換）',
    'languagePageTitle': '語言設定',
    'languageSectionTitle': '介面語言',
    'languageSimplifiedChinese': '簡體中文',
    'languageSimplifiedChineseDesc': '預設完整簡體中文介面',
    'languageTraditionalChinese': '繁體中文',
    'languageTraditionalChineseDesc': '完整繁體中文介面，並同步切換閱讀器簡繁顯示',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': '跟隨系統',
    'languageFollowSystemDesc': '依系統語言自動選擇簡體中文、繁體中文或英語，其餘語言自動回退簡體中文',
    'languageCoverageNotice':
        '目前已支援簡體中文、繁體中文與英語；繁體中文會自動轉換全應用程式介面並同步閱讀器簡繁顯示，不會顯示原始佔位鍵。',
    'languagePreviewTitle': '目前語言預覽',
    'languageSavedToast': '語言設定已儲存',
    'actionCancel': '取消',
    'actionConfirm': '確定',
    'actionDelete': '刪除',
    'actionSave': '儲存',
    'actionBack': '返回',
    'musicLibraryImportLabel': '匯入音訊',
    'musicLibraryImportConfirm': '匯入',
    'musicLibraryAudioTypeLabel': '音訊',
    'musicLibraryEmptyNotice': '曲庫還是空的。匯入本地音訊檔案後，就能在這裡播放。',
    'musicLibraryRetry': '重試',
    'musicLibraryUnavailable': '音樂庫無法使用：{error}',
    'musicLibraryPickerFailed': '無法開啟檔案選擇器',
    'musicLibraryImportNone': '沒有新增音訊',
    'musicLibraryImported': '已匯入 {count} 首',
    'musicLibraryImportSkipped': '，跳過 {count} 個',
    'musicLibraryImportFailed': '匯入失敗：{error}',
    'musicLibraryDeleteTitle': '刪除歌曲',
    'musicLibraryDeleteConfirmBody': '從曲庫移除「{title}」並刪除已匯入的檔案？',
    'musicLibraryPrevious': '上一首',
    'musicLibraryPlay': '播放',
    'musicLibraryPause': '暫停',
    'musicLibraryNext': '下一首',
    'musicPlayModeList': '列表播放',
    'musicPlayModeRepeatOne': '單曲循環',
    'musicPlayModeShuffle': '隨機播放',
    'musicPlayModeCurrent': '播放模式：{mode}',
    'musicPlaybackSettingsTitle': '播放設定',
    'musicPlaybackModeSection': '播放模式',
    'musicPlaybackRateTitle': '播放速度',
    'musicPlaybackRateCurrent': '播放速度：{rate}×',
    'musicPlaybackRateCustom': '自訂…',
    'musicPlaybackRateDialogTitle': '自訂播放速度',
    'musicPlaybackRateLabel': '倍數',
    'musicPlaybackRateHint': '0.5–3.0 倍，最多兩位小數',
    'musicPlaybackRateInvalidRange': '請輸入 0.5–3.0 之間的倍數（最多兩位小數）',
    'musicSongFadeTitle': '歌曲漸入漸出',
    'musicSongFadeHint': '播放、暫停、停止與切歌時平滑升降音量',
    'musicVolumeFadeTitle': '音量漸入漸出',
    'musicVolumeFadeHint': '調節音量時平滑過渡，避免音量突變',
    'musicVolumeLabel': '音量',
    'musicSleepTimerTitle': '定時關閉',
    'musicSleepTimerOff': '關閉',
    'musicSleepTimerEndOfTrack': '播完目前曲目後關閉',
    'musicSleepTimerCustom': '自訂時長…',
    'musicSleepTimerDialogTitle': '自訂定時關閉',
    'musicSleepTimerMinutesLabel': '分鐘數',
    'musicSleepTimerMinutesHint': '1–600 分鐘',
    'musicSleepTimerInvalidRange': '請輸入 1–600 之間的分鐘數',
    'musicSleepTimerEndNote': '目前曲目播完後停止播放',
    'musicSleepTimerRemaining': '剩餘 {time} 後關閉播放',
    'musicLibraryImportCancel': '取消匯入',
    'musicLibraryImportCancelled': '已取消，已匯入 {count} 首',
    'musicLibraryImportUnsupported': '{count} 個檔案格式不支援',
    'musicLibraryImportUnsupportedList': '不支援的格式：{names}',
    'musicLibraryImportStorageFull': '儲存空間不足或檔案過大',
    'musicLibraryImportReadFailed': '無法讀取「{name}」',
    'musicLibraryImportTooLarge': '「{name}」過大，已略過',
    'musicLyricsTitle': '歌詞',
    'musicLyricsClose': '關閉',
    'musicLyricsEmpty': '暫無歌詞',
    'musicLyricsLoading': '載入中…',
    'musicLyricsImport': '匯入歌詞',
    'musicLyricsImportFailed': '匯入歌詞失敗：{error}',
    'musicLyricsPickTrack': '選擇歌曲',
    'musicLyricsImported': '歌詞已匯入',
    'musicLyricsTooLarge': '歌詞檔案過大',
    'musicLyricsLibraryEmpty': '曲庫為空，請先匯入音樂',
    'musicLyricsTrackMissing': '曲目已不存在',
    'musicTabSongs': '歌曲',
    'musicTabPlaylists': '歌單',
    'musicTabRecent': '最近播放',
    'musicRecentEmpty': '尚無播放記錄',
    'musicRecentEmptyHint': '播放過的歌曲會依最近順序顯示在這裡',
    'musicRecentClear': '清除記錄',
    'musicRecentCleared': '已清除播放記錄',
    'musicRecentClearFailed': '清除播放記錄失敗，請重試',
    'musicPlaylistFavorites': '我的收藏',
    'musicPlaylistCreate': '新增歌單',
    'musicPlaylistNameHint': '歌單名稱',
    'musicPlaylistTrackCount': '{count} 首',
    'musicPlaylistEmptyNotice': '歌單還沒有歌曲',
    'musicPlaylistEmptyHint': '還沒有歌單，新增一個來整理你的音樂吧',
    'musicPlaylistPlayAll': '播放全部',
    'musicPlaylistRename': '重新命名',
    'musicPlaylistDeleteTitle': '刪除歌單',
    'musicPlaylistDeleteBody': '刪除歌單「{name}」？歌曲檔案不會被刪除',
    'musicPlaylistAddTo': '加入歌單',
    'musicPlaylistAddTracks': '新增歌曲',
    'musicPlaylistRemoveTrack': '從歌單移除',
    'musicPlaylistTrackUnavailable': '檔案不可用',
    'musicPlaylistAdded': '已加入 {count} 首',
    'musicPlaylistAlreadyAdded': '已在歌單中',
    'musicPlaylistCreateFailed': '操作失敗：{error}',
    'musicPlaylistSearchHint': '搜尋歌曲、歌手或專輯',
    'musicPlaylistSearchClear': '清空搜尋',
    'musicPlaylistSearchEmpty': '找不到符合的歌曲',
    'musicPlaylistSearchEmptyHint': '換個關鍵字試試，中英文皆可搜尋',
    'musicPlaylistSearchCount': '找到 {count} 首歌曲',
    'musicPlaylistSortTitle': '排序方式',
    'musicPlaylistSortCurrent': '排序：{mode}',
    'musicPlaylistSortPlaylistOrder': '歌單順序',
    'musicPlaylistSortTitleInitial': '首字母 A–Z',
    'musicPlaylistSortArtist': '歌手 A–Z',
    'musicPlaylistSortAlbum': '專輯 A–Z',
    'musicPlaylistSortDurationShort': '時長 短→長',
    'musicPlaylistSortDurationLong': '時長 長→短',
    'musicPlaylistSortRecentlyAdded': '最近加入（曲庫）',
    'musicLibraryFavoriteOn': '收藏',
    'musicLibraryFavoriteOff': '取消收藏',
    'musicPlaylistNotFound': '歌單不存在',
    'musicEqualizerTitle': '等化器',
    'musicEqualizerEnable': '啟用等化器',
    'musicEqualizerUnavailable': '目前裝置不支援等化器',
    'musicEqualizerLoading': '載入中…',
    'musicEqualizerReset': '重設',
    'musicEqualizerClose': '關閉',
    'musicEqualizerPresetFlat': '平直',
    'musicEqualizerPresetPop': '流行',
    'musicEqualizerPresetRock': '搖滾',
    'musicEqualizerPresetClassical': '古典',
    'musicEqualizerPresetVocal': '人聲',
    'musicEqualizerPresetBass': '低音增強',
    'musicEqualizerPresetCustom': '自訂',
    'musicEqualizerBandHz': '{hz} Hz',
    'musicEqualizerDb': '{value} dB',
    'musicSpectrumTitle': '頻譜',
    'musicSpectrumEnable': '顯示頻譜',
    'musicSpectrumPermissionNote': '顯示頻譜需要「錄音」權限，僅用於分析正在播放的音樂，不會錄製或儲存',
    'musicSpectrumRequesting': '等待授權…',
    'musicSpectrumPermissionDenied': '未取得麥克風權限，無法顯示頻譜；可在系統設定中開啟「錄音」權限',
    'musicSpectrumUnavailable': '目前裝置不支援頻譜顯示',
    'musicNowPlayingTitle': '正在播放',
    'musicNowPlayingOpen': '開啟播放頁',
    'musicNowPlayingClose': '返回',
    'musicNowPlayingBackground': '播放背景',
    'musicNowPlayingBackgroundTitle': '播放背景',
    'musicNowPlayingBackgroundAurora': '極光',
    'musicNowPlayingBackgroundDusk': '暮色',
    'musicNowPlayingBackgroundOcean': '海洋',
    'musicNowPlayingAppearanceTitle': '播放外觀',
    'musicNowPlayingBackgroundForest': '森野',
    'musicNowPlayingBackgroundSunset': '落日',
    'musicNowPlayingBackgroundMidnight': '午夜',
    'musicNowPlayingBackgroundSakura': '櫻霧',
    'musicNowPlayingBackgroundMist': '晨霧',
    'musicPlaybackStyleTitle': '播放樣式',
    'musicPlaybackStyleHint': '沉浸帶背景與頻譜，經典顯示封面，極簡純黑',
    'musicPlaybackStyleImmersive': '沉浸',
    'musicPlaybackStyleClassic': '經典封面',
    'musicPlaybackStyleMinimal': '極簡純黑',
    'musicPlaybackStyleMinimalBackgroundNote': '極簡純黑樣式不顯示播放背景，切換其他播放樣式後生效',
    'musicNowPlayingBackgroundCover': '歌曲封面',
    'musicNowPlayingBackgroundCustom': '從相簿選擇…',
    'musicNowPlayingBackgroundPickFailed': '無法讀取所選圖片',
    'musicNowPlayingBackgroundTooLarge': '圖片過大（上限 8 MB）',
    'musicNowPlayingBackgroundBlurNote':
        '歌詞樣式背景透明度 > 0：正在疊加專輯封面模糊層，所選背景在 0% 時完全顯示',
    'musicNowPlayingStyleTitle': '歌詞樣式',
    'musicNowPlayingStyleFont': '字體',
    'musicNowPlayingStyleFontSystem': '跟隨系統',
    'musicNowPlayingStyleFontSerif': '襯線',
    'musicNowPlayingStyleFontMono': '等寬',
    'musicNowPlayingStyleAlign': '對齊方式',
    'musicNowPlayingStyleAlignLeft': '靠左',
    'musicNowPlayingStyleAlignCenter': '置中',
    'musicNowPlayingStyleAlignRight': '靠右',
    'musicNowPlayingStyleFontSize': '字號',
    'musicNowPlayingStyleSizeSmall': '小',
    'musicNowPlayingStyleSizeMedium': '標準',
    'musicNowPlayingStyleSizeLarge': '大',
    'musicNowPlayingStyleBaseColor': '歌詞顏色',
    'musicNowPlayingStyleHighlightColor': '高亮顏色',
    'musicNowPlayingStyleKaraoke': '逐字漸變',
    'musicNowPlayingStyleKaraokeHint': '目前歌詞由左至右漸變填色',
    'musicNowPlayingStyleBackground': '背景透明度',
    'musicNowPlayingStyleBackgroundHint': '調高後透出專輯封面模糊背景（無封面時模糊目前背景）',
    'musicNowPlayingStyleReset': '恢復預設',
    'musicNowPlayingNoLyricsHint': '這首歌還沒有歌詞，匯入 .lrc 後即可在此全螢幕顯示',
    'musicNowPlayingColorAuto': '跟隨主題',
    'musicNowPlayingColorWhite': '白色',
    'musicNowPlayingColorPink': '粉色',
    'musicNowPlayingColorRed': '紅色',
    'musicNowPlayingColorOrange': '橙色',
    'musicNowPlayingColorYellow': '黃色',
    'musicNowPlayingColorGreen': '綠色',
    'musicNowPlayingColorCyan': '青色',
    'musicNowPlayingColorBlue': '藍色',
    'musicNowPlayingColorPurple': '紫色',
    'musicDesktopLyricsTitle': '桌面歌詞',
    'musicDesktopLyricsEnabled': '桌面歌詞已開啟',
    'musicDesktopLyricsDisabled': '桌面歌詞已關閉',
    'musicDesktopLyricsPermissionNeeded': '請在系統設定中允許「顯示在其他應用上層」以開啟桌面歌詞',
    'musicDesktopLyricsPermissionDenied': '未取得懸浮窗權限，桌面歌詞未開啟',
    'musicDesktopLyricsUnsupported': '目前裝置不支援桌面歌詞',
    'musicDesktopLyricsFailed': '桌面歌詞開啟失敗',
    'musicSpectrumFormLabel': '形態',
    'musicSpectrumFormNeonBars': '霓虹柱狀',
    'musicSpectrumFormClassicMirror': '經典鏡像',
    'musicSpectrumFormDotMatrix': '圓點矩陣',
    'musicSpectrumFormFlowWave': '流光曲線',
    'musicSpectrumFormRadialAurora': '環形極光',
    'musicSpectrumColorLabel': '配色',
    'musicSpectrumColorTheme': '跟隨主題',
    'musicSpectrumColorNeon': '霓虹',
    'musicSpectrumColorRainbow': '彩虹',
    'musicSpectrumColorAurora': '極光',
    'musicSpectrumColorCover': '封面取色',
    'musicDesktopLyricsStyleTitle': '桌面歌詞樣式',
    'musicDesktopLyricsStyleOpen': '桌面歌詞樣式…',
    'musicDesktopLyricsStyleHint':
        '桌面懸浮、頂部膠囊與狀態列歌詞共用樣式：字號、顏色、漸層和行數，不影響全螢幕歌詞樣式；狀態列寬度/位置在顯示方式下方單獨調整',
    'musicDesktopLyricsModeTitle': '顯示方式',
    'musicDesktopLyricsModePanel': '桌面懸浮歌詞',
    'musicDesktopLyricsModeCapsule': '頂部膠囊歌詞',
    'musicDesktopLyricsModeHint':
        '三種方式共用懸浮窗權限與下方樣式；桌面懸浮可拖動，頂部膠囊固定在狀態列下方（仿靈動島），狀態列歌詞為懸浮在狀態列區域的透明文字條；跨應用顯示，輕觸膠囊展開或收起',
    'musicDesktopLyricsModeDisabledHint': '桌面歌詞目前關閉；選擇顯示方式後，請在播放頁點頂欄「桌面歌詞」按鈕開啟',
    'musicDesktopLyricsModeStatusBar': '狀態列歌詞',
    'musicDesktopLyricsStatusBarLayoutTitle': '狀態列歌詞佈局',
    'musicDesktopLyricsStatusBarHint':
        '透明文字條懸浮在狀態列區域，可調整位置與寬度避開時間、圖示和挖孔；觸摸可穿透，不影響下拉通知列',
    'musicDesktopLyricsStatusBarWidth': '顯示寬度',
    'musicDesktopLyricsStatusBarHorizontal': '水平位置',
    'musicDesktopLyricsStatusBarVertical': '垂直位置',
    'musicDesktopLyricsStatusBarFallback': '若歌詞被系統狀態列遮擋或看不清，可改用頂部膠囊兜底',
    'musicDesktopLyricsStatusBarFallbackAction': '使用頂部膠囊兜底',
    'musicDesktopLyricsFontSize': '字號',
    'musicDesktopLyricsFontSizeValue': '{size} sp',
    'musicDesktopLyricsGradientEndColor': '漸層結束色',
    'musicDesktopLyricsGradientHint': '漸層結束色預設跟隨高亮顏色；選擇其他顏色後，已唱部分呈卡拉OK式漸層',
    'musicDesktopLyricsKaraoke': '卡拉OK逐字填充',
    'musicDesktopLyricsKaraokeHint': '已唱部分由左至右填充；關閉後目前整行顯示高亮顏色',
    'musicDesktopLyricsLineCount': '歌詞行數',
    'musicDesktopLyricsLineCountValue': '{count} 行',
    'musicDesktopLyricsPosition': '位置',
    'musicDesktopLyricsPositionTop': '頂部',
    'musicDesktopLyricsPositionCenter': '中部',
    'musicDesktopLyricsPositionBottom': '底部',
    'musicDesktopLyricsPositionHint':
        '選擇位置後桌面懸浮歌詞會重新定位，仍可拖動微調；頂部膠囊固定置中、狀態列歌詞使用獨立位置，均不受此位置影響',
    'musicDesktopLyricsReset': '恢復預設',
    'musicVinylDiscTitle': '黑膠唱片介面',
    'musicVinylDiscHint': '全螢幕播放顯示旋轉唱片，輕觸唱片或空白區域切換至歌詞',
    'musicVinylShowLyrics': '切換至歌詞',
    'musicVinylShowRecord': '切換至唱片',
  };

  static const Map<String, String> _enMessages = <String, String>{
    'appTitle': 'Shijinpu',
    'navHome': 'Discover',
    'navDrama': 'Drama',
    'navBookshelf': 'Bookshelf',
    'navMine': 'Mine',
    'navMusic': 'Music',
    'settingsTitle': 'Settings',
    'settingsAppearanceTitle': 'Appearance & Display',
    'settingsAppearanceSubtitle': 'Themes, language, and display options',
    'settingsReadingTitle': 'Reading',
    'settingsListeningTitle': 'Listening & Drama',
    'settingsDramaTitle': 'Short Drama',
    'settingsFeaturesTitle': 'General & Security',
    'settingsDataSyncTitle': 'Data & Sync',
    'settingsExtensionsTitle': 'Sources & Extensions',
    'settingsNetworkTitle': 'Network & Services',
    'settingsMusicTitle': 'Local Music',
    'settingsAboutTitle': 'About',
    'settingsGroupPreferences': 'Preferences',
    'settingsGroupDataAndExtensions': 'Data & Extensions',
    'settingsGroupOther': 'Other',
    'settingsLanguageTitle': 'Language',
    'settingsLanguageSubtitle':
        'Switch app language or follow system (core shell & settings)',
    'languagePageTitle': 'Language',
    'languageSectionTitle': 'Interface Language',
    'languageSimplifiedChinese': '简体中文 (Simplified Chinese)',
    'languageSimplifiedChineseDesc': 'Default full Chinese interface',
    'languageTraditionalChinese': '繁體中文 (Traditional Chinese)',
    'languageTraditionalChineseDesc':
        'Full Traditional Chinese interface with reader conversion sync',
    'languageEnglish': 'English',
    'languageEnglishDesc':
        'Core navigation, settings, and language flows in English',
    'languageFollowSystem': 'Follow System',
    'languageFollowSystemDesc':
        'Match device language (Simplified/Traditional Chinese or English); unsupported locales fall back to Chinese',
    'languageCoverageNotice':
        'Simplified Chinese, Traditional Chinese, and English are supported. Additional languages are planned and never fall back to raw message keys.',
    'languagePreviewTitle': 'Active Locale Preview',
    'languageSavedToast': 'Language preference saved',
    'actionCancel': 'Cancel',
    'actionConfirm': 'OK',
    'actionDelete': 'Delete',
    'actionSave': 'Save',
    'actionBack': 'Back',
    'musicLibraryImportLabel': 'Import audio',
    'musicLibraryImportConfirm': 'Import',
    'musicLibraryAudioTypeLabel': 'Audio',
    'musicLibraryEmptyNotice':
        'Your music library is empty. Import local audio files to play them here.',
    'musicLibraryRetry': 'Retry',
    'musicLibraryUnavailable': 'Music library unavailable: {error}',
    'musicLibraryPickerFailed': 'Unable to open the file picker',
    'musicLibraryImportNone': 'No new audio files added',
    'musicLibraryImported': 'Added {count} to your library',
    'musicLibraryImportSkipped': ', skipped {count}',
    'musicLibraryImportFailed': 'Import failed: {error}',
    'musicLibraryDeleteTitle': 'Delete track',
    'musicLibraryDeleteConfirmBody':
        'Remove "{title}" from the library and delete the imported file?',
    'musicLibraryPrevious': 'Previous track',
    'musicLibraryPlay': 'Play',
    'musicLibraryPause': 'Pause',
    'musicLibraryNext': 'Next track',
    'musicPlayModeList': 'Play in order',
    'musicPlayModeRepeatOne': 'Repeat one',
    'musicPlayModeShuffle': 'Shuffle',
    'musicPlayModeCurrent': 'Play mode: {mode}',
    'musicPlaybackSettingsTitle': 'Playback settings',
    'musicPlaybackModeSection': 'Play mode',
    'musicPlaybackRateTitle': 'Playback speed',
    'musicPlaybackRateCurrent': 'Playback speed: {rate}×',
    'musicPlaybackRateCustom': 'Custom…',
    'musicPlaybackRateDialogTitle': 'Custom playback speed',
    'musicPlaybackRateLabel': 'Speed',
    'musicPlaybackRateHint': '0.5–3.0×, up to 2 decimal places',
    'musicPlaybackRateInvalidRange':
        'Enter a speed from 0.5× to 3.0× (up to 2 decimal places)',
    'musicSongFadeTitle': 'Song fade in/out',
    'musicSongFadeHint':
        'Smoothly raises and lowers volume on play, pause, stop and track changes',
    'musicVolumeFadeTitle': 'Volume fade',
    'musicVolumeFadeHint':
        'Smoothly transitions volume changes instead of jumping',
    'musicVolumeLabel': 'Volume',
    'musicSleepTimerTitle': 'Sleep timer',
    'musicSleepTimerOff': 'Off',
    'musicSleepTimerEndOfTrack': 'After current track',
    'musicSleepTimerCustom': 'Custom duration…',
    'musicSleepTimerDialogTitle': 'Custom sleep timer',
    'musicSleepTimerMinutesLabel': 'Minutes',
    'musicSleepTimerMinutesHint': '1–600 minutes',
    'musicSleepTimerInvalidRange': 'Enter a number from 1 to 600',
    'musicSleepTimerEndNote': 'Playback stops after the current track finishes',
    'musicSleepTimerRemaining': 'Stops in {time}',
    'musicLibraryImportCancel': 'Cancel import',
    'musicLibraryImportCancelled': 'Cancelled; imported {count}',
    'musicLibraryImportUnsupported': '{count} unsupported file(s)',
    'musicLibraryImportUnsupportedList': 'Unsupported format: {names}',
    'musicLibraryImportStorageFull': 'Not enough storage or file too large',
    'musicLibraryImportReadFailed': 'Could not read "{name}"',
    'musicLibraryImportTooLarge': '"{name}" is too large and was skipped',
    'musicLyricsTitle': 'Lyrics',
    'musicLyricsClose': 'Close',
    'musicLyricsEmpty': 'No lyrics',
    'musicLyricsLoading': 'Loading…',
    'musicLyricsImport': 'Import lyrics',
    'musicLyricsImportFailed': 'Failed to import lyrics: {error}',
    'musicLyricsPickTrack': 'Choose a song',
    'musicLyricsImported': 'Lyrics imported',
    'musicLyricsTooLarge': 'Lyrics file is too large',
    'musicLyricsLibraryEmpty': 'Library is empty; import music first',
    'musicLyricsTrackMissing': 'Track no longer exists',
    'musicTabSongs': 'Songs',
    'musicTabPlaylists': 'Playlists',
    'musicTabRecent': 'Recent',
    'musicRecentEmpty': 'No recently played tracks',
    'musicRecentEmptyHint':
        'Tracks you play will appear here, most recent first',
    'musicRecentClear': 'Clear history',
    'musicRecentCleared': 'Playback history cleared',
    'musicRecentClearFailed': 'Couldn\'t clear playback history. Try again.',
    'musicPlaylistFavorites': 'Favorites',
    'musicPlaylistCreate': 'New playlist',
    'musicPlaylistNameHint': 'Playlist name',
    'musicPlaylistTrackCount': '{count} song(s)',
    'musicPlaylistEmptyNotice': 'No songs in this playlist yet',
    'musicPlaylistEmptyHint':
        'No playlists yet. Create one to organize your music.',
    'musicPlaylistPlayAll': 'Play all',
    'musicPlaylistRename': 'Rename',
    'musicPlaylistDeleteTitle': 'Delete playlist',
    'musicPlaylistDeleteBody':
        'Delete playlist "{name}"? Songs will not be deleted',
    'musicPlaylistAddTo': 'Add to playlist',
    'musicPlaylistAddTracks': 'Add songs',
    'musicPlaylistRemoveTrack': 'Remove from playlist',
    'musicPlaylistTrackUnavailable': 'File unavailable',
    'musicPlaylistAdded': 'Added {count} song(s)',
    'musicPlaylistAlreadyAdded': 'Already in this playlist',
    'musicPlaylistCreateFailed': 'Operation failed: {error}',
    'musicPlaylistSearchHint': 'Search songs, artists or albums',
    'musicPlaylistSearchClear': 'Clear search',
    'musicPlaylistSearchEmpty': 'No matching songs',
    'musicPlaylistSearchEmptyHint': 'Try another keyword in Chinese or English',
    'musicPlaylistSearchCount': 'Found {count} song(s)',
    'musicPlaylistSortTitle': 'Sort by',
    'musicPlaylistSortCurrent': 'Sort: {mode}',
    'musicPlaylistSortPlaylistOrder': 'Playlist order',
    'musicPlaylistSortTitleInitial': 'Title initial A–Z',
    'musicPlaylistSortArtist': 'Artist A–Z',
    'musicPlaylistSortAlbum': 'Album A–Z',
    'musicPlaylistSortDurationShort': 'Duration short–long',
    'musicPlaylistSortDurationLong': 'Duration long–short',
    'musicPlaylistSortRecentlyAdded': 'Recently added (library)',
    'musicLibraryFavoriteOn': 'Add to favorites',
    'musicLibraryFavoriteOff': 'Remove from favorites',
    'musicPlaylistNotFound': 'Playlist not found',
    'musicEqualizerTitle': 'Equalizer',
    'musicEqualizerEnable': 'Enable equalizer',
    'musicEqualizerUnavailable': 'Equalizer is not supported on this device',
    'musicEqualizerLoading': 'Loading…',
    'musicEqualizerReset': 'Reset',
    'musicEqualizerClose': 'Close',
    'musicEqualizerPresetFlat': 'Flat',
    'musicEqualizerPresetPop': 'Pop',
    'musicEqualizerPresetRock': 'Rock',
    'musicEqualizerPresetClassical': 'Classical',
    'musicEqualizerPresetVocal': 'Vocal',
    'musicEqualizerPresetBass': 'Bass boost',
    'musicEqualizerPresetCustom': 'Custom',
    'musicEqualizerBandHz': '{hz} Hz',
    'musicEqualizerDb': '{value} dB',
    'musicSpectrumTitle': 'Spectrum',
    'musicSpectrumEnable': 'Show spectrum',
    'musicSpectrumPermissionNote':
        'Showing the spectrum needs microphone access. It only analyzes the music being played; nothing is recorded or saved.',
    'musicSpectrumRequesting': 'Waiting for permission…',
    'musicSpectrumPermissionDenied':
        'Microphone permission was denied. Enable it in system settings to show the spectrum.',
    'musicSpectrumUnavailable': 'Spectrum is not supported on this device',
    'musicNowPlayingTitle': 'Now Playing',
    'musicNowPlayingOpen': 'Open player',
    'musicNowPlayingClose': 'Back',
    'musicNowPlayingBackground': 'Background',
    'musicNowPlayingBackgroundTitle': 'Playback background',
    'musicNowPlayingBackgroundAurora': 'Aurora',
    'musicNowPlayingBackgroundDusk': 'Dusk',
    'musicNowPlayingBackgroundOcean': 'Ocean',
    'musicNowPlayingAppearanceTitle': 'Playback appearance',
    'musicNowPlayingBackgroundForest': 'Forest',
    'musicNowPlayingBackgroundSunset': 'Sunset',
    'musicNowPlayingBackgroundMidnight': 'Midnight',
    'musicNowPlayingBackgroundSakura': 'Sakura',
    'musicNowPlayingBackgroundMist': 'Mist',
    'musicPlaybackStyleTitle': 'Playback style',
    'musicPlaybackStyleHint':
        'Immersive with background & spectrum, Classic with cover, Minimal in black',
    'musicPlaybackStyleImmersive': 'Immersive',
    'musicPlaybackStyleClassic': 'Classic cover',
    'musicPlaybackStyleMinimal': 'Minimal dark',
    'musicPlaybackStyleMinimalBackgroundNote':
        'Backgrounds are hidden in Minimal dark; switch to another playback style to use them',
    'musicNowPlayingBackgroundCover': 'Track cover',
    'musicNowPlayingBackgroundCustom': 'Choose image…',
    'musicNowPlayingBackgroundPickFailed': 'Could not read the selected image',
    'musicNowPlayingBackgroundTooLarge': 'Image is too large (8 MB max)',
    'musicNowPlayingBackgroundBlurNote':
        'Lyrics background transparency > 0: a blurred album cover layer is overlaid; the selected background shows fully at 0%',
    'musicNowPlayingStyleTitle': 'Lyrics style',
    'musicNowPlayingStyleFont': 'Font',
    'musicNowPlayingStyleFontSystem': 'System',
    'musicNowPlayingStyleFontSerif': 'Serif',
    'musicNowPlayingStyleFontMono': 'Monospace',
    'musicNowPlayingStyleAlign': 'Alignment',
    'musicNowPlayingStyleAlignLeft': 'Left',
    'musicNowPlayingStyleAlignCenter': 'Center',
    'musicNowPlayingStyleAlignRight': 'Right',
    'musicNowPlayingStyleFontSize': 'Font size',
    'musicNowPlayingStyleSizeSmall': 'Small',
    'musicNowPlayingStyleSizeMedium': 'Standard',
    'musicNowPlayingStyleSizeLarge': 'Large',
    'musicNowPlayingStyleBaseColor': 'Lyrics color',
    'musicNowPlayingStyleHighlightColor': 'Highlight color',
    'musicNowPlayingStyleKaraoke': 'Karaoke gradient',
    'musicNowPlayingStyleKaraokeHint':
        'Fills the current line from left to right',
    'musicNowPlayingStyleBackground': 'Background transparency',
    'musicNowPlayingStyleBackgroundHint':
        'Higher values reveal a blurred album cover backdrop (or the current background when there is no cover)',
    'musicNowPlayingStyleReset': 'Reset',
    'musicNowPlayingNoLyricsHint':
        'No lyrics yet. Import an .lrc file to show them here in full screen.',
    'musicNowPlayingColorAuto': 'Theme',
    'musicNowPlayingColorWhite': 'White',
    'musicNowPlayingColorPink': 'Pink',
    'musicNowPlayingColorRed': 'Red',
    'musicNowPlayingColorOrange': 'Orange',
    'musicNowPlayingColorYellow': 'Yellow',
    'musicNowPlayingColorGreen': 'Green',
    'musicNowPlayingColorCyan': 'Cyan',
    'musicNowPlayingColorBlue': 'Blue',
    'musicNowPlayingColorPurple': 'Purple',
    'musicDesktopLyricsTitle': 'Desktop lyrics',
    'musicDesktopLyricsEnabled': 'Desktop lyrics on',
    'musicDesktopLyricsDisabled': 'Desktop lyrics off',
    'musicDesktopLyricsPermissionNeeded':
        'Allow "display over other apps" in system settings to enable desktop lyrics',
    'musicDesktopLyricsPermissionDenied':
        'Overlay permission was denied; desktop lyrics not enabled',
    'musicDesktopLyricsUnsupported':
        'Desktop lyrics are not supported on this device',
    'musicDesktopLyricsFailed': 'Could not enable desktop lyrics',
    'musicSpectrumFormLabel': 'Style',
    'musicSpectrumFormNeonBars': 'Neon bars',
    'musicSpectrumFormClassicMirror': 'Classic mirror',
    'musicSpectrumFormDotMatrix': 'Dot matrix',
    'musicSpectrumFormFlowWave': 'Flow wave',
    'musicSpectrumFormRadialAurora': 'Radial aurora',
    'musicSpectrumColorLabel': 'Palette',
    'musicSpectrumColorTheme': 'Theme',
    'musicSpectrumColorNeon': 'Neon',
    'musicSpectrumColorRainbow': 'Rainbow',
    'musicSpectrumColorAurora': 'Aurora',
    'musicSpectrumColorCover': 'Cover',
    'musicDesktopLyricsStyleTitle': 'Desktop lyrics style',
    'musicDesktopLyricsStyleOpen': 'Desktop lyrics style…',
    'musicDesktopLyricsStyleHint':
        'Shared by desktop overlay, top capsule and status bar lyrics: size, colors, gradient and line count, separate from fullscreen lyrics; status bar width and position are adjusted under Display mode.',
    'musicDesktopLyricsModeTitle': 'Display mode',
    'musicDesktopLyricsModePanel': 'Desktop overlay',
    'musicDesktopLyricsModeCapsule': 'Top capsule',
    'musicDesktopLyricsModeHint':
        'All three modes share the overlay permission and style below. The desktop overlay is draggable, the top capsule sits under the status bar (island style), and status bar lyrics are a transparent strip over the status bar area; all show across apps, and the capsule expands or collapses on tap.',
    'musicDesktopLyricsModeDisabledHint':
        'Desktop lyrics are off. Pick a display mode, then tap “Desktop lyrics” in the fullscreen player’s top bar to turn it on.',
    'musicDesktopLyricsModeStatusBar': 'Status bar lyrics',
    'musicDesktopLyricsStatusBarLayoutTitle': 'Status bar lyrics layout',
    'musicDesktopLyricsStatusBarHint':
        'A transparent text strip floats over the status bar area. Adjust position and width to avoid the clock, icons and cutout; touches pass through so the notification shade still works.',
    'musicDesktopLyricsStatusBarWidth': 'Width',
    'musicDesktopLyricsStatusBarHorizontal': 'Horizontal position',
    'musicDesktopLyricsStatusBarVertical': 'Vertical position',
    'musicDesktopLyricsStatusBarFallback':
        'If the system status bar hides the lyrics or they are hard to read, switch to the top capsule as a fallback.',
    'musicDesktopLyricsStatusBarFallbackAction': 'Use top capsule',
    'musicDesktopLyricsFontSize': 'Font size',
    'musicDesktopLyricsFontSizeValue': '{size} sp',
    'musicDesktopLyricsGradientEndColor': 'Gradient end color',
    'musicDesktopLyricsGradientHint':
        'Defaults to the highlight color; choose another color for a karaoke gradient fill',
    'musicDesktopLyricsKaraoke': 'Karaoke fill',
    'musicDesktopLyricsKaraokeHint':
        'Fills the current line from left to right; when off, the whole line uses the highlight color',
    'musicDesktopLyricsLineCount': 'Lyric lines',
    'musicDesktopLyricsLineCountValue': '{count} line(s)',
    'musicDesktopLyricsPosition': 'Position',
    'musicDesktopLyricsPositionTop': 'Top',
    'musicDesktopLyricsPositionCenter': 'Center',
    'musicDesktopLyricsPositionBottom': 'Bottom',
    'musicDesktopLyricsPositionHint':
        'Changing position re-anchors the desktop overlay; you can still drag to fine-tune. The top capsule stays centered and status bar lyrics use their own position, so neither is affected.',
    'musicDesktopLyricsReset': 'Reset',
    'musicVinylDiscTitle': 'Vinyl record view',
    'musicVinylDiscHint':
        'Shows a spinning record on fullscreen playback; tap the record or empty area to switch to lyrics',
    'musicVinylShowLyrics': 'Show lyrics',
    'musicVinylShowRecord': 'Show record',
  };
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'en';

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(AppLocalizations.forLocale(locale));

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
