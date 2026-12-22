import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_channel.dart';

/// Method channel of the native spectrum capture plugin.
const String kMusicSpectrumChannel = 'fqapp/music_spectrum';

/// Event channel delivering spectrum `frame` / `stopped` events.
const String kMusicSpectrumFramesChannel = 'fqapp/music_spectrum/frames';

/// Number of log-spaced bars rendered by the spectrum visualizer.
const int kSpectrumBarCount = 32;

const double _kMinSpectrumHz = 40.0;
const double _kMaxSpectrumHz = 16000.0;
const double _kSmoothDecay = 0.78;
const int _kDefaultSamplingRate = 44100;
const int _kMaxSamplingRateHz = 384000;

/// Outcome of a single [MusicSpectrum.start] attempt.
enum MusicSpectrumStartOutcome {
  started,
  permissionDenied,
  unavailable,
  busy,
  failed,
}

/// Snapshot exposed to the UI through [MusicSpectrum.state].
@immutable
class MusicSpectrumState {
  const MusicSpectrumState({
    this.active = false,
    this.requesting = false,
    this.permissionDenied = false,
    this.unavailable = false,
    this.bars = const <double>[],
    this.samplingRate = 0,
  });

  /// `start` succeeded (capturing, or waiting for a playback session).
  final bool active;

  /// Waiting for the system permission prompt or a channel reply.
  final bool requesting;

  /// The most recent `start` attempt was denied.
  final bool permissionDenied;

  /// Device unsupported, channel missing, or no foreground activity.
  final bool unavailable;

  /// Smoothed bar heights in `0..1`; 32 entries while [active], else empty.
  final List<double> bars;

  /// Sampling rate of the latest frame, or `0` before the first frame.
  final int samplingRate;

  MusicSpectrumState copyWith({
    bool? active,
    bool? requesting,
    bool? permissionDenied,
    bool? unavailable,
    List<double>? bars,
    int? samplingRate,
  }) => MusicSpectrumState(
    active: active ?? this.active,
    requesting: requesting ?? this.requesting,
    permissionDenied: permissionDenied ?? this.permissionDenied,
    unavailable: unavailable ?? this.unavailable,
    bars: List<double>.unmodifiable(bars ?? this.bars),
    samplingRate: samplingRate ?? this.samplingRate,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicSpectrumState &&
          other.active == active &&
          other.requesting == requesting &&
          other.permissionDenied == permissionDenied &&
          other.unavailable == unavailable &&
          other.samplingRate == samplingRate &&
          listEquals(other.bars, bars);

  @override
  int get hashCode => Object.hash(
    active,
    requesting,
    permissionDenied,
    unavailable,
    samplingRate,
    Object.hashAll(bars),
  );

  @override
  String toString() =>
      'MusicSpectrumState(active: $active, requesting: $requesting, '
      'permissionDenied: $permissionDenied, unavailable: $unavailable, '
      'bars: ${bars.length}, samplingRate: $samplingRate)';
}

/// Spectrum capture service backed by `fqapp/music_spectrum`.
///
/// Publishes [MusicSpectrumState] through [state]. No public method throws:
/// channel failures degrade into state flags and diagnostics via the returned
/// [MusicSpectrumStartOutcome].
class MusicSpectrum {
  MusicSpectrum({AppMethodChannel? channel, AppEventChannel? events})
    : _channel = channel ?? const AppMethodChannel(kMusicSpectrumChannel),
      _events = events ?? const AppEventChannel(kMusicSpectrumFramesChannel);

  static final MusicSpectrum instance = MusicSpectrum();

  final AppMethodChannel _channel;
  final AppEventChannel _events;

  /// Latest lifecycle flags and smoothed bar heights.
  final ValueNotifier<MusicSpectrumState> state =
      ValueNotifier<MusicSpectrumState>(const MusicSpectrumState());

  StreamSubscription<dynamic>? _subscription;
  MusicSpectrumState _current = const MusicSpectrumState();
  int _generation = 0;
  bool _disposed = false;

