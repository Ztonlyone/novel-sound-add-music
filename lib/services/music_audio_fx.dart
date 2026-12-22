import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';
import 'music_library_store.dart';
import 'platform_channel.dart';

/// One hardware equalizer band exposed by the native audio effect.
@immutable
class EqualizerBand {
  const EqualizerBand({
    required this.index,
    required this.centerHz,
    required this.minMb,
    required this.maxMb,
  });

  /// Band index passed back to native `apply` / used as the level position.
  final int index;

  /// Center frequency in Hz (for example `60.0`, `230.0`, `14000.0`).
  final double centerHz;

  /// Lowest accepted gain in millibels (1 dB = 100 mB).
  final int minMb;

  /// Highest accepted gain in millibels.
  final int maxMb;
}

/// Persisted equalizer configuration.
@immutable
class EqualizerConfig {
  const EqualizerConfig({
    this.enabled = false,
    this.presetId = 'flat',
    this.levelsMb = const <int>[],
  });

  final bool enabled;
  final String presetId;
  final List<int> levelsMb;

  EqualizerConfig copyWith({
    bool? enabled,
    String? presetId,
    List<int>? levelsMb,
  }) => EqualizerConfig(
    enabled: enabled ?? this.enabled,
    presetId: presetId ?? this.presetId,
    levelsMb: List<int>.unmodifiable(levelsMb ?? this.levelsMb),
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'enabled': enabled,
    'presetId': presetId,
    'levelsMb': List<int>.of(levelsMb),
  };

