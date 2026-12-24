import 'dart:async';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import 'music_appearance.dart';
import 'music_library_store.dart';
import 'music_lyrics.dart';
import 'music_lyrics_store.dart';
import 'music_player.dart';
import 'platform_channel.dart';

/// Method channel of the native desktop lyrics overlay plugin.
const String kMusicDesktopLyricsChannel = 'fqapp/music_desktop_lyrics';

/// Event channel delivering native `closed` events from the overlay.
const String kMusicDesktopLyricsEventsChannel =
    'fqapp/music_desktop_lyrics/events';

/// Outcome of a desktop lyrics toggle / enable attempt.
enum MusicDesktopLyricsOutcome {
  enabled,
  disabled,
  permissionRequired,
  permissionDenied,
  unsupported,
  failed,
}

/// Display modes shared by the desktop lyrics overlay: floating panel, top
/// capsule or transparent status-bar text strip.
enum MusicDesktopLyricsMode { panel, capsule, statusBar }

/// Maps a persisted `mode` value to [MusicDesktopLyricsMode].
///
/// Matches strictly (no trim, no case folding): `'statusBar'` / `'statusbar'`
/// selects the status-bar strip, `'capsule'` the top capsule; missing or
/// unknown values fall back to [MusicDesktopLyricsMode.panel].
MusicDesktopLyricsMode musicDesktopLyricsModeFromName(Object? raw) {
  if (raw == 'statusBar' || raw == 'statusbar') {
    return MusicDesktopLyricsMode.statusBar;
  }
  if (raw == 'capsule') return MusicDesktopLyricsMode.capsule;
  return MusicDesktopLyricsMode.panel;
}

/// Facade for the native desktop lyrics overlay.
abstract class MusicDesktopLyrics {
  /// Whether the desktop lyrics overlay is currently enabled.
  ValueListenable<bool> get enabled;

  /// Currently selected display mode.
  ValueListenable<MusicDesktopLyricsMode> get mode;

  /// Restores persisted state and subscribes to player/library changes.
  Future<void> attach();

  /// Toggles the overlay, requesting the overlay permission when needed.
  Future<MusicDesktopLyricsOutcome> toggle();

  /// Switches between the panel overlay, top capsule and status-bar strip.
  ///
  /// Persists the preference even while disabled (without enabling the
  /// overlay). When already enabled, hides the old window and re-shows with
  /// the new mode.
  Future<MusicDesktopLyricsOutcome> setDisplayMode(MusicDesktopLyricsMode mode);

  /// Enables the overlay after the user returned from the permission screen.
  Future<MusicDesktopLyricsOutcome> enableAfterPermission();

  /// Disables the overlay, persists the choice and hides the native view.
  Future<void> disable();

  /// Releases listeners and hides the overlay if it is still shown.
  void dispose();
}

/// Maps a [MusicLyricColor] to an ARGB int using the fullscreen page palette.
///
/// [MusicLyricColor.auto] uses translucent white (`0x8FFFFFFF`) for base text
/// and opaque white (`0xFFFFFFFF`) for highlighted text.
int desktopLyricsColorArgb(MusicLyricColor color, {bool highlight = false}) {
  switch (color) {
    case MusicLyricColor.auto:
      return highlight ? 0xFFFFFFFF : 0x8FFFFFFF;
    case MusicLyricColor.white:
      return 0xFFFFFFFF;
    case MusicLyricColor.pink:
      return 0xFFFF8FB1;
    case MusicLyricColor.red:
      return 0xFFFF6B6B;
    case MusicLyricColor.orange:
      return 0xFFFFB067;
    case MusicLyricColor.yellow:
      return 0xFFFFE36E;
    case MusicLyricColor.green:
      return 0xFF7DE2A0;
    case MusicLyricColor.cyan:
      return 0xFF62E0E6;
    case MusicLyricColor.blue:
      return 0xFF7FB5FF;
    case MusicLyricColor.purple:
      return 0xFFB99CFF;
  }
}