  /// Pure function: aggregates `0..255` FFT magnitudes into [barCount]
  /// log-spaced bars covering 40 Hz..min(16 kHz, Nyquist), each in `0..1`.
  ///
  /// - `barCount <= 0` returns `const []`.
  /// - Empty [fft] or non-positive [samplingRate] returns all zeros.
  /// - Bin `k` sits at `k * (samplingRate / 2) / fft.length`; bin 0 (DC) is
  ///   skipped and bins outside `[40 Hz, fMax]` are ignored, where `fMax` is
  ///   clipped to 16 kHz.
  /// - Each bar averages the clamped amplitudes of the bins inside its
  ///   `[fMin * ratio^j, fMin * ratio^(j+1)]` band. When a band contains no
  ///   bin (common at low frequencies), it falls back to the nearest valid
  ///   bin **inside the in-band range** `[40 Hz, fMax]`; if no bin lies in
  ///   band at all (for example `fft=[0,255]` at 96 kHz where bin 1 is
  ///   24 kHz > 16 kHz, or all bins below 40 Hz), every bar is 0.
  static List<double> aggregateBars(
    List<int> fft, {
    required int samplingRate,
    int barCount = kSpectrumBarCount,
  }) {
    if (barCount <= 0) return const <double>[];
    final out = List<double>.filled(barCount, 0.0, growable: false);
    if (fft.isEmpty || samplingRate <= 0) return out;

    final binCount = fft.length;
    if (binCount <= 1) return out; // Only DC: nothing above fMin to map.

    final nyquist = samplingRate / 2.0;
    final fMax = nyquist < _kMaxSpectrumHz ? nyquist : _kMaxSpectrumHz;
    if (fMax <= _kMinSpectrumHz) return out;

    final logRatio = math.log(fMax / _kMinSpectrumHz);
    final counts = List<int>.filled(barCount, 0);
    final sums = List<double>.filled(barCount, 0.0);
    var firstBin = -1;
    var lastBin = -1;

    for (var k = 1; k < binCount; k++) {
      final freq = k * nyquist / binCount;
      if (freq < _kMinSpectrumHz || freq > fMax) continue;
      if (firstBin < 0) firstBin = k;
      lastBin = k;
      var bar = ((math.log(freq / _kMinSpectrumHz) / logRatio) * barCount)
          .floor();
      if (bar < 0) bar = 0;
      if (bar >= barCount) bar = barCount - 1;
      sums[bar] += _clampByte(fft[k]).toDouble();
      counts[bar]++;
    }
    // No bin lies inside [40 Hz, fMax]: never borrow an out-of-band bin.
    if (firstBin < 0) return out;

    final hzToBin = binCount / nyquist;
    for (var j = 0; j < barCount; j++) {
      if (counts[j] > 0) {
        out[j] = _clampUnit(sums[j] / counts[j] / 255.0);
      } else {
        final center =
            _kMinSpectrumHz * math.exp(logRatio * (j + 0.5) / barCount);
        var nearest = (center * hzToBin).round();
        if (nearest < firstBin) nearest = firstBin;
        if (nearest > lastBin) nearest = lastBin;
        out[j] = _clampUnit(_clampByte(fft[nearest]) / 255.0);
      }
    }
    return out;
  }

  /// Pure function: holds a decaying [previous] value and takes the larger of
  /// that and [next], clamping to `0..1`.
  ///
  /// When [previous] and [next] have different lengths [previous] is ignored
  /// (attack only). The returned list always has `next.length` entries.
  static List<double> smoothBars(
    List<double> previous,
    List<double> next, {
    double decay = _kSmoothDecay,
  }) {
    if (next.isEmpty) return const <double>[];
    final usePrevious = previous.length == next.length;
    final out = List<double>.filled(next.length, 0.0, growable: false);
    for (var i = 0; i < next.length; i++) {
      final incoming = _clampUnit(next[i]);
      var held = 0.0;
      if (usePrevious) {
        held = _clampUnit(previous[i]) * decay;
        if (held.isNaN) held = 0.0;
      }
      out[i] = _clampUnit(incoming > held ? incoming : held);
    }
    return out;
  }

  static int _clampByte(int value) {
    if (value < 0) return 0;
    if (value > 255) return 255;
    return value;
  }

  static double _clampUnit(num value) {
    if (value.isNaN) return 0;
    if (value <= 0) return 0;
    if (value >= 1) return 1;
    return value.toDouble();
  }