  /// Tolerant parser: non-map input returns null, invalid fields fall back to
  /// defaults so a corrupt stored record can never break the music page.
  static EqualizerConfig? fromMap(Object? raw) {
    if (raw is! Map) return null;
    try {
      final rawPreset = raw['presetId'];
      final trimmedPreset = rawPreset is String ? rawPreset.trim() : '';
      final presetId = kEqualizerPresetOrder.contains(trimmedPreset)
          ? trimmedPreset
          : 'flat';
      final levels = <int>[];
      final rawLevels = raw['levelsMb'];
      if (rawLevels is List) {
        for (final entry in rawLevels) {
          if (entry is! num || !entry.isFinite) continue;
          try {
            levels.add(entry.toInt());
          } catch (_) {
            // 个别平台上超大 double 无法转 int：跳过该条，不影响其余字段。
          }
        }
      }
      return EqualizerConfig(
        enabled: raw['enabled'] == true,
        presetId: presetId,
        levelsMb: List<int>.unmodifiable(levels),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Snapshot exposed to the UI through [MusicAudioFx.state].
@immutable
class EqualizerState {
  const EqualizerState({
    required this.available,
    this.bands = const <EqualizerBand>[],
    this.config = const EqualizerConfig(),
  });

  final bool available;
  final List<EqualizerBand> bands;
  final EqualizerConfig config;

  EqualizerState copyWith({
    bool? available,
    List<EqualizerBand>? bands,
    EqualizerConfig? config,
  }) => EqualizerState(
    available: available ?? this.available,
    bands: List<EqualizerBand>.unmodifiable(bands ?? this.bands),
    config: config ?? this.config,
  );
}

/// A named gain curve over frequency anchors.
///
/// [points] hold `(hz, db)` anchors in ascending Hz order; [levelsFor] maps a
/// device's bands to millibels with piecewise-linear interpolation (values
/// outside the anchor range clamp to the first/last anchor, then each band's
/// hardware range).
@immutable
class EqualizerPreset {
  const EqualizerPreset({required this.id, required this.points});

  final String id;
  final List<({double hz, int db})> points;

  /// Empty [bands] return `const []`. Otherwise each band receives its
  /// interpolated dB value converted to millibels (`(db * 100).round()`) and
  /// clamped to `[band.minMb, band.maxMb]`.
  List<int> levelsFor(List<EqualizerBand> bands) {
    if (bands.isEmpty) return const <int>[];
    final levels = <int>[];
    for (final band in bands) {
      final db = _dbAt(band.centerHz);
      levels.add(_clampToBand((db * 100).round(), band));
    }
    return levels;
  }

  double _dbAt(double hz) {
    if (points.isEmpty) return 0;
    if (hz <= points.first.hz) return points.first.db.toDouble();
    if (hz >= points.last.hz) return points.last.db.toDouble();
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      if (hz >= a.hz && hz <= b.hz) {
        final span = b.hz - a.hz;
        if (span <= 0) return b.db.toDouble();
        return a.db + (b.db - a.db) * (hz - a.hz) / span;
      }
    }
    return points.last.db.toDouble();
  }
}

/// Preset display / selection order, including the `custom` slot.
const List<String> kEqualizerPresetOrder = <String>[
  'flat',
  'pop',
  'rock',
  'classical',
  'vocal',
  'bass',
  'custom',
];

/// Built-in presets (never includes `custom`). Gains are within ±12 dB.
///
/// - `flat`: all zero.
/// - `pop`: light low/high lift with a small 500 Hz dip.
/// - `rock`: V curve (strong lows/highs, gentle mid dip).
/// - `classical`: gentle presence lift with flat mids.
/// - `vocal`: reduced lows, presence lift around 1–4 kHz.
/// - `bass`: strong low boost tapering into a treble cut.
const List<EqualizerPreset> kEqualizerPresets = <EqualizerPreset>[
  EqualizerPreset(
    id: 'flat',
    points: <({double hz, int db})>[
      (hz: 31, db: 0),
      (hz: 62, db: 0),
      (hz: 125, db: 0),
      (hz: 250, db: 0),
      (hz: 500, db: 0),
      (hz: 1000, db: 0),
      (hz: 2000, db: 0),
      (hz: 4000, db: 0),
      (hz: 8000, db: 0),
      (hz: 16000, db: 0),
    ],
  ),
  EqualizerPreset(
    id: 'pop',
    points: <({double hz, int db})>[
      (hz: 31, db: 2),
      (hz: 62, db: 3),
      (hz: 125, db: 2),
      (hz: 250, db: 0),
      (hz: 500, db: -1),
      (hz: 1000, db: 1),
      (hz: 2000, db: 3),
      (hz: 4000, db: 4),
      (hz: 8000, db: 3),
      (hz: 16000, db: 2),
    ],
  ),
  EqualizerPreset(
    id: 'rock',
    points: <({double hz, int db})>[
      (hz: 31, db: 6),
      (hz: 62, db: 5),
      (hz: 125, db: 3),
      (hz: 250, db: 0),
      (hz: 500, db: -1),
      (hz: 1000, db: 1),
      (hz: 2000, db: 3),
      (hz: 4000, db: 5),
      (hz: 8000, db: 6),
      (hz: 16000, db: 5),
    ],
  ),
  EqualizerPreset(
    id: 'classical',
    points: <({double hz, int db})>[
      (hz: 31, db: 2),
      (hz: 62, db: 2),
      (hz: 125, db: 1),
      (hz: 250, db: 0),
      (hz: 500, db: 0),
      (hz: 1000, db: 0),
      (hz: 2000, db: 1),
      (hz: 4000, db: 2),
      (hz: 8000, db: 3),
      (hz: 16000, db: 2),
    ],
  ),
  EqualizerPreset(
    id: 'vocal',
    points: <({double hz, int db})>[
      (hz: 31, db: -3),
      (hz: 62, db: -2),
      (hz: 125, db: -1),
      (hz: 250, db: 1),
      (hz: 500, db: 3),
      (hz: 1000, db: 5),
      (hz: 2000, db: 5),
      (hz: 4000, db: 4),
      (hz: 8000, db: 2),
      (hz: 16000, db: 0),
    ],
  ),
  EqualizerPreset(
    id: 'bass',
    points: <({double hz, int db})>[
      (hz: 31, db: 9),
      (hz: 62, db: 8),
      (hz: 125, db: 6),
      (hz: 250, db: 4),
      (hz: 500, db: 1),
      (hz: 1000, db: 0),
      (hz: 2000, db: -1),
      (hz: 4000, db: -2),
      (hz: 8000, db: -3),
      (hz: 16000, db: -4),
    ],
  ),
];

/// Returns the built-in preset for [id], or null for `custom` / unknown ids.
EqualizerPreset? equalizerPresetForId(String id) {
  for (final preset in kEqualizerPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

int _clampToBand(int mb, EqualizerBand band) {
  final lo = band.minMb <= band.maxMb ? band.minMb : band.maxMb;
  final hi = band.minMb <= band.maxMb ? band.maxMb : band.minMb;
  return mb.clamp(lo, hi).toInt();
}

List<int> _customLevels(List<int> levels, List<EqualizerBand> bands) {
  if (bands.isEmpty) return const <int>[];
  final out = List<int>.filled(bands.length, 0);
  for (var i = 0; i < bands.length; i++) {
    final raw = i < levels.length ? levels[i] : 0;
    out[i] = _clampToBand(raw, bands[i]);
  }
  return out;
}

/// Native equalizer service.
///
/// Talks to `fqapp/music_audio_fx` (`probe` / `apply` / `release`), persists
/// the configuration in [MusicLibraryStore] under `state:equalizer`, and
/// publishes the latest [EqualizerState] through [state]. No public method
/// throws: channel / storage failures degrade to logs and in-memory defaults.
class MusicAudioFx {
  MusicAudioFx({AppMethodChannel? channel, MusicLibraryStore? library})
    : _channel = channel ?? const AppMethodChannel(_channelName),
      _library = library ?? MusicLibraryStore.instance;

  static const String _channelName = 'fqapp/music_audio_fx';

  static final MusicAudioFx instance = MusicAudioFx();

  final AppMethodChannel _channel;
  final MusicLibraryStore _library;

  /// Latest availability, band layout and configuration.
  final ValueNotifier<EqualizerState> state = ValueNotifier<EqualizerState>(
    const EqualizerState(available: false),
  );

  EqualizerConfig _config = const EqualizerConfig();
  List<EqualizerBand> _bands = const <EqualizerBand>[];
  bool _available = false;
  bool _configLoaded = false;
  bool _loaded = false;
  bool _channelMissing = false;
  bool _disposed = false;
  bool _sessionAttached = false;
  int _sessionEpoch = 0;
  int _attachedEpoch = 0;
  EqualizerState _current = const EqualizerState(available: false);
  Future<void>? _configLoadFuture;
  Future<void> _opTail = Future<void>.value();

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final previous = _opTail;
    final release = Completer<void>();
    _opTail = release.future;
    return () async {
      await previous;
      try {
        return await action();
      } finally {
        release.complete();
      }
    }();
  }

  void _setState(EqualizerState next) {
    _current = next;
    if (_disposed) return;
    try {
      state.value = next;
    } catch (_) {
      // 状态通知器已释放时忽略写入。
    }
  }

  Future<dynamic> _invoke(String method, [dynamic arguments]) async {
    if (_channelMissing) return null;
    try {
      return await _channel.invokeMethod<dynamic>(method, arguments);
    } on MissingPluginException catch (error) {
      _channelMissing = true;
      AppLog.w('music', '均衡器通道不可用: $error');
      return null;
    } catch (error) {
      AppLog.w('music', '均衡器通道调用失败 $method: $error');
      return null;
    }
  }

  Future<void> _ensureConfigLoaded() async {
    if (_configLoaded || _disposed) return;
    final existing = _configLoadFuture;
    if (existing != null) {
      await existing;
      return;
    }
    final future = _loadConfigOnce();
    _configLoadFuture = future;
    try {
      await future;
    } finally {
      if (identical(_configLoadFuture, future)) _configLoadFuture = null;
    }
  }

  Future<void> _loadConfigOnce() async {
    var warmed = false;
    try {
      await _library.warmUp();
      warmed = true;
    } catch (error) {
      AppLog.w('music', '预热音乐库失败: $error');
    }
    if (_disposed) return;
    if (!warmed) {
      // 预热失败：本次使用默认配置，但不锁定，下次调用重试读取。
      _config = const EqualizerConfig();
      return;
    }
    var ready = false;
    try {
      ready = _library.isReady;
    } catch (error) {
      AppLog.w('music', '检查音乐库状态失败: $error');
    }
    if (!ready) {
      // 存储未就绪：本次使用默认配置，但不锁定，下次调用重试读取。
      _config = const EqualizerConfig();
      return;
    }
    try {
      final raw = _library.equalizerConfig();
      _config = EqualizerConfig.fromMap(raw) ?? const EqualizerConfig();
      _configLoaded = true;
    } catch (error) {
      // 读取失败同样不锁定，避免默认配置覆盖之后可读到的持久化配置。
      AppLog.w('music', '读取均衡器配置失败: $error');
      _config = const EqualizerConfig();
    }
  }

  Future<void> _ensureLoadedSerial() async {
    if (!_loaded) await _loadSerial();
  }

  Future<({bool available, List<EqualizerBand> bands})> _probe() async {
    final raw = await _invoke('probe');
    if (raw is! Map || raw['available'] != true) {
      return (available: false, bands: const <EqualizerBand>[]);
    }
    final rawBands = raw['bands'];
    final bands = <EqualizerBand>[];
    if (rawBands is List) {
      // 仅接受从 0 开始连续递增的 index：跳过非法、负数、小数、重复或
      // 非连续条目，保证服务列表位置与 band.index 一致（UI/levels 下标）。
      for (final entry in rawBands) {
        final band = _parseBand(entry);
        if (band == null || band.index != bands.length) continue;
        bands.add(band);
      }
    }
    if (bands.isEmpty) {
      return (available: false, bands: const <EqualizerBand>[]);
    }
    return (available: true, bands: List<EqualizerBand>.unmodifiable(bands));
  }

  static EqualizerBand? _parseBand(Object? raw) {
    if (raw is! Map) return null;
    try {
      final index = raw['index'];
      final centerHz = raw['centerHz'];
      final minMb = raw['minMb'];
      final maxMb = raw['maxMb'];
      if (index is! num || !index.isFinite || index < 0) return null;
      final indexInt = index.toInt();
      if (indexInt != index) return null;
      if (centerHz is! num || !centerHz.isFinite || centerHz <= 0) {
        return null;
      }
      if (minMb is! num || !minMb.isFinite) return null;
      if (maxMb is! num || !maxMb.isFinite) return null;
      final minLevel = minMb.toInt();
      final maxLevel = maxMb.toInt();
      if (maxLevel < minLevel) return null;
      return EqualizerBand(
        index: indexInt,
        centerHz: centerHz.toDouble(),
        minMb: minLevel,
        maxMb: maxLevel,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _applyToNative(bool enabled, List<int> levels) async {
    if (!_available || _disposed) return;
    await _invoke('apply', <String, dynamic>{
      'enabled': enabled,
      'levelsMb': List<int>.of(levels),
    });
  }

  Future<void> _persistConfig(EqualizerConfig config) async {
    try {
      await _library.saveEqualizerConfig(config.toMap());
    } catch (error) {
      AppLog.w('music', '保存均衡器配置失败: $error');
    }
  }

  Future<EqualizerState> _commit(EqualizerConfig config) async {
    if (_disposed) return _current;
    final legal = _withLegalLevels(config);
    _config = legal;
    await _applyToNative(legal.enabled, legal.levelsMb);
    if (_disposed) return _current;
    await _persistConfig(legal);
    if (_disposed) return _current;
    final next = EqualizerState(
      available: _available,
      bands: _bands,
      config: legal,
    );
    _setState(next);
    return next;
  }

  static List<int> _normalizedLevels(
    EqualizerConfig config,
    List<EqualizerBand> bands,
  ) {
    if (bands.isEmpty) return const <int>[];
    if (config.levelsMb.length == bands.length) {
      return List<int>.unmodifiable([
        for (var i = 0; i < bands.length; i++)
          _clampToBand(config.levelsMb[i], bands[i]),
      ]);
    }
    if (config.presetId == 'custom') {
      return List<int>.unmodifiable(_customLevels(config.levelsMb, bands));
    }
    final preset =
        equalizerPresetForId(config.presetId) ?? equalizerPresetForId('flat')!;
    return List<int>.unmodifiable(preset.levelsFor(bands));
  }

  EqualizerConfig _withLegalLevels(EqualizerConfig config) {
    if (_bands.isEmpty) return config;
    final normalized = _normalizedLevels(config, _bands);
    if (listEquals(normalized, config.levelsMb)) return config;
    return EqualizerConfig(
      enabled: config.enabled,
      presetId: config.presetId,
      levelsMb: normalized,
    );
  }

  Future<EqualizerState> _loadSerial({
    bool applyToNative = true,
    bool Function()? isCancelled,
  }) async {
    bool cancelled() => _disposed || (isCancelled?.call() ?? false);
    if (cancelled()) return _current;
    final probe = await _probe();
    if (cancelled()) return _current;
    final available = probe.available && probe.bands.isNotEmpty;
    final bands = available ? probe.bands : const <EqualizerBand>[];
    if (available) {
      final normalized = _normalizedLevels(_config, bands);
      final changed = !listEquals(normalized, _config.levelsMb);
      final config = EqualizerConfig(
        enabled: _config.enabled,
        presetId: _config.presetId,
        levelsMb: normalized,
      );
      _config = config;
      _bands = bands;
      _available = true;
      if (applyToNative) await _applyToNative(config.enabled, config.levelsMb);
      if (cancelled()) return _current;
      if (changed && _configLoaded) await _persistConfig(config);
      if (cancelled()) return _current;
    } else {
      _bands = const <EqualizerBand>[];
      _available = false;
    }
    _loaded = true;
    final next = EqualizerState(
      available: _available,
      bands: _bands,
      config: _config,
    );
    if (cancelled()) return _current;
    _setState(next);
    return next;
  }

  /// Probes native capability, normalizes levels to the reported bands and
  /// applies the persisted configuration. Always returns the resulting state
  /// (unavailable on channel errors).
  Future<EqualizerState> load() {
    return _enqueue(() async {
      if (_disposed) return _current;
      await _ensureConfigLoaded();
      if (_disposed) return _current;
      return _loadSerial();
    });
  }

  Future<EqualizerState> _mutate(EqualizerConfig? Function() compute) {
    return _enqueue(() async {
      if (_disposed) return _current;
      await _ensureConfigLoaded();
      if (_disposed) return _current;
      await _ensureLoadedSerial();
      if (_disposed) return _current;
      final config = compute();
      if (config == null) return _current;
      return _commit(config);
    });
  }

  /// Applies a built-in preset, or `custom` with the current levels kept.
  /// Unknown ids are a no-op returning the current state.
  Future<EqualizerState> applyPreset(String presetId) {
    if (!kEqualizerPresetOrder.contains(presetId)) {
      return Future<EqualizerState>.value(_current);
    }
    return _mutate(() {
      final bands = _bands;
      List<int> levels;
      if (bands.isEmpty) {
        levels = const <int>[];
      } else if (presetId == 'custom') {
        levels = List<int>.unmodifiable(_customLevels(_config.levelsMb, bands));
      } else {
        levels = List<int>.unmodifiable(
          equalizerPresetForId(presetId)!.levelsFor(bands),
        );
      }
      return EqualizerConfig(
        enabled: true,
        presetId: presetId,
        levelsMb: levels,
      );
    });
  }

  /// Updates one band level (millibels, clamped to the band range) and marks
  /// the configuration as `custom`. Out-of-range indices are a no-op.
  Future<EqualizerState> setBandLevel(int bandIndex, int levelMb) {
    return _mutate(() {
      final bands = _bands;
      if (bands.isEmpty || bandIndex < 0 || bandIndex >= bands.length) {
        return null;
      }
      final levels = List<int>.of(_customLevels(_config.levelsMb, bands));
      levels[bandIndex] = _clampToBand(levelMb, bands[bandIndex]);
      return EqualizerConfig(
        enabled: _config.enabled,
        presetId: 'custom',
        levelsMb: List<int>.unmodifiable(levels),
      );
    });
  }

  /// Enables/disables the effect. Enabling fills missing or mismatched levels
  /// from the current preset (custom levels are zero-padded and clamped).
  Future<EqualizerState> setEnabled(bool enabled) {
    return _mutate(() {
      final bands = _bands;
      final current = _config;
      var levels = current.levelsMb;
      if (enabled && (levels.isEmpty || levels.length != bands.length)) {
        if (bands.isEmpty) {
          levels = const <int>[];
        } else if (current.presetId == 'custom') {
          levels = List<int>.unmodifiable(_customLevels(levels, bands));
        } else {
          final preset =
              equalizerPresetForId(current.presetId) ??
              equalizerPresetForId('flat')!;
          levels = List<int>.unmodifiable(preset.levelsFor(bands));
        }
      } else if (bands.isNotEmpty && levels.length == bands.length) {
        levels = List<int>.unmodifiable([
          for (var i = 0; i < bands.length; i++)
            _clampToBand(levels[i], bands[i]),
        ]);
      }
      return EqualizerConfig(
        enabled: enabled,
        presetId: current.presetId,
        levelsMb: List<int>.unmodifiable(levels),
      );
    });
  }

  /// Restores flat levels and disables the effect.
  Future<EqualizerState> reset() {
    return _mutate(() {
      final bands = _bands;
      final levels = bands.isEmpty
          ? const <int>[]
          : List<int>.unmodifiable(
              equalizerPresetForId('flat')!.levelsFor(bands),
            );
      return EqualizerConfig(
        enabled: false,
        presetId: 'flat',
        levelsMb: levels,
      );
    });
  }

  /// Re-applies the persisted configuration to the active playback session.
  ///
  /// A disabled configuration returns immediately without touching the
  /// channel. For built-in presets with missing / unknown levels the bands are
  /// probed through [load]; `custom` (or already-normalized) configurations
  /// apply their stored levels directly.
  Future<void> attachSession() async {
    if (_disposed) return;
    final epoch = ++_sessionEpoch;
    try {
      await _enqueue(() async {
        if (_disposed || epoch != _sessionEpoch) return;
        await _ensureConfigLoaded();
        if (_disposed || epoch != _sessionEpoch) return;
        if (!_config.enabled) return;
        bool cancelled() => _disposed || epoch != _sessionEpoch;
        var config = _config;
        final preset = equalizerPresetForId(config.presetId);
        final needsLoad =
            preset != null &&
            (!_loaded ||
                config.levelsMb.isEmpty ||
                config.levelsMb.length != _bands.length);
        var shouldApply = true;
        if (needsLoad) {
          await _loadSerial(applyToNative: false, isCancelled: cancelled);
          if (cancelled()) return;
          shouldApply = _available;
          config = _config;
        }
        if (cancelled()) return;
        final legal = _withLegalLevels(config);
        _config = legal;
        _sessionAttached = true;
        _attachedEpoch = epoch;
        if (shouldApply) {
          await _invoke('apply', <String, dynamic>{
            'enabled': true,
            'levelsMb': List<int>.of(legal.levelsMb),
          });
        }
      });
    } catch (error) {
      AppLog.w('music', '附加均衡器会话失败: $error');
    }
  }

  /// Releases the native effect for the playback session that was attached by
  /// [attachSession]. No-op when no session is attached.
  Future<void> detach() async {
    _sessionEpoch++;
    final wasAttached = _sessionAttached;
    _sessionAttached = false;
    final attachedEpoch = _attachedEpoch;
    _attachedEpoch = 0;
    if (!wasAttached || attachedEpoch == 0) return;
    try {
      await _invoke('release');
    } catch (error) {
      AppLog.w('music', '释放均衡器会话失败: $error');
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionEpoch++;
    _sessionAttached = false;
    _attachedEpoch = 0;
    try {
      state.dispose();
    } catch (_) {
      // 已释放时幂等忽略。
    }
  }
}