/// Logical font size (sp) for the fullscreen lyrics font-size preset.
///
/// Desktop lyrics now carry their own [MusicDesktopLyricsStyle.fontSize]
/// (default 20sp) and no longer derive their size from this mapping; kept as
/// the reference scale shared with the fullscreen page.
double desktopLyricsFontSizeSp(MusicLyricFontSize size) {
  switch (size) {
    case MusicLyricFontSize.small:
      return 17.0;
    case MusicLyricFontSize.medium:
      return 20.0;
    case MusicLyricFontSize.large:
      return 24.0;
  }
}

/// Builds the `style` map of the native `show` payload from the independent
/// desktop lyrics style.
///
/// [MusicDesktopLyricsStyle.gradientEndColor] == [MusicLyricColor.auto]
/// follows [MusicDesktopLyricsStyle.highlightColor] so the native side sees
/// identical start/end colors and paints a solid highlight.
Map<String, dynamic> buildDesktopLyricsStyle(MusicDesktopLyricsStyle style) {
  final highlightColor = desktopLyricsColorArgb(
    style.highlightColor,
    highlight: true,
  );
  final highlightEndColor = style.gradientEndColor == MusicLyricColor.auto
      ? highlightColor
      : desktopLyricsColorArgb(style.gradientEndColor, highlight: true);
  return <String, dynamic>{
    'baseColor': desktopLyricsColorArgb(style.baseColor),
    'highlightColor': highlightColor,
    'highlightEndColor': highlightEndColor,
    'fontSize': normalizeMusicDesktopLyricsFontSize(style.fontSize),
    'karaokeGradient': style.karaokeGradient,
    'lineCount': normalizeMusicDesktopLyricsLineCount(style.lineCount),
    'position': style.position.name,
    'statusBarWidthFraction': normalizeMusicDesktopLyricsStatusBarWidthFraction(
      style.statusBarWidthFraction,
    ),
    'statusBarHorizontalOffset':
        normalizeMusicDesktopLyricsStatusBarHorizontalOffset(
          style.statusBarHorizontalOffset,
        ),
    'statusBarVerticalOffset':
        normalizeMusicDesktopLyricsStatusBarVerticalOffset(
          style.statusBarVerticalOffset,
        ),
  };
}

int _lineFallbackEndMs(LrcLine line, Duration? trackDuration) {
  final startMs = line.timestamp.inMilliseconds;
  final endMs = karaokeLineEnd(
    lineStart: line.timestamp,
    lineEnd: line.wordEnd,
    trackDuration: trackDuration,
    charCount: line.text.characters.length,
  ).inMilliseconds;
  return endMs > startMs ? endMs : startMs + 1;
}

/// Builds the payload sent to the native `show` method.
///
/// Only non-empty, timed lines are included. Non-synced or empty documents
/// produce `lines: []` so the overlay falls back to the track title/subtitle.
/// [mode] selects the native panel overlay, top capsule or status-bar strip
/// (`'mode'`).
Map<String, dynamic> buildDesktopLyricsPayload({
  required LrcDocument? document,
  required MusicTrack? track,
  required Duration position,
  required bool playing,
  required MusicDesktopLyricsStyle style,
  MusicDesktopLyricsMode mode = MusicDesktopLyricsMode.panel,
}) {
  final nonEmpty = <LrcLine>[
    if (document != null && document.synced)
      for (final line in document.lines)
        if (line.text.trim().isNotEmpty) line,
  ];
  final trackDurationMs = track != null && track.durationMs > 0
      ? track.durationMs
      : 0;
  final trackDuration = trackDurationMs > 0
      ? Duration(milliseconds: trackDurationMs)
      : null;
  final lines = <Map<String, dynamic>>[];
  for (var i = 0; i < nonEmpty.length; i++) {
    final line = nonEmpty[i];
    final startMs = line.timestamp.inMilliseconds;
    int endMs;
    if (i + 1 < nonEmpty.length) {
      final nextMs = nonEmpty[i + 1].timestamp.inMilliseconds;
      endMs = nextMs > startMs
          ? nextMs
          : _lineFallbackEndMs(line, trackDuration);
    } else if (trackDurationMs > startMs) {
      endMs = trackDurationMs;
    } else {
      endMs = _lineFallbackEndMs(line, trackDuration);
    }
    if (endMs <= startMs) endMs = startMs + 1;

    final words = <Map<String, dynamic>>[];
    for (var w = 0; w < line.words.length; w++) {
      final word = line.words[w];
      final wordStartMs = word.timestamp.inMilliseconds;
      final int wordEndMs;
      if (w + 1 < line.words.length) {
        final nextMs = line.words[w + 1].timestamp.inMilliseconds;
        wordEndMs = nextMs > wordStartMs ? nextMs : wordStartMs + 100;
      } else {
        final rawEndMs =
            (line.wordEnd ?? Duration(milliseconds: endMs)).inMilliseconds;
        wordEndMs = rawEndMs > wordStartMs ? rawEndMs : wordStartMs + 100;
      }
      words.add(<String, dynamic>{
        'startMs': wordStartMs,
        'endMs': wordEndMs,
        'text': word.text,
      });
    }
    lines.add(<String, dynamic>{
      'timeMs': startMs,
      'endMs': endMs,
      'text': line.text,
      'words': words,
    });
  }
  return <String, dynamic>{
    'lines': lines,
    'positionMs': position.inMilliseconds,
    'playing': playing,
    'fallbackTitle': track?.title ?? '',
    'fallbackSubtitle': track?.subtitle ?? '',
    'style': buildDesktopLyricsStyle(style),
    'mode': mode.name,
  };
}