  void _setState(MusicSpectrumState next) {
    if (_disposed) return;
    _current = next;
    try {
      state.value = next;
    } catch (_) {
      // 状态通知器已被释放时忽略写入。
    }
  }

  Future<void> _cancelEvents() async {
    final subscription = _subscription;
    _subscription = null;
    if (subscription == null) return;
    try {
      await subscription.cancel();
    } catch (_) {
      // 取消订阅失败不影响状态机。
    }
  }

  Future<MusicSpectrumStartOutcome> _failStart(
    int gen,
    MusicSpectrumStartOutcome outcome,
    MusicSpectrumState next,
  ) async {
    // Cancel the old subscription first (synchronous detach/null) so a
    // listener re-entering `start()` from the state notification gets a fresh
    // subscription that this failure path cannot cancel.
    await _cancelEvents();
    if (gen != _generation || _disposed) {
      return MusicSpectrumStartOutcome.failed;
    }
    _setState(next);
    return outcome;
  }

  Future<void> _invokeStopSafely() async {
    try {
      await _channel.invokeMethod<dynamic>('stop');
    } catch (_) {
      // 停止失败不影响本地复位。
    }
  }

  /// Starts capture, requesting the system audio permission when needed.
  ///
  /// Never throws; every failure maps to a state flag and outcome.
  Future<MusicSpectrumStartOutcome> start() async {
    if (_disposed) return MusicSpectrumStartOutcome.failed;
    final current = _current;
    if (current.active) return MusicSpectrumStartOutcome.started;
    if (current.requesting) return MusicSpectrumStartOutcome.busy;

    final gen = ++_generation;
    _setState(const MusicSpectrumState(requesting: true));
    if (gen != _generation || _disposed) {
      return MusicSpectrumStartOutcome.failed;
    }

    // Subscribe to frames before asking native to start so no early frame is
    // lost and native `onListen` sees the consumer.
    if (_subscription == null) {
      try {
        _subscription = _events.receiveBroadcastStream().listen(
          _onEvent,
          onError: (Object _) {},
        );
      } catch (_) {
        if (gen != _generation || _disposed) {
          return MusicSpectrumStartOutcome.failed;
        }
        return _failStart(
          gen,
          MusicSpectrumStartOutcome.unavailable,
          const MusicSpectrumState(unavailable: true),
        );
      }
    }

    dynamic raw;
    try {
      raw = await _channel.invokeMethod<dynamic>('start');
    } on PlatformException catch (error) {
      if (gen != _generation || _disposed) {
        return MusicSpectrumStartOutcome.failed;
      }
      if (error.code == 'START_BUSY') {
        return _failStart(
          gen,
          MusicSpectrumStartOutcome.busy,
          const MusicSpectrumState(),
        );
      }
      return _failStart(
        gen,
        MusicSpectrumStartOutcome.unavailable,
        const MusicSpectrumState(unavailable: true),
      );
    } on MissingPluginException {
      if (gen != _generation || _disposed) {
        return MusicSpectrumStartOutcome.failed;
      }
      return _failStart(
        gen,
        MusicSpectrumStartOutcome.unavailable,
        const MusicSpectrumState(unavailable: true),
      );
    } catch (_) {
      if (gen != _generation || _disposed) {
        return MusicSpectrumStartOutcome.failed;
      }
      return _failStart(
        gen,
        MusicSpectrumStartOutcome.unavailable,
        const MusicSpectrumState(unavailable: true),
      );
    }

    // A `stop` (or `dispose`) happened while the native call was in flight.
    if (gen != _generation || _disposed) {
      return MusicSpectrumStartOutcome.failed;
    }

    if (raw is Map) {
      final started = raw['started'] == true;
      if (started) {
        _setState(
          MusicSpectrumState(
            active: true,
            bars: List<double>.unmodifiable(
              List<double>.filled(kSpectrumBarCount, 0.0),
            ),
          ),
        );
        return MusicSpectrumStartOutcome.started;
      }
      final granted = raw['granted'];
      final rawReason = raw['reason'];
      final reason = rawReason is String ? rawReason : null;
      // 原生在无 Context/权限检查异常/请求权限异常等场景会回
      // `{started:false, granted:false, reason:'unavailable'}`，不能误判为
      // 用户拒绝权限；仅 `granted:false` 且非 unavailable/no_activity 才是
      // 权限被拒（no_permission/cancelled/未知或缺失 reason）。
      final unavailableReason =
          reason == 'unavailable' || reason == 'no_activity';
      if (granted == false && !unavailableReason) {
        return _failStart(
          gen,
          MusicSpectrumStartOutcome.permissionDenied,
          const MusicSpectrumState(permissionDenied: true),
        );
      }
    }

    return _failStart(
      gen,
      MusicSpectrumStartOutcome.unavailable,
      const MusicSpectrumState(unavailable: true),
    );
  }

