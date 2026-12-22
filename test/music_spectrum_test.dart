import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/music_spectrum.dart';
import 'package:fqapp/services/platform_channel.dart';

const Map<String, dynamic> _startedResult = <String, dynamic>{
  'started': true,
  'granted': true,
};

Future<void> _flush() => Future<void>.delayed(Duration.zero);

List<int> _fftAll(int value, {int length = 512}) =>
    List<int>.filled(length, value);

class _FakeSpectrumChannel extends AppMethodChannel {
  _FakeSpectrumChannel({this.events}) : super(kMusicSpectrumChannel);

  _FakeSpectrumEvents? events;
  final List<MethodCall> calls = <MethodCall>[];
  Object? startResult = _startedResult;
  Object? startError;
  Object? stopError;
  Completer<void>? startGate;
  Completer<void>? startStarted;
  Completer<void>? stopGate;
  Completer<void>? stopStarted;
  int? subscriptionsWhenStartCalled;

  List<String> get methods => [for (final call in calls) call.method];

  static void _signal(Completer<void>? completer) {
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(MethodCall(method, arguments));
    switch (method) {
      case 'start':
        subscriptionsWhenStartCalled = events?.subscriptions;
        _signal(startStarted);
        final gate = startGate;
        if (gate != null) await gate.future;
        if (startError != null) throw startError!;
        return startResult as T?;
      case 'stop':
        _signal(stopStarted);
        final gate = stopGate;
        if (gate != null) await gate.future;
        if (stopError != null) throw stopError!;
        return null;
      default:
        return null;
    }
  }
}

class _FakeSpectrumEvents extends AppEventChannel {
  _FakeSpectrumEvents() : super(kMusicSpectrumFramesChannel);

  final StreamController<dynamic> controller =
      StreamController<dynamic>.broadcast();
  int subscriptions = 0;
  int cancels = 0;
  Object? listenError;

  /// When set, `cancel()` counts the cancellation immediately but keeps the
  /// underlying listener attached until the gate completes, allowing tests to
  /// inject events while the service already considers itself detached.
  Completer<void>? cancelGate;

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic args]) {
    subscriptions++;
    if (listenError != null) throw listenError!;
    return _TrackedStream(controller.stream, this);
  }

  void emit(Object? event) => controller.add(event);

  void emitError(Object error) => controller.addError(error);

  bool get hasListener => controller.hasListener;

  Future<void> close() => controller.close();
}

class _TrackedStream extends Stream<dynamic> {
  _TrackedStream(this._source, this._hub);

  final Stream<dynamic> _source;
  final _FakeSpectrumEvents _hub;

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final inner = _source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    return _TrackedSubscription(inner, _hub);
  }
}

/// Records `cancel()` like native `EventChannel.onCancel` receiving a cancel.
class _TrackedSubscription implements StreamSubscription<dynamic> {
  _TrackedSubscription(this._inner, this._hub);

  final StreamSubscription<dynamic> _inner;
  final _FakeSpectrumEvents _hub;
  bool _cancelled = false;

  @override
  Future<void> cancel() {
    if (!_cancelled) {
      _cancelled = true;
      _hub.cancels++;
    }
    final gate = _hub.cancelGate;
    if (gate != null) {
      return gate.future.then((_) => _inner.cancel());
    }
    return _inner.cancel();
  }

  @override
  void onData(void Function(dynamic data)? handleData) =>
      _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture<E>(futureValue);
}

({
  MusicSpectrum spectrum,
  _FakeSpectrumChannel channel,
  _FakeSpectrumEvents events,
})
_createSpectrum() {
  final events = _FakeSpectrumEvents();
  final channel = _FakeSpectrumChannel(events: events);
  final spectrum = MusicSpectrum(channel: channel, events: events);
  addTearDown(() async {
    try {
      spectrum.dispose();
    } catch (_) {}
    try {
      await events.close();
    } catch (_) {}
  });
  return (spectrum: spectrum, channel: channel, events: events);
}

void _expectBarsCloseTo(List<double> actual, List<double> expected) {
  expect(actual, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i], closeTo(expected[i], 1e-9), reason: 'bar $i');
  }
}