/// Builds the payload sent to the native `update` method.
Map<String, dynamic> buildDesktopLyricsUpdate({
  required Duration position,
  required bool playing,
}) => <String, dynamic>{
  'positionMs': position.inMilliseconds,
  'playing': playing,
};

/// Desktop lyrics state machine backed by `fqapp/music_desktop_lyrics`.
///
/// No public method throws: channel failures and missing plugins degrade to
/// [MusicDesktopLyricsOutcome.failed] / [MusicDesktopLyricsOutcome.unsupported]
/// and leave the persisted state consistent. All operations that mutate the
/// native overlay state run through one serial queue so `show` / `hide` calls
/// can never interleave across toggle, disable, track changes or native close.
class MusicDesktopLyricsController implements MusicDesktopLyrics {
  MusicDesktopLyricsController({
    required this._player,
    required this._lyricsStore,
    required this._library,
    required this._appearance,
    AppMethodChannel? channel,
    AppEventChannel? events,
  }) : _channel = channel ?? const AppMethodChannel(kMusicDesktopLyricsChannel),
       _events =
           events ?? const AppEventChannel(kMusicDesktopLyricsEventsChannel);

  static final MusicDesktopLyricsController instance =
      MusicDesktopLyricsController(
        player: MusicPlayer.instance,
        lyricsStore: MusicLyricsStore.instance,
        library: MusicLibraryStore.instance,
        appearance: MusicAppearanceStore.instance,
      );

  final MusicPlayer _player;
  final MusicLyricsStore _lyricsStore;
  final MusicLibraryStore _library;
  final MusicAppearanceStore _appearance;
  final AppMethodChannel _channel;
  final AppEventChannel _events;

  final ValueNotifier<bool> _enabled = ValueNotifier<bool>(false);
  final ValueNotifier<MusicDesktopLyricsMode> _mode =
      ValueNotifier<MusicDesktopLyricsMode>(MusicDesktopLyricsMode.panel);

  StreamSubscription<dynamic>? _eventSubscription;
  Future<void>? _attachFuture;
  Future<void> _queueTail = Future<void>.value();
  bool _attached = false;
  bool _attachCompleted = false;
  bool _disposed = false;
  bool _supported = false;
  bool _shown = false;

  /// 最近一次成功 `show` 的原生样式载荷；用于跳过规范化后未变的桌面样式
  /// 重发（例如字号取整后相同），避免无意义的 `show`。
  Map<String, dynamic>? _shownStyle;
  String? _loadingTrackId;
  String? _loadedTrackId;
  LrcDocument? _document;
  bool _playerListenerAdded = false;
  bool _lyricsListenerAdded = false;
  bool _styleListenerAdded = false;

  @override
  ValueListenable<bool> get enabled => _enabled;

  @override
  ValueListenable<MusicDesktopLyricsMode> get mode => _mode;