  /// Stops capture, cancels the frame subscription and resets [state].
  ///
  /// Idempotent and never throws. Sends the native `stop` call only when a
  /// start is active or requesting.
  Future<void> stop() async {
    if (_disposed) return;
    _generation++;
    final current = _current;
    final notifyNative = current.active || current.requesting;
    // Dispatch the native stop synchronously (async body runs to its first
    // await) BEFORE cancelling and notifying listeners. A listener that
    // synchronously re-enters `start()` from the reset notification then sees
    // a detached subscription and its native `start` is issued after `stop`.
    final nativeStop = notifyNative ? _invokeStopSafely() : null;
    final cancelFuture = _cancelEvents();
    _setState(const MusicSpectrumState());
    if (nativeStop != null) await nativeStop;
    await cancelFuture;
  }

  void _onEvent(dynamic raw) {
    if (_disposed) return;
    if (raw is! Map) return;
    final type = raw['type'];

    if (type == 'frame') {
      final current = _current;
      if (!current.active && !current.requesting) return;
      final rawFft = raw['fft'];
      if (rawFft is! List) return;
      final fft = <int>[];
      for (final entry in rawFft) {
        // 畸形帧整帧忽略：跳过或补零会改变 bin 下标与频率映射。
        if (entry is! num || !entry.isFinite) return;
        fft.add(_clampByte(entry.toInt()));
      }
      final rawRate = raw['samplingRate'];
      var samplingRate = _kDefaultSamplingRate;
      if (rawRate is num && rawRate.isFinite && rawRate > 0) {
        var parsed = rawRate.toInt();
        // Android Visualizer 回调单位是毫赫兹（实机 44100000）；原生侧改为
        // 下发 Hz，这里再做一次防御归一化：> 384 kHz 视为 mHz 并转为 Hz。
        if (parsed > _kMaxSamplingRateHz) parsed = parsed ~/ 1000;
        if (parsed > 0) samplingRate = parsed;
      }
      final next = aggregateBars(
        fft,
        samplingRate: samplingRate,
        barCount: kSpectrumBarCount,
      );
      final previous = current.bars.length == kSpectrumBarCount
          ? current.bars
          : List<double>.filled(kSpectrumBarCount, 0.0);
      final bars = smoothBars(previous, next);
      _setState(
        MusicSpectrumState(
          active: true,
          bars: List<double>.unmodifiable(bars),
          samplingRate: samplingRate,
        ),
      );
      return;
    }

    if (type == 'stopped') {
      final reason = raw['reason'];
      if (reason == 'session') {
        // Idle `stopped(session)` (no capture to pause) is ignored.
        final current = _current;
        if (!current.active && !current.requesting) return;
        _setState(
          MusicSpectrumState(
            active: true,
            bars: List<double>.unmodifiable(
              List<double>.filled(kSpectrumBarCount, 0.0),
            ),
            samplingRate: current.samplingRate,
          ),
        );
      } else {
        _generation++;
        // Detach the subscription before notifying listeners so a re-entrant
        // `start()` from the reset notification creates a fresh subscription.
        unawaited(_cancelEvents());
        _setState(const MusicSpectrumState());
      }
    }
  }

  /// Releases the state notifier and frame subscription. Idempotent; after
  /// this call [start] returns `failed`, [stop] is a no-op and events/state
  /// writes are ignored.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    unawaited(_cancelEvents());
    try {
      state.dispose();
    } catch (_) {
      // 已释放时幂等忽略。
    }
  }
}