void main() {
  group('constants and models', () {
    test('constants and outcome enum match the frozen contract', () {
      expect(kMusicSpectrumChannel, 'fqapp/music_spectrum');
      expect(kMusicSpectrumFramesChannel, 'fqapp/music_spectrum/frames');
      expect(kSpectrumBarCount, 32);
      expect(MusicSpectrumStartOutcome.values, [
        MusicSpectrumStartOutcome.started,
        MusicSpectrumStartOutcome.permissionDenied,
        MusicSpectrumStartOutcome.unavailable,
        MusicSpectrumStartOutcome.busy,
        MusicSpectrumStartOutcome.failed,
      ]);
    });

    test('MusicSpectrumState defaults, copyWith, equality and toString', () {
      const initial = MusicSpectrumState();
      expect(initial.active, isFalse);
      expect(initial.requesting, isFalse);
      expect(initial.permissionDenied, isFalse);
      expect(initial.unavailable, isFalse);
      expect(initial.bars, isEmpty);
      expect(initial.samplingRate, 0);

      final copy = initial.copyWith(
        active: true,
        requesting: true,
        permissionDenied: true,
        unavailable: true,
        bars: const <double>[0.25, 0.5],
        samplingRate: 44100,
      );
      expect(copy.active, isTrue);
      expect(copy.requesting, isTrue);
      expect(copy.permissionDenied, isTrue);
      expect(copy.unavailable, isTrue);
      expect(copy.bars, <double>[0.25, 0.5]);
      expect(copy.samplingRate, 44100);
      expect(() => copy.bars.add(1.0), throwsUnsupportedError);

      final partial = copy.copyWith(active: false);
      expect(partial.active, isFalse);
      expect(partial.requesting, isTrue);
      expect(partial.bars, <double>[0.25, 0.5]);
      expect(partial.samplingRate, 44100);

      const same = MusicSpectrumState(
        active: true,
        requesting: true,
        permissionDenied: true,
        unavailable: true,
        bars: <double>[0.25, 0.5],
        samplingRate: 44100,
      );
      expect(copy, same);
      expect(copy.hashCode, same.hashCode);
      expect(copy, isNot(initial));
      expect(copy.toString(), contains('MusicSpectrumState'));
      expect(copy.toString(), contains('samplingRate: 44100'));
    });

    test('MusicSpectrum.instance is a singleton with initial state', () {
      final first = MusicSpectrum.instance;
      final second = MusicSpectrum.instance;
      expect(identical(first, second), isTrue);
      expect(first.state.value, const MusicSpectrumState());
    });
  });

  group('aggregateBars', () {
    test('returns const [] for non-positive barCount', () {
      expect(
        identical(
          MusicSpectrum.aggregateBars(
            <int>[255],
            samplingRate: 44100,
            barCount: 0,
          ),
          const <double>[],
        ),
        isTrue,
      );
      expect(
        MusicSpectrum.aggregateBars(
          <int>[255, 255],
          samplingRate: 44100,
          barCount: -3,
        ),
        isEmpty,
      );
    });

    test('returns zeros for empty fft or non-positive samplingRate', () {
      for (final fft in <List<int>>[
        <int>[],
        <int>[255, 255],
      ]) {
        for (final sr in <int>[0, -1, -44100]) {
          _expectBarsCloseTo(
            MusicSpectrum.aggregateBars(fft, samplingRate: sr),
            List<double>.filled(kSpectrumBarCount, 0.0),
          );
          _expectBarsCloseTo(
            MusicSpectrum.aggregateBars(fft, samplingRate: sr, barCount: 8),
            List<double>.filled(8, 0.0),
          );
        }
      }
    });

    test('returns zeros when fMax does not exceed fMin', () {
      for (final sr in <int>[80, 50]) {
        final bars = MusicSpectrum.aggregateBars(
          _fftAll(255),
          samplingRate: sr,
        );
        _expectBarsCloseTo(bars, List<double>.filled(kSpectrumBarCount, 0.0));
      }
    });

    test('maps an all-zero fft to all zeros', () {
      final bars = MusicSpectrum.aggregateBars(_fftAll(0), samplingRate: 44100);
      _expectBarsCloseTo(bars, List<double>.filled(kSpectrumBarCount, 0.0));
    });

    test('maps an all-255 fft to all ones and respects custom barCount', () {
      for (final length in <int>[512, 1024]) {
        final bars = MusicSpectrum.aggregateBars(
          _fftAll(255, length: length),
          samplingRate: 44100,
        );
        expect(bars, hasLength(kSpectrumBarCount));
        for (final value in bars) {
          expect(value, closeTo(1.0, 1e-9));
        }
      }
      final four = MusicSpectrum.aggregateBars(
        _fftAll(255),
        samplingRate: 44100,
        barCount: 4,
      );
      _expectBarsCloseTo(four, <double>[1, 1, 1, 1]);
      final one = MusicSpectrum.aggregateBars(
        _fftAll(255),
        samplingRate: 44100,
        barCount: 1,
      );
      _expectBarsCloseTo(one, <double>[1.0]);
    });

    test('maps a single peak to its log-frequency bar', () {
      final fft = _fftAll(0, length: 1024);
      fft[100] = 255; // 100 * 22050 / 1024 = 2153.3 Hz -> bar 21.
      final bars = MusicSpectrum.aggregateBars(fft, samplingRate: 44100);
      expect(bars, hasLength(kSpectrumBarCount));
      // The band holds 20 bins (95..114); one peak averages to 1/20.
      expect(bars[21], closeTo(0.05, 1e-9));
      for (var i = 0; i < bars.length; i++) {
        if (i == 21) continue;
        expect(bars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
    });

    test('skips DC bin 0 and handles single-bin fft as zeros', () {
      final dcOnly = _fftAll(0, length: 1024);
      dcOnly[0] = 255;
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(dcOnly, samplingRate: 44100),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(<int>[255], samplingRate: 44100),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
    });

    test(
      'ignores bins below 40 Hz and maps the first in-band bin to bar 0',
      () {
        final below = _fftAll(0, length: 1024);
        below[1] = 255; // 21.5 Hz < 40 Hz.
        _expectBarsCloseTo(
          MusicSpectrum.aggregateBars(below, samplingRate: 44100),
          List<double>.filled(kSpectrumBarCount, 0.0),
        );

        final first = _fftAll(0, length: 1024);
        first[2] = 255; // 43.1 Hz falls in bar 0 [40, 48.2] Hz.
        final bars = MusicSpectrum.aggregateBars(first, samplingRate: 44100);
        expect(bars[0], closeTo(1.0, 1e-9));
        // Bar 1 has no bin and uses the nearest valid bin (index 2).
        expect(bars[1], closeTo(1.0, 1e-9));
        for (var i = 2; i < bars.length; i++) {
          expect(bars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
        }
      },
    );

    test('falls back to the nearest valid bin when a band has no bin', () {
      final fft = _fftAll(0, length: 512);
      fft[1] = 255; // 43.1 Hz, only bin 1 is non-zero.
      final bars = MusicSpectrum.aggregateBars(fft, samplingRate: 44100);
      // Bars 0..2 contain or are nearest to bin 1; bar 3's nearest is bin 2.
      expect(bars[0], closeTo(1.0, 1e-9));
      expect(bars[1], closeTo(1.0, 1e-9));
      expect(bars[2], closeTo(1.0, 1e-9));
      for (var i = 3; i < bars.length; i++) {
        expect(bars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
    });

    test('never falls back to out-of-band bins when a band has no bin', () {
      // [0, 255] at 96 kHz: bin 1 is 24 kHz > 16 kHz clip -> no in-band bins.
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(<int>[0, 255], samplingRate: 96000),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(<int>[255, 255], samplingRate: 96000),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );

      // 600 bins at 44.1 kHz: bin spacing 36.75 Hz, so bin 1 is below 40 Hz
      // and must never be used as the nearest-bin fallback for empty bands.
      final belowOnly = _fftAll(0, length: 600);
      belowOnly[1] = 255; // 36.75 Hz < 40 Hz.
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(belowOnly, samplingRate: 44100),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );

      // Bin 2 (73.5 Hz) is the first in-band bin; empty low bands clamp to it.
      final inBand = _fftAll(0, length: 600);
      inBand[2] = 255;
      final bars = MusicSpectrum.aggregateBars(inBand, samplingRate: 44100);
      for (var i = 0; i < 4; i++) {
        expect(bars[i], closeTo(1.0, 1e-9), reason: 'bar $i');
      }
      for (var i = 4; i < bars.length; i++) {
        expect(bars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
    });

    test('clips fMax to 16 kHz for high sampling rates', () {
      // 20 kHz peak at 96 kHz sampling: above the 16 kHz clip -> all zeros.
      final high = _fftAll(0, length: 1024);
      high[427] = 255; // 20015.6 Hz.
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(high, samplingRate: 96000),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
      // 20 kHz peak at 48 kHz sampling: also above 16 kHz -> all zeros.
      final mid = _fftAll(0, length: 1024);
      mid[853] = 255; // 19992.2 Hz.
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(mid, samplingRate: 48000),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
      // 15 kHz peak at 96 kHz sampling stays inside the clipped range.
      final inRange = _fftAll(0, length: 1024);
      inRange[320] = 255; // 15000 Hz -> bar 31.
      final bars96 = MusicSpectrum.aggregateBars(inRange, samplingRate: 96000);
      expect(bars96[31], closeTo(1 / 58, 1e-9));
      for (var i = 0; i < 31; i++) {
        expect(bars96[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
      // 8 kHz peak maps to bar 28 for both 32 kHz (Nyquist = 16 kHz) and
      // 48 kHz (Nyquist clipped to 16 kHz).
      final fft32 = _fftAll(0, length: 1024);
      fft32[512] = 255; // 8000 Hz.
      final bars32 = MusicSpectrum.aggregateBars(fft32, samplingRate: 32000);
      expect(bars32[28], closeTo(1 / 99, 1e-9));
      final fft48 = _fftAll(0, length: 1024);
      fft48[341] = 255; // 7992.2 Hz.
      final bars48 = MusicSpectrum.aggregateBars(fft48, samplingRate: 48000);
      expect(bars48[28], closeTo(1 / 67, 1e-9));
    });

    test('clamps out-of-range amplitudes to 0..255', () {
      final allNegative = _fftAll(-50);
      _expectBarsCloseTo(
        MusicSpectrum.aggregateBars(allNegative, samplingRate: 44100),
        List<double>.filled(kSpectrumBarCount, 0.0),
      );
      final allHuge = _fftAll(1000);
      final hugeBars = MusicSpectrum.aggregateBars(
        allHuge,
        samplingRate: 44100,
      );
      for (final value in hugeBars) {
        expect(value, closeTo(1.0, 1e-9));
      }
      final mixed = _fftAll(0, length: 1024);
      mixed[4] = -1000; // 62.5 Hz -> bar 2, clamped to 0.
      mixed[5] = 1000; // 78.1 Hz -> bar 3, clamped to 255.
      final bars = MusicSpectrum.aggregateBars(mixed, samplingRate: 32000);
      expect(bars[2], closeTo(0.0, 1e-9));
      expect(bars[3], closeTo(1.0, 1e-9));
      for (var i = 0; i < bars.length; i++) {
        if (i == 3) continue;
        expect(bars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
    });

    test('is pure: deterministic, independent results, input untouched', () {
      final fft = List<int>.generate(512, (i) => (i * 37) % 256);
      final snapshot = List<int>.of(fft);
      final first = MusicSpectrum.aggregateBars(fft, samplingRate: 44100);
      final second = MusicSpectrum.aggregateBars(fft, samplingRate: 44100);
      expect(fft, snapshot);
      expect(first, isNot(same(second)));
      _expectBarsCloseTo(first, second);
      for (final value in first) {
        expect(value, inInclusiveRange(0.0, 1.0));
      }
      first[0] = 42;
      expect(second[0], isNot(42));
    });
  });

  group('smoothBars', () {
    test('attack follows next immediately', () {
      final bars = MusicSpectrum.smoothBars(
        _fftAll(0, length: 4).map((v) => v.toDouble()).toList(),
        <double>[0.2, 0.7, 1.0, 0.0],
      );
      _expectBarsCloseTo(bars, <double>[0.2, 0.7, 1.0, 0.0]);

      final rising = MusicSpectrum.smoothBars(
        <double>[1.0, 1.0, 1.0, 1.0],
        <double>[0.9, 1.0, 0.5, 0.0],
      );
      // Lower values hold 0.78 * previous; higher values jump to next.
      _expectBarsCloseTo(rising, <double>[0.9, 1.0, 0.78, 0.78]);
    });

    test('decays previous by 0.78 when next is lower', () {
      final bars = MusicSpectrum.smoothBars(
        <double>[1.0, 1.0, 0.5, 0.2],
        <double>[0.0, 0.0, 0.0, 0.0],
      );
      _expectBarsCloseTo(bars, <double>[0.78, 0.78, 0.39, 0.156]);
    });

    test('compounds decay across frames', () {
      var bars = <double>[1.0];
      bars = MusicSpectrum.smoothBars(bars, <double>[0.0]);
      expect(bars.single, closeTo(0.78, 1e-12));
      bars = MusicSpectrum.smoothBars(bars, <double>[0.0]);
      expect(bars.single, closeTo(0.78 * 0.78, 1e-12));
      bars = MusicSpectrum.smoothBars(bars, <double>[0.0]);
      expect(bars.single, closeTo(0.78 * 0.78 * 0.78, 1e-12));
    });

    test('ignores previous when lengths differ', () {
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1, 1, 1], <double>[0, 0]),
        <double>[0, 0],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(const <double>[], <double>[0.4, 0.6]),
        <double>[0.4, 0.6],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1, 1, 1], <double>[0.5]),
        <double>[0.5],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1.0], <double>[0.1, 0.9, 0.5]),
        <double>[0.1, 0.9, 0.5],
      );
    });

    test('clamps results to 0..1 and tolerates non-finite values', () {
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(
          <double>[0.0, 0.0, 0.0],
          <double>[1.5, -0.5, 2.0],
        ),
        <double>[1.0, 0.0, 1.0],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1.0], <double>[0.0], decay: 1.5),
        <double>[1.0],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1.0], <double>[0.0], decay: -1.0),
        <double>[0.0],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[double.nan], <double>[0.0]),
        <double>[0.0],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[0.0], <double>[double.nan]),
        <double>[0.0],
      );
      // A non-finite next is treated as 0; the previous value still decays.
      expect(
        MusicSpectrum.smoothBars(<double>[1.0], <double>[double.nan]).single,
        closeTo(0.78, 1e-12),
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[0.0], <double>[double.infinity]),
        <double>[1.0],
      );
    });

    test('handles empty input, custom decay and leaves inputs untouched', () {
      expect(
        MusicSpectrum.smoothBars(const <double>[], const <double>[]),
        isEmpty,
      );
      expect(
        MusicSpectrum.smoothBars(<double>[1, 1], const <double>[]),
        isEmpty,
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1, 0.4], <double>[0, 0], decay: 0.5),
        <double>[0.5, 0.2],
      );
      _expectBarsCloseTo(
        MusicSpectrum.smoothBars(<double>[1, 1], <double>[0, 0], decay: 0),
        <double>[0, 0],
      );
      final previous = <double>[1.0, 0.5];
      final next = <double>[0.25, 0.75];
      final result = MusicSpectrum.smoothBars(previous, next);
      expect(previous, <double>[1.0, 0.5]);
      expect(next, <double>[0.25, 0.75]);
      result[0] = 9;
      expect(previous, <double>[1.0, 0.5]);
      expect(next, <double>[0.25, 0.75]);
    });
  });

  group('MusicSpectrum.start', () {
    test(
      'success activates with 32 zero bars and subscribes before channel start',
      () async {
        final ctx = _createSpectrum();
        final snapshots = <MusicSpectrumState>[];
        ctx.spectrum.state.addListener(
          () => snapshots.add(ctx.spectrum.state.value),
        );

        final outcome = await ctx.spectrum.start();

        expect(outcome, MusicSpectrumStartOutcome.started);
        final state = ctx.spectrum.state.value;
        expect(state.active, isTrue);
        expect(state.requesting, isFalse);
        expect(state.permissionDenied, isFalse);
        expect(state.unavailable, isFalse);
        expect(state.bars, hasLength(kSpectrumBarCount));
        expect(state.bars, everyElement(0.0));
        expect(state.samplingRate, 0);
        expect(() => state.bars.add(1.0), throwsUnsupportedError);
        expect(ctx.channel.methods, ['start']);
        expect(ctx.channel.subscriptionsWhenStartCalled, 1);
        expect(ctx.events.subscriptions, 1);
        expect(ctx.events.hasListener, isTrue);
        expect(ctx.events.cancels, 0);
        expect(snapshots, hasLength(2));
        expect(snapshots[0].requesting, isTrue);
        expect(snapshots[0].active, isFalse);
        expect(snapshots[0].bars, isEmpty);
        expect(snapshots[1], state);
      },
    );

    test(
      'permission denied returns permissionDenied and cancels the subscription',
      () async {
        final cases = <Map<String, dynamic>>[
          <String, dynamic>{'started': false, 'granted': false},
          <String, dynamic>{
            'started': false,
            'granted': false,
            'reason': 'no_permission',
          },
          <String, dynamic>{
            'started': false,
            'granted': false,
            'reason': 'cancelled',
          },
          <String, dynamic>{
            'started': false,
            'granted': false,
            'reason': 'unknown_reason',
          },
        ];
        for (final result in cases) {
          final ctx = _createSpectrum();
          ctx.channel.startResult = result;
          final outcome = await ctx.spectrum.start();
          expect(outcome, MusicSpectrumStartOutcome.permissionDenied);
          final state = ctx.spectrum.state.value;
          expect(state.permissionDenied, isTrue);
          expect(state.requesting, isFalse);
          expect(state.active, isFalse);
          expect(state.unavailable, isFalse);
          expect(state.bars, isEmpty);
          expect(state.samplingRate, 0);
          expect(ctx.channel.methods, ['start']);
          expect(ctx.events.subscriptions, 1);
          expect(ctx.events.cancels, 1);
          expect(ctx.events.hasListener, isFalse);
        }
      },
    );

    test(
      'no_activity returns unavailable and cancels the subscription',
      () async {
        final ctx = _createSpectrum();
        ctx.channel.startResult = <String, dynamic>{
          'started': false,
          'granted': false,
          'reason': 'no_activity',
        };
        final outcome = await ctx.spectrum.start();
        expect(outcome, MusicSpectrumStartOutcome.unavailable);
        final state = ctx.spectrum.state.value;
        expect(state.unavailable, isTrue);
        expect(state.permissionDenied, isFalse);
        expect(state.requesting, isFalse);
        expect(state.active, isFalse);
        expect(state.bars, isEmpty);
        expect(ctx.channel.methods, ['start']);
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);
      },
    );

    test('granted false with unavailable reason returns unavailable', () async {
      final ctx = _createSpectrum();
      ctx.channel.startResult = <String, dynamic>{
        'started': false,
        'granted': false,
        'reason': 'unavailable',
      };
      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.unavailable);
      final state = ctx.spectrum.state.value;
      expect(state.unavailable, isTrue);
      expect(state.permissionDenied, isFalse);
      expect(state.requesting, isFalse);
      expect(state.active, isFalse);
      expect(state.bars, isEmpty);
      expect(ctx.channel.methods, ['start']);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isFalse);
    });

    test('granted but started false returns unavailable', () async {
      for (final result in <Map<String, dynamic>>[
        <String, dynamic>{
          'started': false,
          'granted': true,
          'reason': 'unavailable',
        },
        <String, dynamic>{'started': false, 'granted': true},
      ]) {
        final ctx = _createSpectrum();
        ctx.channel.startResult = result;
        final outcome = await ctx.spectrum.start();
        expect(outcome, MusicSpectrumStartOutcome.unavailable);
        expect(ctx.spectrum.state.value.unavailable, isTrue);
        expect(ctx.spectrum.state.value.permissionDenied, isFalse);
        expect(ctx.spectrum.state.value.requesting, isFalse);
        expect(ctx.spectrum.state.value.bars, isEmpty);
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);
      }
    });

    test('malformed non-map start results return unavailable', () async {
      for (final raw in <Object?>[
        null,
        'oops',
        42,
        true,
        <Object?>[true],
      ]) {
        final ctx = _createSpectrum();
        ctx.channel.startResult = raw;
        final outcome = await ctx.spectrum.start();
        expect(outcome, MusicSpectrumStartOutcome.unavailable, reason: '$raw');
        final state = ctx.spectrum.state.value;
        expect(state.unavailable, isTrue, reason: '$raw');
        expect(state.requesting, isFalse, reason: '$raw');
        expect(state.active, isFalse, reason: '$raw');
        expect(state.bars, isEmpty, reason: '$raw');
        expect(ctx.channel.methods, ['start'], reason: '$raw');
        expect(ctx.events.cancels, 1, reason: '$raw');
        expect(ctx.events.hasListener, isFalse, reason: '$raw');
      }
    });

    test('tolerates non-boolean flags and non-string reason', () async {
      final wrongStarted = _createSpectrum();
      wrongStarted.channel.startResult = <String, dynamic>{
        'started': 'true',
        'granted': true,
      };
      expect(
        await wrongStarted.spectrum.start(),
        MusicSpectrumStartOutcome.unavailable,
      );
      expect(wrongStarted.spectrum.state.value.unavailable, isTrue);

      final wrongGranted = _createSpectrum();
      wrongGranted.channel.startResult = <String, dynamic>{
        'started': false,
        'granted': 'false',
      };
      expect(
        await wrongGranted.spectrum.start(),
        MusicSpectrumStartOutcome.unavailable,
      );
      expect(wrongGranted.spectrum.state.value.unavailable, isTrue);
      expect(wrongGranted.spectrum.state.value.permissionDenied, isFalse);

      final missingGranted = _createSpectrum();
      missingGranted.channel.startResult = <String, dynamic>{'started': true};
      expect(
        await missingGranted.spectrum.start(),
        MusicSpectrumStartOutcome.started,
      );
      expect(missingGranted.spectrum.state.value.active, isTrue);

      final numericReason = _createSpectrum();
      numericReason.channel.startResult = <String, dynamic>{
        'started': false,
        'granted': false,
        'reason': 123,
      };
      expect(
        await numericReason.spectrum.start(),
        MusicSpectrumStartOutcome.permissionDenied,
      );
      expect(numericReason.spectrum.state.value.permissionDenied, isTrue);
    });

    test('START_BUSY maps to busy without flagging unavailable', () async {
      final ctx = _createSpectrum();
      ctx.channel.startError = PlatformException(
        code: 'START_BUSY',
        message: '频谱授权请求进行中',
      );
      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.busy);
      final state = ctx.spectrum.state.value;
      expect(state.requesting, isFalse);
      expect(state.active, isFalse);
      expect(state.unavailable, isFalse);
      expect(state.permissionDenied, isFalse);
      expect(state.bars, isEmpty);
      expect(ctx.channel.methods, ['start']);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isFalse);
    });

    test('PlatformException maps to unavailable and never throws', () async {
      final ctx = _createSpectrum();
      ctx.channel.startError = PlatformException(
        code: 'start_failed',
        message: 'boom',
      );
      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.unavailable);
      final state = ctx.spectrum.state.value;
      expect(state.unavailable, isTrue);
      expect(state.requesting, isFalse);
      expect(state.active, isFalse);
      expect(state.permissionDenied, isFalse);
      expect(state.bars, isEmpty);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isFalse);
    });

    test(
      'MissingPluginException maps to unavailable and allows retry',
      () async {
        final ctx = _createSpectrum();
        ctx.channel.startError = MissingPluginException('no plugin');
        final first = await ctx.spectrum.start();
        expect(first, MusicSpectrumStartOutcome.unavailable);
        expect(ctx.spectrum.state.value.unavailable, isTrue);
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);

        ctx.channel.startError = null;
        final second = await ctx.spectrum.start();
        expect(second, MusicSpectrumStartOutcome.started);
        expect(ctx.spectrum.state.value.active, isTrue);
        expect(ctx.spectrum.state.value.unavailable, isFalse);
        expect(ctx.channel.methods, ['start', 'start']);
        expect(ctx.events.subscriptions, 2);
        expect(ctx.events.hasListener, isTrue);
      },
    );

    test('arbitrary exceptions map to unavailable', () async {
      final ctx = _createSpectrum();
      ctx.channel.startError = StateError('unexpected');
      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.unavailable);
      expect(ctx.spectrum.state.value.unavailable, isTrue);
      expect(ctx.spectrum.state.value.requesting, isFalse);
      expect(ctx.events.cancels, 1);
    });

    test('retry clears stale failure flags while requesting', () async {
      final ctx = _createSpectrum();
      ctx.channel.startResult = <String, dynamic>{
        'started': false,
        'granted': false,
      };
      expect(
        await ctx.spectrum.start(),
        MusicSpectrumStartOutcome.permissionDenied,
      );
      expect(ctx.spectrum.state.value.permissionDenied, isTrue);

      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      ctx.channel.startResult = _startedResult;
      final second = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;
      final requesting = ctx.spectrum.state.value;
      expect(requesting.requesting, isTrue);
      expect(requesting.permissionDenied, isFalse);
      expect(requesting.unavailable, isFalse);
      expect(requesting.active, isFalse);
      expect(requesting.bars, isEmpty);
      expect(ctx.events.subscriptions, 2);
      expect(ctx.events.hasListener, isTrue);

      gate.complete();
      expect(await second, MusicSpectrumStartOutcome.started);
      expect(ctx.spectrum.state.value.active, isTrue);
      expect(ctx.events.cancels, 1);
    });

    test(
      're-entrant start from failure notification subscribes cleanly',
      () async {
        final ctx = _createSpectrum();
        ctx.channel.startResult = <String, dynamic>{
          'started': false,
          'granted': false,
          'reason': 'no_permission',
        };
        Future<MusicSpectrumStartOutcome>? reentrant;
        var triggered = false;
        ctx.spectrum.state.addListener(() {
          if (!triggered && ctx.spectrum.state.value.permissionDenied) {
            triggered = true;
            ctx.channel.startResult = _startedResult;
            reentrant = ctx.spectrum.start();
          }
        });

        final first = await ctx.spectrum.start();

        expect(first, MusicSpectrumStartOutcome.permissionDenied);
        expect(triggered, isTrue);
        expect(reentrant, isNotNull);
        expect(await reentrant, MusicSpectrumStartOutcome.started);
        final state = ctx.spectrum.state.value;
        expect(state.active, isTrue);
        expect(state.permissionDenied, isFalse);
        expect(state.bars, hasLength(kSpectrumBarCount));
        expect(state.bars, everyElement(0.0));
        expect(ctx.channel.methods, ['start', 'start']);
        expect(ctx.events.subscriptions, 2);
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isTrue);
      },
    );

    test(
      'repeated start while active returns started without channel calls',
      () async {
        final ctx = _createSpectrum();
        expect(await ctx.spectrum.start(), MusicSpectrumStartOutcome.started);
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();
        final before = ctx.spectrum.state.value;
        expect(before.bars, everyElement(closeTo(1.0, 1e-9)));
        ctx.channel.calls.clear();

        final again = await ctx.spectrum.start();

        expect(again, MusicSpectrumStartOutcome.started);
        expect(ctx.channel.calls, isEmpty);
        expect(ctx.events.subscriptions, 1);
        expect(ctx.spectrum.state.value, before);
      },
    );

    test(
      'repeated start while requesting returns busy without channel calls',
      () async {
        final ctx = _createSpectrum();
        final gate = Completer<void>();
        ctx.channel.startGate = gate;
        ctx.channel.startStarted = Completer<void>();
        final first = ctx.spectrum.start();
        await ctx.channel.startStarted!.future;

        final second = await ctx.spectrum.start();

        expect(second, MusicSpectrumStartOutcome.busy);
        expect(ctx.channel.methods, ['start']);
        expect(ctx.events.subscriptions, 1);
        expect(ctx.spectrum.state.value.requesting, isTrue);
        gate.complete();
        expect(await first, MusicSpectrumStartOutcome.started);
        expect(ctx.spectrum.state.value.active, isTrue);
      },
    );

    test('event channel listen failure maps to unavailable', () async {
      final ctx = _createSpectrum();
      ctx.events.listenError = StateError('no event stream');
      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.unavailable);
      final state = ctx.spectrum.state.value;
      expect(state.unavailable, isTrue);
      expect(state.requesting, isFalse);
      expect(state.active, isFalse);
      expect(ctx.channel.calls, isEmpty);
      expect(ctx.events.subscriptions, 1);
      expect(ctx.events.cancels, 0);
    });

    test(
      'start after dispose returns failed without touching channel',
      () async {
        final ctx = _createSpectrum();
        ctx.spectrum.dispose();
        final outcome = await ctx.spectrum.start();
        expect(outcome, MusicSpectrumStartOutcome.failed);
        expect(ctx.channel.calls, isEmpty);
        expect(ctx.events.subscriptions, 0);
        expect(ctx.events.cancels, 0);
      },
    );
  });

  group('MusicSpectrum frames and events', () {
    test('frame updates bars and samplingRate after start', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 48000,
      });
      await _flush();

      var state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.requesting, isFalse);
      expect(state.permissionDenied, isFalse);
      expect(state.unavailable, isFalse);
      expect(state.samplingRate, 48000);
      expect(state.bars, hasLength(kSpectrumBarCount));
      for (final value in state.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
      expect(ctx.events.cancels, 0);
      expect(ctx.events.hasListener, isTrue);
      expect(ctx.channel.methods, ['start']);

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      state = ctx.spectrum.state.value;
      expect(state.samplingRate, 44100);
      for (final value in state.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
    });

    test('frames smooth attack and decay across multiple frames', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      for (final value in ctx.spectrum.state.value.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(0),
        'samplingRate': 44100,
      });
      await _flush();
      _expectBarsCloseTo(
        ctx.spectrum.state.value.bars,
        List<double>.filled(kSpectrumBarCount, 0.78),
      );

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(0),
        'samplingRate': 44100,
      });
      await _flush();
      _expectBarsCloseTo(
        ctx.spectrum.state.value.bars,
        List<double>.filled(kSpectrumBarCount, 0.78 * 0.78),
      );

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      for (final value in ctx.spectrum.state.value.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
    });

    test('frame aggregates the fft with log bands before smoothing', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      final fft = _fftAll(0, length: 1024);
      fft[100] = 255;
      final expected = MusicSpectrum.aggregateBars(fft, samplingRate: 44100);

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': fft,
        'samplingRate': 44100,
      });
      await _flush();
      var bars = ctx.spectrum.state.value.bars;
      _expectBarsCloseTo(bars, expected);
      expect(bars[21], closeTo(0.05, 1e-9));

      // Repeating the same frame holds the peak (no decay above next).
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': fft,
        'samplingRate': 44100,
      });
      await _flush();
      bars = ctx.spectrum.state.value.bars;
      _expectBarsCloseTo(bars, expected);
    });

    test('frame defaults invalid samplingRate to 44100', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      for (final bad in <Object?>[
        0,
        -48000,
        'bad',
        null,
        0.5,
        double.nan,
        double.infinity,
      ]) {
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': bad,
        });
        await _flush();
        expect(ctx.spectrum.state.value.samplingRate, 44100, reason: '$bad');
      }
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 48000.0,
      });
      await _flush();
      expect(ctx.spectrum.state.value.samplingRate, 48000);
    });

    test('frame normalizes milliHertz samplingRate to Hz', () async {
      final fft = _fftAll(0, length: 1024);
      fft[100] = 255; // 2153.3 Hz at 44.1 kHz -> bar 21.
      final expected44100 = MusicSpectrum.aggregateBars(
        fft,
        samplingRate: 44100,
      );

      final mhz = _createSpectrum();
      await mhz.spectrum.start();
      mhz.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': fft,
        'samplingRate': 44100000, // 44.1 kHz in milliHertz.
      });
      await _flush();
      expect(mhz.spectrum.state.value.samplingRate, 44100);
      _expectBarsCloseTo(mhz.spectrum.state.value.bars, expected44100);
      expect(mhz.spectrum.state.value.bars[21], closeTo(0.05, 1e-9));

      final hz = _createSpectrum();
      await hz.spectrum.start();
      hz.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': fft,
        'samplingRate': 44100,
      });
      await _flush();
      _expectBarsCloseTo(
        mhz.spectrum.state.value.bars,
        hz.spectrum.state.value.bars,
      );

      // 48 kHz in mHz matches a 48 kHz Hz frame.
      final expected48000 = MusicSpectrum.aggregateBars(
        fft,
        samplingRate: 48000,
      );
      final mhz48 = _createSpectrum();
      await mhz48.spectrum.start();
      mhz48.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': fft,
        'samplingRate': 48000000,
      });
      await _flush();
      expect(mhz48.spectrum.state.value.samplingRate, 48000);
      _expectBarsCloseTo(mhz48.spectrum.state.value.bars, expected48000);

      // A 15 kHz peak sent in mHz (96 MHz-mHz = 96 kHz) maps to bar 31.
      final highFft = _fftAll(0, length: 1024);
      highFft[320] = 255; // 15000 Hz at 96 kHz -> bar 31, 1/58 of the band.
      final high = _createSpectrum();
      await high.spectrum.start();
      high.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': highFft,
        'samplingRate': 96000000,
      });
      await _flush();
      expect(high.spectrum.state.value.samplingRate, 96000);
      final highBars = high.spectrum.state.value.bars;
      expect(highBars[31], closeTo(1 / 58, 1e-9));
      for (var i = 0; i < 31; i++) {
        expect(highBars[i], closeTo(0.0, 1e-9), reason: 'bar $i');
      }
    });

    test(
      'frame samplingRate mHz threshold keeps 384000 and divides 384001',
      () async {
        final ctx = _createSpectrum();
        await ctx.spectrum.start();
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 384000,
        });
        await _flush();
        expect(ctx.spectrum.state.value.samplingRate, 384000);

        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 384001,
        });
        await _flush();
        expect(ctx.spectrum.state.value.samplingRate, 384);

        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100000.0,
        });
        await _flush();
        expect(ctx.spectrum.state.value.samplingRate, 44100);

        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 8000,
        });
        await _flush();
        expect(ctx.spectrum.state.value.samplingRate, 8000);
      },
    );

    test('frame accepts numeric entries and clamps them to 0..255', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      final rawFft = List<dynamic>.filled(512, 0);
      rawFft[5] = -50; // Clamped to 0.
      rawFft[6] = 300; // Clamped to 255.
      rawFft[7] = 127.9; // Truncated to 127.
      rawFft[8] = 255.0;
      final cleaned = List<int>.filled(512, 0);
      cleaned[6] = 255;
      cleaned[7] = 127;
      cleaned[8] = 255;
      final expected = MusicSpectrum.aggregateBars(
        cleaned,
        samplingRate: 44100,
      );

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': rawFft,
        'samplingRate': 44100,
      });
      await _flush();

      _expectBarsCloseTo(ctx.spectrum.state.value.bars, expected);
    });

    test('malformed events and frames are ignored', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      final baseline = ctx.spectrum.state.value;
      expect(baseline.bars, everyElement(closeTo(1.0, 1e-9)));

      final malformed = <Object?>[
        null,
        42,
        'frame',
        <Object?>[],
        <String, dynamic>{},
        <String, dynamic>{'type': 'unknown', 'fft': _fftAll(255)},
        <String, dynamic>{'type': 7, 'fft': _fftAll(255)},
        <String, dynamic>{'type': 'frame'},
        <String, dynamic>{'type': 'frame', 'fft': 'not-a-list'},
        <String, dynamic>{
          'type': 'frame',
          'fft': <Object?>[255, 'x'],
          'samplingRate': 44100,
        },
        <String, dynamic>{
          'type': 'frame',
          'fft': <Object?>[255, null],
          'samplingRate': 44100,
        },
        <String, dynamic>{
          'type': 'frame',
          'fft': <Object?>[255, double.nan],
          'samplingRate': 44100,
        },
        <String, dynamic>{
          'type': 'frame',
          'fft': <Object?>[255, double.infinity],
          'samplingRate': 44100,
        },
      ];
      for (final event in malformed) {
        ctx.events.emit(event);
        await _flush();
        expect(ctx.spectrum.state.value, baseline, reason: '$event');
      }
      expect(ctx.channel.methods, ['start']);
      expect(ctx.events.cancels, 0);
      expect(ctx.events.hasListener, isTrue);
    });

    test('frame during requesting promotes state to active', () async {
      final ctx = _createSpectrum();
      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      final pending = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;
      expect(ctx.spectrum.state.value.requesting, isTrue);

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      var state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.requesting, isFalse);
      expect(state.samplingRate, 44100);
      for (final value in state.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }

      gate.complete();
      expect(await pending, MusicSpectrumStartOutcome.started);
      state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.requesting, isFalse);
      expect(state.bars, hasLength(kSpectrumBarCount));
      expect(state.bars, everyElement(0.0));
      expect(state.samplingRate, 0);
    });

    test('stopped session keeps active with zeroed 32 bars', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 48000,
      });
      await _flush();

      ctx.events.emit(<String, dynamic>{
        'type': 'stopped',
        'reason': 'session',
      });
      await _flush();

      final state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.requesting, isFalse);
      expect(state.permissionDenied, isFalse);
      expect(state.unavailable, isFalse);
      expect(state.bars, hasLength(kSpectrumBarCount));
      expect(state.bars, everyElement(0.0));
      expect(state.samplingRate, 48000);
      expect(ctx.events.cancels, 0);
      expect(ctx.events.hasListener, isTrue);
      expect(ctx.channel.methods, ['start']);

      // Still listening: the next music session's frames resume the bars.
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      expect(ctx.spectrum.state.value.active, isTrue);
      for (final value in ctx.spectrum.state.value.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
      expect(ctx.spectrum.state.value.samplingRate, 44100);
    });

    test('stopped session in idle state is ignored', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      // Gate the subscription cancel so the old listener is still attached
      // while the service state is already idle after stop().
      final gate = Completer<void>();
      ctx.events.cancelGate = gate;
      final stopping = ctx.spectrum.stop();
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isTrue);

      ctx.events.emit(<String, dynamic>{
        'type': 'stopped',
        'reason': 'session',
      });
      await _flush();
      expect(ctx.spectrum.state.value, const MusicSpectrumState());

      gate.complete();
      await stopping;
      expect(ctx.events.hasListener, isFalse);
      expect(ctx.channel.methods, ['start', 'stop']);
    });

    test('re-entrant start from stopped background reset is handled', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      Future<MusicSpectrumStartOutcome>? reentrant;
      var triggered = false;
      ctx.spectrum.state.addListener(() {
        if (!triggered &&
            ctx.spectrum.state.value == const MusicSpectrumState()) {
          triggered = true;
          reentrant = ctx.spectrum.start();
        }
      });

      ctx.events.emit(<String, dynamic>{
        'type': 'stopped',
        'reason': 'background',
      });
      await _flush();

      expect(triggered, isTrue);
      expect(reentrant, isNotNull);
      expect(await reentrant, MusicSpectrumStartOutcome.started);
      expect(ctx.spectrum.state.value.active, isTrue);
      expect(ctx.events.subscriptions, 2);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isTrue);
      expect(ctx.channel.methods, ['start', 'start']);
    });

    test(
      'stopped background deactivates and cancels the subscription',
      () async {
        final ctx = _createSpectrum();
        await ctx.spectrum.start();
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();

        ctx.events.emit(<String, dynamic>{
          'type': 'stopped',
          'reason': 'background',
        });
        await _flush();

        expect(ctx.spectrum.state.value, const MusicSpectrumState());
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);
        expect(ctx.channel.methods, ['start']);

        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();
        expect(ctx.spectrum.state.value, const MusicSpectrumState());

        final restarted = await ctx.spectrum.start();
        expect(restarted, MusicSpectrumStartOutcome.started);
        expect(ctx.events.subscriptions, 2);
        expect(ctx.events.hasListener, isTrue);
        expect(ctx.channel.methods, ['start', 'start']);
        expect(ctx.spectrum.state.value.active, isTrue);
      },
    );

    test(
      'stopped with missing or other reason deactivates and cancels',
      () async {
        final reasons = <Object?>[null, 42, 'done', ''];
        for (final reason in reasons) {
          final ctx = _createSpectrum();
          await ctx.spectrum.start();
          ctx.events.emit(<String, dynamic>{
            'type': 'stopped',
            'reason': ?reason,
          });
          await _flush();
          expect(ctx.spectrum.state.value, const MusicSpectrumState());
          expect(ctx.events.cancels, 1, reason: '$reason');
          expect(ctx.events.hasListener, isFalse, reason: '$reason');
          expect(ctx.channel.methods, ['start'], reason: '$reason');
        }
      },
    );

    test(
      'stopped background during in-flight start discards the late result',
      () async {
        final ctx = _createSpectrum();
        final gate = Completer<void>();
        ctx.channel.startGate = gate;
        ctx.channel.startStarted = Completer<void>();
        final pending = ctx.spectrum.start();
        await ctx.channel.startStarted!.future;

        ctx.events.emit(<String, dynamic>{
          'type': 'stopped',
          'reason': 'background',
        });
        await _flush();
        expect(ctx.spectrum.state.value, const MusicSpectrumState());
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);

        gate.complete();
        expect(await pending, MusicSpectrumStartOutcome.failed);
        expect(ctx.spectrum.state.value, const MusicSpectrumState());
      },
    );

    test('stream errors are ignored and later frames still update', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.events.emitError(StateError('stream error'));
      ctx.events.emitError(PlatformException(code: 'bad'));
      await _flush();
      var state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.bars, hasLength(kSpectrumBarCount));
      expect(state.bars, everyElement(0.0));
      expect(ctx.events.hasListener, isTrue);

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      for (final value in state.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
    });
  });

  group('MusicSpectrum.stop', () {
    test(
      'stop after active sends native stop, cancels and resets state',
      () async {
        final ctx = _createSpectrum();
        await ctx.spectrum.start();
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();
        final snapshots = <MusicSpectrumState>[];
        ctx.spectrum.state.addListener(
          () => snapshots.add(ctx.spectrum.state.value),
        );

        await ctx.spectrum.stop();

        expect(ctx.spectrum.state.value, const MusicSpectrumState());
        expect(ctx.channel.methods, ['start', 'stop']);
        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);
        expect(snapshots, [const MusicSpectrumState()]);

        await ctx.spectrum.stop();
        await ctx.spectrum.stop();
        expect(ctx.channel.methods, ['start', 'stop']);
        expect(ctx.events.cancels, 1);
        expect(snapshots, hasLength(1));
      },
    );

    test('stop while requesting discards a late started result', () async {
      final ctx = _createSpectrum();
      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      final pending = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;
      final snapshots = <MusicSpectrumState>[];
      ctx.spectrum.state.addListener(
        () => snapshots.add(ctx.spectrum.state.value),
      );

      final stopping = ctx.spectrum.stop();
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
      await stopping;
      expect(ctx.channel.methods, ['start', 'stop']);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isFalse);
      expect(snapshots, [const MusicSpectrumState()]);

      gate.complete();
      expect(await pending, MusicSpectrumStartOutcome.failed);
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
      expect(snapshots, [const MusicSpectrumState()]);
    });

    test('stop while requesting discards a late PlatformException', () async {
      final ctx = _createSpectrum();
      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      ctx.channel.startError = PlatformException(code: 'START_BUSY');
      final pending = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;

      await ctx.spectrum.stop();
      gate.complete();

      expect(await pending, MusicSpectrumStartOutcome.failed);
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
      expect(ctx.channel.methods, ['start', 'stop']);
      expect(ctx.events.cancels, 1);
    });

    test('idle stop makes zero channel calls', () async {
      final ctx = _createSpectrum();
      var notifications = 0;
      ctx.spectrum.state.addListener(() => notifications++);

      await ctx.spectrum.stop();
      await ctx.spectrum.stop();

      expect(ctx.channel.calls, isEmpty);
      expect(ctx.events.subscriptions, 0);
      expect(ctx.events.cancels, 0);
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
      expect(notifications, 0);
    });

    test('stop clears terminal failure state without channel calls', () async {
      for (final result in <Object?>[
        <String, dynamic>{'started': false, 'granted': false},
        <String, dynamic>{
          'started': false,
          'granted': false,
          'reason': 'no_activity',
        },
      ]) {
        final ctx = _createSpectrum();
        ctx.channel.startResult = result;
        await ctx.spectrum.start();
        expect(ctx.spectrum.state.value, isNot(const MusicSpectrumState()));
        ctx.channel.calls.clear();

        await ctx.spectrum.stop();

        expect(ctx.channel.calls, isEmpty, reason: '$result');
        expect(ctx.spectrum.state.value, const MusicSpectrumState());
        expect(ctx.events.cancels, 1, reason: '$result');
      }
    });

    test('stop swallows channel errors and still resets state', () async {
      for (final error in <Object?>[
        PlatformException(code: 'stop_failed'),
        MissingPluginException('no plugin'),
        StateError('unexpected'),
      ]) {
        final ctx = _createSpectrum();
        await ctx.spectrum.start();
        ctx.channel.stopError = error;

        await ctx.spectrum.stop();

        expect(ctx.spectrum.state.value, const MusicSpectrumState());
        expect(ctx.events.cancels, 1, reason: '$error');
        expect(ctx.events.hasListener, isFalse, reason: '$error');
        expect(ctx.channel.methods, ['start', 'stop'], reason: '$error');

        await ctx.spectrum.stop();
        expect(ctx.channel.methods, ['start', 'stop']);
      }
    });

    test('stop during in-flight start then a new start succeeds', () async {
      final ctx = _createSpectrum();
      final firstGate = Completer<void>();
      ctx.channel.startGate = firstGate;
      ctx.channel.startStarted = Completer<void>();
      final first = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;

      await ctx.spectrum.stop();
      expect(ctx.channel.methods, ['start', 'stop']);
      expect(ctx.events.cancels, 1);
      expect(ctx.spectrum.state.value, const MusicSpectrumState());

      ctx.channel.startGate = null;
      ctx.channel.startStarted = null;
      final second = await ctx.spectrum.start();
      expect(second, MusicSpectrumStartOutcome.started);
      expect(ctx.channel.methods, ['start', 'stop', 'start']);
      expect(ctx.events.subscriptions, 2);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isTrue);
      final activeState = ctx.spectrum.state.value;
      expect(activeState.active, isTrue);
      expect(activeState.bars, hasLength(kSpectrumBarCount));

      firstGate.complete();
      expect(await first, MusicSpectrumStartOutcome.failed);
      expect(ctx.spectrum.state.value, activeState);
      expect(ctx.events.subscriptions, 2);
      expect(ctx.events.hasListener, isTrue);
    });

    test('re-entrant start from stop reset notification is handled', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      Future<MusicSpectrumStartOutcome>? reentrant;
      var triggered = false;
      ctx.spectrum.state.addListener(() {
        if (!triggered &&
            ctx.spectrum.state.value == const MusicSpectrumState()) {
          triggered = true;
          reentrant = ctx.spectrum.start();
        }
      });

      await ctx.spectrum.stop();

      expect(triggered, isTrue);
      expect(reentrant, isNotNull);
      // Native stop is dispatched before the re-entrant native start.
      expect(ctx.channel.methods, ['start', 'stop', 'start']);
      expect(ctx.events.subscriptions, 2);
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isTrue);
      expect(await reentrant, MusicSpectrumStartOutcome.started);
      final state = ctx.spectrum.state.value;
      expect(state.active, isTrue);
      expect(state.requesting, isFalse);
      expect(state.bars, hasLength(kSpectrumBarCount));
      expect(state.bars, everyElement(0.0));

      ctx.events.emit(<String, dynamic>{
        'type': 'frame',
        'fft': _fftAll(255),
        'samplingRate': 44100,
      });
      await _flush();
      for (final value in ctx.spectrum.state.value.bars) {
        expect(value, closeTo(1.0, 1e-9));
      }
    });
  });

  group('MusicSpectrum.dispose', () {
    test(
      'dispose after active cancels subscription and disposes the notifier',
      () async {
        final ctx = _createSpectrum();
        await ctx.spectrum.start();
        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();

        ctx.spectrum.dispose();
        ctx.spectrum.dispose();

        expect(ctx.events.cancels, 1);
        expect(ctx.events.hasListener, isFalse);
        expect(ctx.channel.methods, ['start']);
        expect(
          () => ctx.spectrum.state.addListener(() {}),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('disposed'),
            ),
          ),
        );

        ctx.events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(0),
          'samplingRate': 44100,
        });
        await _flush();
        expect(ctx.spectrum.state.value.bars, hasLength(kSpectrumBarCount));
        expect(ctx.spectrum.state.value.bars.first, closeTo(1.0, 1e-9));
      },
    );

    test('after dispose stop is a no-op and start returns failed', () async {
      final ctx = _createSpectrum();
      await ctx.spectrum.start();
      ctx.channel.calls.clear();
      ctx.spectrum.dispose();

      await ctx.spectrum.stop();
      expect(ctx.channel.calls, isEmpty);
      expect(ctx.events.cancels, 1);

      final outcome = await ctx.spectrum.start();
      expect(outcome, MusicSpectrumStartOutcome.failed);
      expect(ctx.channel.calls, isEmpty);
      expect(ctx.events.subscriptions, 1);
      expect(ctx.spectrum.state.value.active, isTrue);
    });

    test('dispose during in-flight start discards the late result', () async {
      final ctx = _createSpectrum();
      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      final pending = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;

      ctx.spectrum.dispose();
      expect(ctx.events.cancels, 1);
      expect(ctx.events.hasListener, isFalse);

      gate.complete();
      expect(await pending, MusicSpectrumStartOutcome.failed);
      expect(ctx.channel.methods, ['start']);
      final state = ctx.spectrum.state.value;
      expect(state.active, isFalse);
      expect(state.requesting, isTrue);
    });

    test('dispose during in-flight start discards a late error', () async {
      final ctx = _createSpectrum();
      final gate = Completer<void>();
      ctx.channel.startGate = gate;
      ctx.channel.startStarted = Completer<void>();
      ctx.channel.startError = PlatformException(code: 'boom');
      final pending = ctx.spectrum.start();
      await ctx.channel.startStarted!.future;

      ctx.spectrum.dispose();
      gate.complete();

      expect(await pending, MusicSpectrumStartOutcome.failed);
      expect(ctx.channel.methods, ['start']);
      expect(ctx.spectrum.state.value.unavailable, isFalse);
      expect(ctx.spectrum.state.value.requesting, isTrue);
    });

    test('dispose is idempotent and safe before any start', () async {
      final ctx = _createSpectrum();
      ctx.spectrum.dispose();
      ctx.spectrum.dispose();
      await ctx.spectrum.stop();
      expect(await ctx.spectrum.start(), MusicSpectrumStartOutcome.failed);
      expect(ctx.channel.calls, isEmpty);
      expect(ctx.events.subscriptions, 0);
      expect(ctx.events.cancels, 0);
      expect(ctx.spectrum.state.value, const MusicSpectrumState());
    });
  });

  group('default channel wiring', () {
    test('default channels route through PlatformChannels', () async {
      final calls = <({String channel, String method, dynamic args})>[];
      final events = _FakeSpectrumEvents();
      PlatformChannels.invoke = (channel, method, args) async {
        calls.add((channel: channel, method: method, args: args));
        if (channel == kMusicSpectrumChannel && method == 'start') {
          return <String, dynamic>{'started': true, 'granted': true};
        }
        return null;
      };
      PlatformChannels.events = (channel) {
        calls.add((channel: channel, method: 'listen', args: null));
        return events.controller.stream;
      };
      final spectrum = MusicSpectrum();
      addTearDown(spectrum.dispose);
      try {
        expect(await spectrum.start(), MusicSpectrumStartOutcome.started);
        expect(spectrum.state.value.active, isTrue);

        events.emit(<String, dynamic>{
          'type': 'frame',
          'fft': _fftAll(255),
          'samplingRate': 44100,
        });
        await _flush();
        expect(spectrum.state.value.bars, hasLength(kSpectrumBarCount));
        expect(spectrum.state.value.bars, everyElement(closeTo(1.0, 1e-9)));

        await spectrum.stop();
        expect(spectrum.state.value, const MusicSpectrumState());
        expect(calls.map((call) => (call.channel, call.method)).toList(), [
          (kMusicSpectrumFramesChannel, 'listen'),
          (kMusicSpectrumChannel, 'start'),
          (kMusicSpectrumChannel, 'stop'),
        ]);
      } finally {
        PlatformChannels.invoke = null;
        PlatformChannels.events = null;
        await events.close();
      }
    });
  });
}