  /// Runs [action] after every previously queued overlay operation.
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final previous = _queueTail;
    final completer = Completer<T>();
    _queueTail = () async {
      try {
        await previous;
      } catch (_) {
        // 前序任务已各自吞错；这里仅防御。
      }
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (error, stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      }
    }();
    return completer.future;
  }

  void _schedule(Future<void> Function() action) {
    unawaited(
      _enqueue<void>(() async {
        try {
          await action();
        } catch (_) {
          // 后台监听与清理任务永不向 Zone 抛错。
        }
      }),
    );
  }

  Future<MusicDesktopLyricsOutcome> _enqueueOutcome(
    Future<MusicDesktopLyricsOutcome> Function() action,
  ) {
    return _enqueue<MusicDesktopLyricsOutcome>(() async {
      try {
        return await action();
      } catch (_) {
        return MusicDesktopLyricsOutcome.failed;
      }
    });
  }

  @override
  Future<void> attach() {
    if (_disposed) return Future<void>.value();
    final existing = _attachFuture;
    if (existing != null) return existing;
    final future = _attachInternal();
    _attachFuture = future;
    return future;
  }

  Future<void> _attachInternal() async {
    if (_disposed) return;
    _attached = true;
    try {
      _supported = await _querySupported();
      if (_disposed) return;
      var savedEnabled = false;
      var savedMode = MusicDesktopLyricsMode.panel;
      try {
        final config = _library.desktopLyricsConfig();
        savedEnabled = config?['enabled'] == true;
        savedMode = musicDesktopLyricsModeFromName(config?['mode']);
      } catch (_) {
        savedEnabled = false;
        savedMode = MusicDesktopLyricsMode.panel;
      }
      // 先恢复显示方式：即使 enabled=false 或后续因 unsupported/无权限清理
      // enabled，也要保留用户上次选择的模式。
      _setMode(savedMode);
      if (!_supported) {
        // 平台不支持（含测试/非 Android 无插件）时不订阅原生事件通道，
        // 避免 MissingPluginException 泄漏到调用方 Zone；仅清理已保存的开启态。
        if (savedEnabled) await _persistEnabled(false);
        return;
      }
      if (_disposed) return;
      try {
        _eventSubscription = _events.receiveBroadcastStream().listen(
          _onNativeEvent,
          onError: (Object _) {},
        );
      } catch (_) {
        // 原生事件通道不可用（如非 Android 平台/测试）时忽略事件。
      }
      try {
        _player.addListener(_onPlayerChanged);
        _playerListenerAdded = true;
      } catch (_) {
        // 监听注册失败不影响其他能力。
      }
      try {
        _lyricsStore.changes.addListener(_onLyricsChanged);
        _lyricsListenerAdded = true;
      } catch (_) {
        // 监听注册失败不影响其他能力。
      }
      try {
        // 仅监听独立的桌面歌词样式；全屏歌词面板样式（字体/字号/颜色/对齐/
        // 背景透明度）变化不会触发原生 show。
        _appearance.desktopLyricsStyle.addListener(_onStyleChanged);
        _styleListenerAdded = true;
      } catch (_) {
        // 监听注册失败不影响其他能力。
      }
      if (!savedEnabled) return;
      final hasPermission = await _queryHasPermission();
      if (_disposed) return;
      if (!hasPermission) {
        await _persistEnabled(false);
        return;
      }
      await _enqueueOutcome(_activateInternal);
    } finally {
      _attachCompleted = true;
    }
  }

  Future<void> _waitForAttach() async {
    if (_attachCompleted) return;
    final future = _attachFuture;
    if (future == null) return;
    try {
      await future;
    } catch (_) {
      // attach 内部已吞错，这里仅防御。
    }
  }

  Future<bool> _querySupported() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('isSupported');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _queryHasPermission() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('hasPermission');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _requestPermission() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('requestPermission');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _invokeShow(Map<String, dynamic> payload) async {
    try {
      final result = await _channel.invokeMethod<dynamic>('show', payload);
      return result == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _invokeHide() async {
    try {
      await _channel.invokeMethod<dynamic>('hide');
    } catch (_) {
      // 隐藏失败（含 MissingPluginException）吞掉。
    }
  }

  Future<void> _invokeUpdate() async {
    try {
      await _channel.invokeMethod<dynamic>(
        'update',
        buildDesktopLyricsUpdate(
          position: _safePosition(),
          playing: _safePlaying(),
        ),
      );
    } catch (_) {
      // 更新失败吞掉，下次播放变化或重载时再同步。
    }
  }

  Future<void> _persistEnabled(bool value) async {
    try {
      await _library.saveDesktopLyricsConfig(<String, dynamic>{
        'enabled': value,
        'mode': _safeMode().name,
      });
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  MusicTrack? _safeCurrentTrack() {
    try {
      return _player.current;
    } catch (_) {
      return null;
    }
  }

  Duration _safePosition() {
    try {
      return _player.position;
    } catch (_) {
      return Duration.zero;
    }
  }

  bool _safePlaying() {
    try {
      return _player.playing;
    } catch (_) {
      return false;
    }
  }

  MusicDesktopLyricsStyle _safeStyle() {
    try {
      return _appearance.desktopLyricsStyle.value;
    } catch (_) {
      return const MusicDesktopLyricsStyle();
    }
  }

  MusicDesktopLyricsMode _safeMode() {
    try {
      return _mode.value;
    } catch (_) {
      return MusicDesktopLyricsMode.panel;
    }
  }

  void _setEnabled(bool value) {
    if (_disposed) return;
    try {
      if (_enabled.value != value) _enabled.value = value;
    } catch (_) {
      // 通知器不可用时忽略。
    }
  }

  void _setMode(MusicDesktopLyricsMode value) {
    if (_disposed) return;
    try {
      if (_mode.value != value) _mode.value = value;
    } catch (_) {
      // 通知器不可用时忽略。
    }
  }

  Map<String, dynamic> _payloadFor(LrcDocument? document, MusicTrack track) =>
      buildDesktopLyricsPayload(
        document: document,
        track: track,
        position: _safePosition(),
        playing: _safePlaying(),
        style: _safeStyle(),
        mode: _safeMode(),
      );

  void _clearLoading(String trackId) {
    if (_loadingTrackId == trackId) _loadingTrackId = null;
  }

  /// Sends `show` and re-validates the world after the call returns.
  ///
  /// - disposed → hide immediately (covers an in-flight show leaving a ghost).
  /// - current track cleared → hide and clear loaded state.
  /// - current track switched → commit nothing and do not hide the new window;
  ///   the queued follow-up sync handles the newest track.
  Future<_ShowStatus> _showTrackPayload(
    MusicTrack track,
    LrcDocument? document, {
    String? loadingTrackId,
  }) async {
    final payload = _payloadFor(document, track);
    final rawStyle = payload['style'];
    final shownStyle = rawStyle is Map
        ? Map<String, dynamic>.from(rawStyle)
        : null;
    final ok = await _invokeShow(payload);
    if (ok) _shownStyle = shownStyle;
    if (_disposed) {
      _shown = false;
      if (loadingTrackId != null) _clearLoading(loadingTrackId);
      await _invokeHide();
      return _ShowStatus.disposed;
    }
    final current = _safeCurrentTrack();
    if (current == null) {
      _shown = false;
      _loadedTrackId = null;
      _document = null;
      if (loadingTrackId != null) _clearLoading(loadingTrackId);
      await _invokeHide();
      return _ShowStatus.noTrack;
    }
    if (current.id != track.id) {
      if (loadingTrackId != null) _clearLoading(loadingTrackId);
      return _ShowStatus.stale;
    }
    if (loadingTrackId != null) _clearLoading(loadingTrackId);
    return ok ? _ShowStatus.shown : _ShowStatus.failed;
  }

  /// Enables the overlay after callers already verified support & permission.
  Future<MusicDesktopLyricsOutcome> _activateInternal() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    while (!_disposed) {
      final track = _safeCurrentTrack();
      if (track == null) {
        _loadingTrackId = null;
        _loadedTrackId = null;
        _document = null;
        _shown = false;
        _setEnabled(true);
        await _persistEnabled(true);
        if (_disposed) return MusicDesktopLyricsOutcome.failed;
        return MusicDesktopLyricsOutcome.enabled;
      }
      final trackId = track.id;
      _loadingTrackId = trackId;
      _loadedTrackId = null;
      _document = null;
      LrcDocument? document;
      try {
        document = await _lyricsStore.load(track);
      } catch (_) {
        document = null;
      }
      if (_disposed) {
        _clearLoading(trackId);
        return MusicDesktopLyricsOutcome.failed;
      }
      final afterLoad = _safeCurrentTrack();
      if (afterLoad == null) {
        _clearLoading(trackId);
        _loadedTrackId = null;
        _document = null;
        _shown = false;
        _setEnabled(true);
        await _persistEnabled(true);
        if (_disposed) return MusicDesktopLyricsOutcome.failed;
        return MusicDesktopLyricsOutcome.enabled;
      }
      if (afterLoad.id != trackId) {
        _clearLoading(trackId);
        continue;
      }
      final status = await _showTrackPayload(
        track,
        document,
        loadingTrackId: trackId,
      );
      switch (status) {
        case _ShowStatus.disposed:
          return MusicDesktopLyricsOutcome.failed;
        case _ShowStatus.noTrack:
          if (_disposed) return MusicDesktopLyricsOutcome.failed;
          _setEnabled(true);
          await _persistEnabled(true);
          if (_disposed) return MusicDesktopLyricsOutcome.failed;
          return MusicDesktopLyricsOutcome.enabled;
        case _ShowStatus.stale:
          // 加载/展示期间切歌：不提交旧曲目结果，也不 hide，直接跟随最新曲目。
          continue;
        case _ShowStatus.failed:
          _loadedTrackId = null;
          _document = null;
          _shown = false;
          _setEnabled(false);
          await _persistEnabled(false);
          if (_disposed) return MusicDesktopLyricsOutcome.failed;
          return MusicDesktopLyricsOutcome.failed;
        case _ShowStatus.shown:
          if (_disposed) {
            await _invokeHide();
            return MusicDesktopLyricsOutcome.failed;
          }
          _loadedTrackId = trackId;
          _document = document;
          _shown = true;
          _setEnabled(true);
          await _persistEnabled(true);
          if (_disposed) return MusicDesktopLyricsOutcome.failed;
          return MusicDesktopLyricsOutcome.enabled;
      }
    }
    return MusicDesktopLyricsOutcome.failed;
  }

  Future<MusicDesktopLyricsOutcome> _enableInternal() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    final supported = _attached ? _supported : await _querySupported();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    _supported = supported;
    if (!supported) return MusicDesktopLyricsOutcome.unsupported;
    final hasPermission = await _queryHasPermission();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    if (!hasPermission) {
      final requested = await _requestPermission();
      if (_disposed) return MusicDesktopLyricsOutcome.failed;
      return requested
          ? MusicDesktopLyricsOutcome.permissionRequired
          : MusicDesktopLyricsOutcome.failed;
    }
    return _activateInternal();
  }

  Future<MusicDesktopLyricsOutcome> _toggleInternal() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    if (_enabled.value) {
      await _disableInternal();
      return MusicDesktopLyricsOutcome.disabled;
    }
    return _enableInternal();
  }

  Future<MusicDesktopLyricsOutcome> _enableAfterPermissionInternal() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    if (_enabled.value) return MusicDesktopLyricsOutcome.enabled;
    final supported = _attached ? _supported : await _querySupported();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    _supported = supported;
    if (!supported) return MusicDesktopLyricsOutcome.unsupported;
    final hasPermission = await _queryHasPermission();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    if (!hasPermission) return MusicDesktopLyricsOutcome.permissionDenied;
    return _activateInternal();
  }

  @override
  Future<MusicDesktopLyricsOutcome> toggle() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    await _waitForAttach();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    return _enqueueOutcome(_toggleInternal);
  }

  @override
  Future<MusicDesktopLyricsOutcome> enableAfterPermission() async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    await _waitForAttach();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    return _enqueueOutcome(_enableAfterPermissionInternal);
  }

  @override
  Future<MusicDesktopLyricsOutcome> setDisplayMode(
    MusicDesktopLyricsMode mode,
  ) async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    if (_attachFuture == null) {
      // attach 尚未开始：先恢复持久化状态（含 saved enabled），避免按默认
      // disabled 覆盖存储里的 enabled=true。
      try {
        await attach();
      } catch (_) {
        // attach 内部已吞错，这里仅防御。
      }
    } else {
      await _waitForAttach();
    }
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    return _enqueueOutcome(() => _setDisplayModeInternal(mode));
  }

  Future<MusicDesktopLyricsOutcome> _setDisplayModeInternal(
    MusicDesktopLyricsMode mode,
  ) async {
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    final previous = _mode.value;
    if (previous == mode) {
      // 同模式：仅按当前开关状态持久化（保留 mode），不重发 show/hide。
      final enabled = _enabled.value;
      await _persistEnabled(enabled);
      if (_disposed) return MusicDesktopLyricsOutcome.failed;
      return enabled
          ? MusicDesktopLyricsOutcome.enabled
          : MusicDesktopLyricsOutcome.disabled;
    }
    _setMode(mode);
    if (!_enabled.value) {
      // 关闭态只记录偏好：不请求权限、不自动开启、不 show。
      await _persistEnabled(false);
      if (_disposed) return MusicDesktopLyricsOutcome.failed;
      return MusicDesktopLyricsOutcome.disabled;
    }
    // 已开启且切换模式：清空缓存状态并隐藏旧窗口，再按新模式重新加载/显示。
    _loadingTrackId = null;
    _loadedTrackId = null;
    _document = null;
    _shown = false;
    _shownStyle = null;
    await _invokeHide();
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    return _activateInternal();
  }

  Future<void> _disableInternal() async {
    if (_disposed) return;
    _loadingTrackId = null;
    _loadedTrackId = null;
    _document = null;
    _shown = false;
    _setEnabled(false);
    await _persistEnabled(false);
    if (_disposed) return;
    await _invokeHide();
  }

  @override
  Future<void> disable() {
    if (_disposed) return Future<void>.value();
    return _enqueue<void>(() async {
      try {
        await _disableInternal();
      } catch (_) {
        // disable 永不抛错。
      }
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _loadingTrackId = null;
    _shown = false;
    if (_playerListenerAdded) {
      _playerListenerAdded = false;
      try {
        _player.removeListener(_onPlayerChanged);
      } catch (_) {}
    }
    if (_lyricsListenerAdded) {
      _lyricsListenerAdded = false;
      try {
        _lyricsStore.changes.removeListener(_onLyricsChanged);
      } catch (_) {}
    }
    if (_styleListenerAdded) {
      _styleListenerAdded = false;
      try {
        _appearance.desktopLyricsStyle.removeListener(_onStyleChanged);
      } catch (_) {}
    }
    final subscription = _eventSubscription;
    _eventSubscription = null;
    if (subscription != null) {
      unawaited(_cancelSubscription(subscription));
    }
    // 强制 hide 排在队列末尾：即使当前 _shown=false 也可能有在途 show 或旧状态。
    _schedule(() async {
      await _invokeHide();
    });
    try {
      _enabled.dispose();
    } catch (_) {}
    try {
      _mode.dispose();
    } catch (_) {}
  }

  Future<void> _cancelSubscription(
    StreamSubscription<dynamic> subscription,
  ) async {
    try {
      await subscription.cancel();
    } catch (_) {}
  }

  void _onNativeEvent(dynamic raw) {
    if (_disposed) return;
    try {
      if (raw is Map && raw['type'] == 'closed') {
        _schedule(_handleNativeClosedInternal);
      }
    } catch (_) {
      // 畸形事件忽略。
    }
  }

  Future<void> _handleNativeClosedInternal() async {
    if (_disposed) return;
    _loadingTrackId = null;
    _loadedTrackId = null;
    _document = null;
    _shown = false;
    _setEnabled(false);
    await _invokeHide();
    await _persistEnabled(false);
  }

  void _onPlayerChanged() {
    if (_disposed || !_enabled.value) return;
    _schedule(_handlePlayerChangedInternal);
  }

  Future<void> _handlePlayerChangedInternal() async {
    if (_disposed || !_enabled.value) return;
    final track = _safeCurrentTrack();
    if (track == null) {
      _loadingTrackId = null;
      _loadedTrackId = null;
      _document = null;
      _shown = false;
      await _invokeHide();
      return;
    }
    if (_loadedTrackId == track.id) {
      if (!_shown) {
        final status = await _showTrackPayload(track, _document);
        switch (status) {
          case _ShowStatus.disposed:
          case _ShowStatus.noTrack:
          case _ShowStatus.stale:
            return;
          case _ShowStatus.shown:
          case _ShowStatus.failed:
            if (_disposed || !_enabled.value) {
              if (status == _ShowStatus.shown) await _invokeHide();
              return;
            }
            _shown = status == _ShowStatus.shown;
        }
        return;
      }
      await _invokeUpdate();
      return;
    }
    if (_loadingTrackId == track.id) return;
    await _syncTrackInternal(track);
  }

  void _onLyricsChanged() {
    if (_disposed || !_enabled.value) return;
    _schedule(_handleLyricsChangedInternal);
  }

  Future<void> _handleLyricsChangedInternal() async {
    if (_disposed || !_enabled.value) return;
    final track = _safeCurrentTrack();
    if (track == null) {
      _loadingTrackId = null;
      _loadedTrackId = null;
      _document = null;
      _shown = false;
      await _invokeHide();
      return;
    }
    await _syncTrackInternal(track);
  }

  void _onStyleChanged() {
    if (_disposed || !_enabled.value) return;
    _schedule(_handleStyleChangedInternal);
  }

  Future<void> _handleStyleChangedInternal() async {
    if (_disposed || !_enabled.value) return;
    final track = _safeCurrentTrack();
    if (track == null) {
      await _invokeHide();
      return;
    }
    if (_loadedTrackId == track.id) {
      final shownStyle = _shownStyle;
      if (_shown &&
          shownStyle != null &&
          mapEquals(shownStyle, buildDesktopLyricsStyle(_safeStyle()))) {
        // 规范化后的原生桌面载荷未变（例如字号取整后相同）：不重发 show。
        return;
      }
      final status = await _showTrackPayload(track, _document);
      switch (status) {
        case _ShowStatus.disposed:
        case _ShowStatus.noTrack:
        case _ShowStatus.stale:
          return;
        case _ShowStatus.shown:
        case _ShowStatus.failed:
          if (_disposed || !_enabled.value) {
            if (status == _ShowStatus.shown) await _invokeHide();
            return;
          }
          _shown = status == _ShowStatus.shown;
      }
      return;
    }
    if (_loadingTrackId == track.id) return;
    await _syncTrackInternal(track);
  }

  /// Loads lyrics for [track] and (re)shows the full payload.
  Future<void> _syncTrackInternal(MusicTrack track) async {
    if (_disposed || !_enabled.value) return;
    final trackId = track.id;
    _loadingTrackId = trackId;
    _loadedTrackId = null;
    _document = null;
    LrcDocument? document;
    try {
      document = await _lyricsStore.load(track);
    } catch (_) {
      document = null;
    }
    if (_disposed) {
      _clearLoading(trackId);
      return;
    }
    if (!_enabled.value) {
      _clearLoading(trackId);
      return;
    }
    final current = _safeCurrentTrack();
    if (current == null) {
      _clearLoading(trackId);
      _loadedTrackId = null;
      _document = null;
      _shown = false;
      await _invokeHide();
      return;
    }
    if (current.id != trackId) {
      _clearLoading(trackId);
      return;
    }
    final status = await _showTrackPayload(
      track,
      document,
      loadingTrackId: trackId,
    );
    switch (status) {
      case _ShowStatus.disposed:
      case _ShowStatus.noTrack:
      case _ShowStatus.stale:
        return;
      case _ShowStatus.shown:
      case _ShowStatus.failed:
        if (_disposed || !_enabled.value) {
          if (status == _ShowStatus.shown) await _invokeHide();
          return;
        }
        _loadedTrackId = trackId;
        _document = document;
        _shown = status == _ShowStatus.shown;
    }
  }
}

enum _ShowStatus { shown, failed, stale, noTrack, disposed }
