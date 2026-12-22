import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/services/music_audio_fx.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/platform_channel.dart';

const List<double> _hz5 = <double>[60, 230, 910, 3600, 14000];

List<EqualizerBand> _bands5({int minMb = -1500, int maxMb = 1500}) => [
  for (var i = 0; i < _hz5.length; i++)
    EqualizerBand(index: i, centerHz: _hz5[i], minMb: minMb, maxMb: maxMb),
];

Map<String, dynamic> _probe5({
  bool available = true,
  List<EqualizerBand>? bands,
}) => <String, dynamic>{
  'available': available,
  'bands': [
    for (final band in bands ?? _bands5())
      <String, dynamic>{
        'index': band.index,
        'centerHz': band.centerHz,
        'minMb': band.minMb,
        'maxMb': band.maxMb,
      },
  ],
};

class _FakeChannel extends AppMethodChannel {
  _FakeChannel() : super('fqapp/music_audio_fx');

  final List<MethodCall> calls = <MethodCall>[];
  Object? probeResult;
  Object? probeError;
  Object? applyError;
  Object? releaseError;
  Completer<void>? probeGate;
  Completer<void>? probeStarted;
  Completer<void>? applyGate;
  Completer<void>? applyStarted;
  Completer<void>? releaseGate;
  Completer<void>? releaseStarted;

  List<String> get methods => [for (final call in calls) call.method];

  List<Map<String, dynamic>> applyArgs() => [
    for (final call in calls)
      if (call.method == 'apply')
        Map<String, dynamic>.from(call.arguments as Map),
  ];

  static void _signal(Completer<void>? completer) {
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(MethodCall(method, arguments));
    switch (method) {
      case 'probe':
        _signal(probeStarted);
        final gate = probeGate;
        if (gate != null) await gate.future;
        if (probeError != null) throw probeError!;
        return probeResult as T?;
      case 'apply':
        _signal(applyStarted);
        final gate = applyGate;
        if (gate != null) await gate.future;
        if (applyError != null) throw applyError!;
        return true as T?;
      case 'release':
        _signal(releaseStarted);
        final gate = releaseGate;
        if (gate != null) await gate.future;
        if (releaseError != null) throw releaseError!;
        return null;
      default:
        return null;
    }
  }
}

class _FakeStore extends MusicLibraryStore {
  _FakeStore({Map<String, dynamic>? initial})
    : stored = initial == null ? null : Map<String, dynamic>.of(initial);

  Map<String, dynamic>? stored;
  bool ready = true;
  int warmUps = 0;
  final List<Map<String, dynamic>> saves = <Map<String, dynamic>>[];
  Object? warmUpError;
  Object? readError;
  Object? saveError;
  Completer<void>? warmUpGate;
  Completer<void>? warmUpStarted;

  @override
  bool get isReady => ready;

  @override
  Future<void> warmUp() async {
    warmUps++;
    if (warmUpStarted != null && !warmUpStarted!.isCompleted) {
      warmUpStarted!.complete();
    }
    final gate = warmUpGate;
    if (gate != null) await gate.future;
    if (warmUpError != null) throw warmUpError!;
  }

  @override
  Map<String, dynamic>? equalizerConfig() {
    if (readError != null) throw readError!;
    if (!ready) return null;
    final raw = stored;
    return raw == null ? null : Map<String, dynamic>.of(raw);
  }

  @override
  Future<void> saveEqualizerConfig(Map<String, dynamic> config) async {
    if (saveError != null) throw saveError!;
    if (!ready) throw StateError('音乐库存储不可用');
    saves.add(Map<String, dynamic>.of(config));
    stored = Map<String, dynamic>.of(config);
  }
}

({MusicAudioFx fx, _FakeChannel channel, _FakeStore store}) _createFx({
  Map<String, dynamic>? stored,
  Object? probe,
  _FakeStore? store,
}) {
  final channel = _FakeChannel()..probeResult = probe ?? _probe5();
  final resolvedStore = store ?? _FakeStore(initial: stored);
  final fx = MusicAudioFx(channel: channel, library: resolvedStore);
  addTearDown(() {
    try {
      fx.dispose();
    } catch (_) {}
  });
  return (fx: fx, channel: channel, store: resolvedStore);
}

class _BrokenHive extends Fake implements HiveInterface {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      return Future<Box<dynamic>>.error(StateError('box unavailable'));
    }
    return super.noSuchMethod(invocation);
  }
}

class _FailPutHive extends Fake implements HiveInterface {
  bool failPut = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      final name = invocation.positionalArguments.first as String;
      return Hive.openBox<dynamic>(
        name,
      ).then((inner) => _FailPutBox(inner, this));
    }
    return super.noSuchMethod(invocation);
  }
}

class _FailPutBox extends Fake implements Box<dynamic> {
  _FailPutBox(this._inner, this._hive);

  final Box<dynamic> _inner;
  final _FailPutHive _hive;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) {
    if (_hive.failPut) {
      return Future<void>.error(HiveError('simulated put failure'));
    }
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);
}

void main() {
  group('presets and models', () {
    test('preset order and catalog exclude custom', () {
      expect(kEqualizerPresetOrder, [
        'flat',
        'pop',
        'rock',
        'classical',
        'vocal',
        'bass',
        'custom',
      ]);
      expect(kEqualizerPresets.map((preset) => preset.id).toList(), [
        'flat',
        'pop',
        'rock',
        'classical',
        'vocal',
        'bass',
      ]);
    });

    test(
      'equalizerPresetForId resolves built-ins and rejects custom/unknown',
      () {
        for (final id in [
          'flat',
          'pop',
          'rock',
          'classical',
          'vocal',
          'bass',
        ]) {
          expect(equalizerPresetForId(id)?.id, id);
        }
        expect(equalizerPresetForId('custom'), isNull);
        expect(equalizerPresetForId('unknown'), isNull);
        expect(equalizerPresetForId(''), isNull);
      },
    );

    test('preset curves use ten ascending anchors and stay within 12 dB', () {
      const expectedHz = <double>[
        31,
        62,
        125,
        250,
        500,
        1000,
        2000,
        4000,
        8000,
        16000,
      ];
      for (final preset in kEqualizerPresets) {
        expect(
          preset.points.map((point) => point.hz).toList(),
          expectedHz,
          reason: preset.id,
        );
        for (final point in preset.points) {
          expect(point.db, inInclusiveRange(-12, 12), reason: preset.id);
        }
      }
      expect(
        equalizerPresetForId('flat')!.points.every((point) => point.db == 0),
        isTrue,
      );
      final bass = equalizerPresetForId('bass')!.points;
      expect(
        bass.take(3).map((point) => point.db),
        everyElement(inInclusiveRange(6, 9)),
      );
      final vocal = equalizerPresetForId('vocal')!.points;
      expect(vocal[5].db, 5);
      expect(vocal[6].db, 5);
    });

    test('flat preset maps standard 10 bands to zero millibels', () {
      const hz = <double>[31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
      final bands = [
        for (var i = 0; i < hz.length; i++)
          EqualizerBand(index: i, centerHz: hz[i], minMb: -1200, maxMb: 1200),
      ];
      expect(
        equalizerPresetForId('flat')!.levelsFor(bands),
        List<int>.filled(10, 0),
      );
    });

    test('pop preset at the 10 anchor frequencies yields exact dB levels', () {
      const hz = <double>[31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
      final bands = [
        for (var i = 0; i < hz.length; i++)
          EqualizerBand(index: i, centerHz: hz[i], minMb: -1500, maxMb: 1500),
      ];
      expect(equalizerPresetForId('pop')!.levelsFor(bands), [
        200,
        300,
        200,
        0,
        -100,
        100,
        300,
        400,
        300,
        200,
      ]);
    });

    test('levelsFor interpolates linearly across non-anchor bands', () {
      final bands = _bands5();
      expect(equalizerPresetForId('pop')!.levelsFor(bands), [
        294,
        32,
        64,
        380,
        225,
      ]);
      expect(equalizerPresetForId('rock')!.levelsFor(bands), [
        506,
        48,
        64,
        460,
        525,
      ]);
      expect(equalizerPresetForId('bass')!.levelsFor(bands), [
        806,
        432,
        18,
        -180,
        -375,
      ]);
    });

    test('levelsFor interpolates across synthetic anchors', () {
      const preset = EqualizerPreset(
        id: 'test',
        points: <({double hz, int db})>[
          (hz: 100, db: 0),
          (hz: 200, db: 4),
          (hz: 400, db: -2),
        ],
      );
      const hz = <double>[50, 100, 150, 200, 300, 400, 800];
      final bands = [
        for (var i = 0; i < hz.length; i++)
          EqualizerBand(index: i, centerHz: hz[i], minMb: -1500, maxMb: 1500),
      ];
      expect(preset.levelsFor(bands), [0, 0, 200, 400, 100, -200, -200]);
    });

    test('levelsFor returns empty for empty bands', () {
      for (final preset in kEqualizerPresets) {
        expect(preset.levelsFor(const <EqualizerBand>[]), isEmpty);
      }
    });

    test('levelsFor clamps millibels to each band range', () {
      final bands = [
        const EqualizerBand(index: 0, centerHz: 31, minMb: -50, maxMb: 150),
        const EqualizerBand(index: 1, centerHz: 62, minMb: 850, maxMb: 900),
        const EqualizerBand(index: 2, centerHz: 16000, minMb: -200, maxMb: 200),
      ];
      expect(equalizerPresetForId('bass')!.levelsFor(bands), [150, 850, -200]);
    });

    test('EqualizerConfig defaults, copyWith and toMap', () {
      const base = EqualizerConfig();
      expect(base.enabled, isFalse);
      expect(base.presetId, 'flat');
      expect(base.levelsMb, isEmpty);
      final copy = base.copyWith(
        enabled: true,
        presetId: 'rock',
        levelsMb: [100, -200],
      );
      expect(copy.enabled, isTrue);
      expect(copy.presetId, 'rock');
      expect(copy.levelsMb, [100, -200]);
      expect(copy.toMap(), {
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [100, -200],
      });
      final partial = copy.copyWith(enabled: false);
      expect(partial.enabled, isFalse);
      expect(partial.presetId, 'rock');
      expect(partial.levelsMb, [100, -200]);
      expect(base.enabled, isFalse);
    });

    test('EqualizerConfig.fromMap rejects non-map values', () {
      expect(EqualizerConfig.fromMap(null), isNull);
      expect(EqualizerConfig.fromMap('oops'), isNull);
      expect(EqualizerConfig.fromMap(42), isNull);
      expect(EqualizerConfig.fromMap([1, 2]), isNull);
    });

    test('EqualizerConfig.fromMap parses valid maps and only true enables', () {
      final parsed = EqualizerConfig.fromMap({
        'enabled': true,
        'presetId': 'vocal',
        'levelsMb': [100, -250, 0],
      })!;
      expect(parsed.enabled, isTrue);
      expect(parsed.presetId, 'vocal');
      expect(parsed.levelsMb, [100, -250, 0]);
      expect(EqualizerConfig.fromMap({'enabled': 'true'})!.enabled, isFalse);
      expect(EqualizerConfig.fromMap({'enabled': 1})!.enabled, isFalse);
      final empty = EqualizerConfig.fromMap({})!;
      expect(empty.enabled, isFalse);
      expect(empty.presetId, 'flat');
      expect(empty.levelsMb, isEmpty);
    });

    test('EqualizerConfig.fromMap falls back on unknown preset ids', () {
      expect(EqualizerConfig.fromMap({'presetId': 'jazz'})!.presetId, 'flat');
      expect(EqualizerConfig.fromMap({'presetId': ''})!.presetId, 'flat');
      expect(EqualizerConfig.fromMap({'presetId': 12})!.presetId, 'flat');
      expect(
        EqualizerConfig.fromMap({'presetId': ' custom '})!.presetId,
        'custom',
      );
      expect(EqualizerConfig.fromMap({'presetId': 'rock'})!.presetId, 'rock');
    });

    test('EqualizerConfig.fromMap keeps finite numeric levels only', () {
      final parsed = EqualizerConfig.fromMap({
        'levelsMb': [
          100,
          '200',
          null,
          3.9,
          true,
          double.nan,
          double.infinity,
          -50,
        ],
      })!;
      expect(parsed.levelsMb, [100, 3, -50]);
      expect(EqualizerConfig.fromMap({'levelsMb': 'x'})!.levelsMb, isEmpty);
      expect(EqualizerConfig.fromMap({'levelsMb': 123})!.levelsMb, isEmpty);
      expect(
        EqualizerConfig.fromMap({'levelsMb': <Object?>[]})!.levelsMb,
        isEmpty,
      );
    });

    test(
      'EqualizerConfig.fromMap tolerates non-string keys and huge doubles',
      () {
        final parsed = EqualizerConfig.fromMap(<Object?, Object?>{
          'enabled': true,
          1: 'ignored',
          'presetId': 'rock',
          'levelsMb': [1e300, -1e300, 100],
        });
        expect(parsed, isNotNull);
        expect(parsed!.enabled, isTrue);
        expect(parsed.presetId, 'rock');
        const huge = 1e300;
        expect(parsed.levelsMb, [huge.toInt(), (-huge).toInt(), 100]);
        expect(
          EqualizerConfig.fromMap(<Object?, Object?>{
            1: 2,
            'enabled': true,
          })!.levelsMb,
          isEmpty,
        );
      },
    );

    test('EqualizerState.copyWith replaces fields and copies bands', () {
      const band = EqualizerBand(
        index: 0,
        centerHz: 60,
        minMb: -1500,
        maxMb: 1500,
      );
      const state = EqualizerState(available: false);
      final copy = state.copyWith(
        available: true,
        bands: const <EqualizerBand>[band],
        config: const EqualizerConfig(
          enabled: true,
          presetId: 'rock',
          levelsMb: <int>[100],
        ),
      );
      expect(copy.available, isTrue);
      expect(copy.bands.single.index, 0);
      expect(copy.config.presetId, 'rock');
      expect(copy.config.levelsMb, [100]);
      final same = copy.copyWith();
      expect(same.available, isTrue);
      expect(same.bands.single.centerHz, 60.0);
      expect(same.config.presetId, 'rock');
      final disabled = copy.copyWith(available: false);
      expect(disabled.available, isFalse);
      expect(disabled.config.presetId, 'rock');
    });

    test('EqualizerPreset with empty points returns clamped zeros', () {
      const preset = EqualizerPreset(id: 'empty', points: []);
      final bands = [
        const EqualizerBand(index: 0, centerHz: 60, minMb: 50, maxMb: 100),
        const EqualizerBand(index: 1, centerHz: 230, minMb: -1500, maxMb: 1500),
      ];
      expect(preset.levelsFor(bands), [50, 0]);
      expect(preset.levelsFor(const <EqualizerBand>[]), isEmpty);
    });
  });

  group('MusicAudioFx.load', () {
    test('probes, normalizes flat levels, applies and persists', () async {
      final ctx = _createFx();
      final states = <EqualizerState>[];
      ctx.fx.state.addListener(() => states.add(ctx.fx.state.value));

      final result = await ctx.fx.load();

      expect(result.available, isTrue);
      expect(result.bands, hasLength(5));
      expect(result.bands.first.index, 0);
      expect(result.bands.first.centerHz, 60.0);
      expect(result.bands.first.minMb, -1500);
      expect(result.bands.first.maxMb, 1500);
      expect(result.config.enabled, isFalse);
      expect(result.config.presetId, 'flat');
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(ctx.channel.methods, ['probe', 'apply']);
      expect(ctx.channel.applyArgs().single, {
        'enabled': false,
        'levelsMb': [0, 0, 0, 0, 0],
      });
      expect(ctx.store.warmUps, 1);
      expect(ctx.store.saves.single, {
        'enabled': false,
        'presetId': 'flat',
        'levelsMb': [0, 0, 0, 0, 0],
      });
      expect(ctx.fx.state.value, same(result));
      expect(states, [result]);
    });

    test('keeps stored levels when their length matches the bands', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [100, 200, 300, 400, 500],
        },
      );
      final result = await ctx.fx.load();
      expect(result.available, isTrue);
      expect(result.config.enabled, isTrue);
      expect(result.config.presetId, 'custom');
      expect(result.config.levelsMb, [100, 200, 300, 400, 500]);
      expect(ctx.channel.applyArgs().single, {
        'enabled': true,
        'levelsMb': [100, 200, 300, 400, 500],
      });
      expect(ctx.store.saves, isEmpty);
    });

    test('recomputes built-in preset levels when length mismatches', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [9999, 9999],
        },
      );
      final result = await ctx.fx.load();
      expect(result.config.presetId, 'rock');
      expect(result.config.levelsMb, [506, 48, 64, 460, 525]);
      expect(ctx.channel.applyArgs().single, {
        'enabled': true,
        'levelsMb': [506, 48, 64, 460, 525],
      });
      expect(ctx.store.saves.single, {
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [506, 48, 64, 460, 525],
      });
    });

    test('clamps and pads custom levels to the band count', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [9999, -9999],
        },
      );
      final result = await ctx.fx.load();
      expect(result.config.presetId, 'custom');
      expect(result.config.levelsMb, [1500, -1500, 0, 0, 0]);
      expect(ctx.channel.applyArgs().single, {
        'enabled': true,
        'levelsMb': [1500, -1500, 0, 0, 0],
      });
      expect(ctx.store.saves.single['levelsMb'], [1500, -1500, 0, 0, 0]);
    });

    test('marks unavailable without applying when probe declines', () async {
      final ctx = _createFx(
        probe: {'available': false, 'bands': []},
        stored: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [0, 0, 0, 0, 0],
        },
      );
      final result = await ctx.fx.load();
      expect(result.available, isFalse);
      expect(result.bands, isEmpty);
      expect(result.config.enabled, isTrue);
      expect(result.config.presetId, 'rock');
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(ctx.channel.methods, ['probe']);
      expect(ctx.store.saves, isEmpty);
    });

    test(
      'treats available results with no valid bands as unavailable',
      () async {
        final ctx = _createFx(
          probe: {
            'available': true,
            'bands': [
              {'index': 0, 'centerHz': 0, 'minMb': -1500, 'maxMb': 1500},
              {'index': 1, 'centerHz': '230', 'minMb': -1500, 'maxMb': 1500},
              {'index': 2, 'centerHz': 230, 'minMb': 1500, 'maxMb': -1500},
              'bad',
              null,
              {'index': 3, 'centerHz': 910},
            ],
          },
        );
        final result = await ctx.fx.load();
        expect(result.available, isFalse);
        expect(result.bands, isEmpty);
        expect(ctx.channel.methods, ['probe']);
      },
    );

    test(
      'rejects non-contiguous band entries and keeps only the prefix',
      () async {
        final ctx = _createFx(
          probe: {
            'available': true,
            'bands': [
              {'index': 0, 'centerHz': 60, 'minMb': -1500, 'maxMb': 1500},
              {
                'index': 1,
                'centerHz': double.nan,
                'minMb': -1500,
                'maxMb': 1500,
              },
              {'index': 2, 'centerHz': 910.0, 'minMb': -900, 'maxMb': 600},
              {'index': 3, 'centerHz': 4000, 'minMb': -500, 'maxMb': '500'},
              {'index': 4, 'centerHz': 14000, 'minMb': -1200, 'maxMb': 1200},
            ],
          },
        );
        final result = await ctx.fx.load();
        expect(result.available, isTrue);
        expect(result.bands.map((band) => band.index).toList(), [0]);
        expect(result.bands.single.centerHz, 60.0);
        expect(result.config.levelsMb, [0]);
        for (var i = 0; i < result.bands.length; i++) {
          expect(result.bands[i].index, i);
        }
      },
    );

    test('rejects negative, fractional and duplicate band indices', () async {
      final ctx = _createFx(
        probe: {
          'available': true,
          'bands': [
            {'index': -1, 'centerHz': 31, 'minMb': -1500, 'maxMb': 1500},
            {'index': 1.5, 'centerHz': 62, 'minMb': -1500, 'maxMb': 1500},
            {'index': '2', 'centerHz': 125, 'minMb': -1500, 'maxMb': 1500},
            {'index': 1, 'centerHz': 230, 'minMb': -1500, 'maxMb': 1500},
            {'index': 0, 'centerHz': 60, 'minMb': -1500, 'maxMb': 1500},
            {'index': 0.0, 'centerHz': 60, 'minMb': -1500, 'maxMb': 1500},
            {'index': 1.0, 'centerHz': 230, 'minMb': -1500, 'maxMb': 1500},
            {'index': 3, 'centerHz': 910, 'minMb': -1500, 'maxMb': 1500},
          ],
        },
      );
      final result = await ctx.fx.load();
      expect(result.available, isTrue);
      expect(result.bands.map((band) => band.index).toList(), [0, 1]);
      expect(result.bands.map((band) => band.centerHz).toList(), [60.0, 230.0]);
      expect(result.config.levelsMb, [0, 0]);
    });

    test('probe with only invalid indices is unavailable', () async {
      final ctx = _createFx(
        probe: {
          'available': true,
          'bands': [
            {'index': -1, 'centerHz': 60, 'minMb': -1500, 'maxMb': 1500},
            {'index': 1.5, 'centerHz': 230, 'minMb': -1500, 'maxMb': 1500},
            {'index': 2, 'centerHz': 910, 'minMb': -1500, 'maxMb': 1500},
            {'index': '0', 'centerHz': 60, 'minMb': -1500, 'maxMb': 1500},
          ],
        },
      );
      final result = await ctx.fx.load();
      expect(result.available, isFalse);
      expect(result.bands, isEmpty);
      expect(ctx.channel.methods, ['probe']);
    });

    test(
      'clamps equal-length stored levels and persists the clamped values',
      () async {
        final ctx = _createFx(
          probe: _probe5(bands: _bands5(minMb: -1200, maxMb: 1200)),
          stored: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [9999, -9999, 100, -100, 0],
          },
        );
        final result = await ctx.fx.load();
        expect(result.config.levelsMb, [1200, -1200, 100, -100, 0]);
        expect(ctx.channel.applyArgs().single, {
          'enabled': true,
          'levelsMb': [1200, -1200, 100, -100, 0],
        });
        expect(ctx.store.saves.single, {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [1200, -1200, 100, -100, 0],
        });
      },
    );

    test('degrades on PlatformException from probe', () async {
      final ctx = _createFx();
      ctx.channel.probeError = PlatformException(
        code: 'probe_failed',
        message: 'boom',
      );
      final result = await ctx.fx.load();
      expect(result.available, isFalse);
      expect(result.bands, isEmpty);
      expect(ctx.channel.methods, ['probe']);
    });

    test('treats malformed probe payloads as unavailable', () async {
      for (final raw in <Object?>[
        null,
        'nope',
        42,
        [1],
        {'available': 'true'},
        {'available': true, 'bands': 'x'},
        {'available': true, 'bands': []},
      ]) {
        final channel = _FakeChannel()..probeResult = raw;
        final fx = MusicAudioFx(channel: channel, library: _FakeStore());
        final result = await fx.load();
        expect(result.available, isFalse, reason: '$raw');
        expect(result.bands, isEmpty, reason: '$raw');
        expect(channel.methods, ['probe'], reason: '$raw');
        fx.dispose();
      }
    });

    test('still updates state and persists when apply fails', () async {
      final ctx = _createFx();
      ctx.channel.applyError = PlatformException(code: 'apply_failed');
      final result = await ctx.fx.load();
      expect(result.available, isTrue);
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(ctx.channel.methods, ['probe', 'apply']);
      expect(ctx.store.saves, hasLength(1));
      expect(ctx.fx.state.value, same(result));
    });

    test(
      'MissingPluginException marks channel missing and skips later calls',
      () async {
        final ctx = _createFx();
        ctx.channel.probeError = MissingPluginException('missing');
        final first = await ctx.fx.load();
        expect(first.available, isFalse);
        final second = await ctx.fx.load();
        expect(second.available, isFalse);
        expect(ctx.channel.methods, ['probe']);
        final applied = await ctx.fx.applyPreset('rock');
        expect(applied.config.enabled, isTrue);
        expect(applied.config.presetId, 'rock');
        expect(ctx.channel.methods, ['probe']);
        expect(ctx.store.saves, hasLength(1));
      },
    );

    test('survives storage warm-up and read failures with defaults', () async {
      final channel = _FakeChannel()..probeResult = _probe5();
      final store = _FakeStore()
        ..warmUpError = StateError('warmup')
        ..readError = StateError('read');
      final fx = MusicAudioFx(channel: channel, library: store);
      addTearDown(fx.dispose);
      final result = await fx.load();
      expect(result.available, isTrue);
      expect(result.config.enabled, isFalse);
      expect(result.config.presetId, 'flat');
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(store.warmUps, 1);
      expect(store.saves, isEmpty);
    });

    test(
      'config load failure does not latch and retries after recovery',
      () async {
        final store =
            _FakeStore(
                initial: {
                  'enabled': true,
                  'presetId': 'rock',
                  'levelsMb': [506, 48, 64, 460, 525],
                },
              )
              ..ready = false
              ..warmUpError = StateError('not ready');
        final ctx = _createFx(store: store);
        final first = await ctx.fx.load();
        expect(first.available, isTrue);
        expect(first.config.enabled, isFalse);
        expect(first.config.presetId, 'flat');
        expect(first.config.levelsMb, [0, 0, 0, 0, 0]);
        expect(store.saves, isEmpty);
        expect(store.stored!['presetId'], 'rock');

        store.ready = true;
        store.warmUpError = null;
        final second = await ctx.fx.load();
        expect(second.available, isTrue);
        expect(second.config.enabled, isTrue);
        expect(second.config.presetId, 'rock');
        expect(second.config.levelsMb, [506, 48, 64, 460, 525]);
        expect(store.saves, isEmpty);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [506, 48, 64, 460, 525],
        });
        expect(store.warmUps, 2);
      },
    );

    test('concurrent load calls share one config warm-up', () async {
      final store = _FakeStore(
        initial: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [506, 48, 64, 460, 525],
        },
      );
      final ctx = _createFx(store: store);
      final results = await Future.wait([ctx.fx.load(), ctx.fx.load()]);
      expect(results[0].config.presetId, 'rock');
      expect(results[1].config.presetId, 'rock');
      expect(store.warmUps, 1);
      expect(ctx.channel.methods, ['probe', 'apply', 'probe', 'apply']);
    });

    test('survives persistence failure after normalization', () async {
      final ctx = _createFx();
      ctx.store.saveError = StateError('disk full');
      final result = await ctx.fx.load();
      expect(result.available, isTrue);
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(ctx.store.saves, isEmpty);
      expect(ctx.fx.state.value.config.levelsMb, [0, 0, 0, 0, 0]);
    });
  });

  group('MusicAudioFx mutations', () {
    test(
      'applyPreset loads first, enables and persists preset levels',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': false,
            'presetId': 'flat',
            'levelsMb': [0, 0, 0, 0, 0],
          },
        );
        final result = await ctx.fx.applyPreset('pop');
        expect(result.available, isTrue);
        expect(result.config.enabled, isTrue);
        expect(result.config.presetId, 'pop');
        expect(result.config.levelsMb, [294, 32, 64, 380, 225]);
        expect(ctx.channel.methods, ['probe', 'apply', 'apply']);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [294, 32, 64, 380, 225],
        });
        expect(ctx.store.saves.last, {
          'enabled': true,
          'presetId': 'pop',
          'levelsMb': [294, 32, 64, 380, 225],
        });
        expect(ctx.fx.state.value.config.presetId, 'pop');
      },
    );

    test(
      'applyPreset custom keeps normalized existing levels and enables',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': false,
            'presetId': 'rock',
            'levelsMb': [9999, -9999, 50, 0, 0],
          },
        );
        final result = await ctx.fx.applyPreset('custom');
        expect(result.config.enabled, isTrue);
        expect(result.config.presetId, 'custom');
        expect(result.config.levelsMb, [1500, -1500, 50, 0, 0]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [1500, -1500, 50, 0, 0],
        });
        expect(ctx.store.saves.last, {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [1500, -1500, 50, 0, 0],
        });
      },
    );

    test(
      'applyPreset ignores unknown ids without touching channel or state',
      () async {
        final ctx = _createFx();
        final before = ctx.fx.state.value;
        var notifications = 0;
        ctx.fx.state.addListener(() => notifications++);
        final result = await ctx.fx.applyPreset('jazz');
        expect(result, same(before));
        expect(ctx.fx.state.value, same(before));
        expect(ctx.channel.calls, isEmpty);
        expect(ctx.store.warmUps, 0);
        expect(ctx.store.saves, isEmpty);
        expect(notifications, 0);
      },
    );

    test('applyPreset updates memory and storage when unavailable', () async {
      final ctx = _createFx(
        probe: {'available': false, 'bands': []},
        stored: {'enabled': false, 'presetId': 'flat', 'levelsMb': []},
      );
      final result = await ctx.fx.applyPreset('rock');
      expect(result.available, isFalse);
      expect(result.bands, isEmpty);
      expect(result.config.enabled, isTrue);
      expect(result.config.presetId, 'rock');
      expect(result.config.levelsMb, isEmpty);
      expect(ctx.channel.methods, ['probe']);
      expect(ctx.store.saves.single, {
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [],
      });
    });

    test(
      'setBandLevel clamps target, marks custom and keeps enabled',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'flat',
            'levelsMb': [0, 0, 0, 0, 0],
          },
        );
        final result = await ctx.fx.setBandLevel(2, 9999);
        expect(result.config.presetId, 'custom');
        expect(result.config.enabled, isTrue);
        expect(result.config.levelsMb, [0, 0, 1500, 0, 0]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [0, 0, 1500, 0, 0],
        });
        expect(ctx.store.saves.single, {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [0, 0, 1500, 0, 0],
        });
        final lowered = await ctx.fx.setBandLevel(0, -9999);
        expect(lowered.config.levelsMb, [-1500, 0, 1500, 0, 0]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [-1500, 0, 1500, 0, 0],
        });
        expect(ctx.channel.methods, ['probe', 'apply', 'apply', 'apply']);
      },
    );

    test('setBandLevel ignores out-of-range indices and empty bands', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'flat',
          'levelsMb': [10, 20, 30, 40, 50],
        },
      );
      await ctx.fx.load();
      ctx.channel.calls.clear();
      final before = ctx.fx.state.value;
      expect(await ctx.fx.setBandLevel(-1, 100), same(before));
      expect(await ctx.fx.setBandLevel(5, 100), same(before));
      expect(ctx.channel.calls, isEmpty);
      expect(ctx.store.saves, isEmpty);

      final hidden = _createFx(probe: {'available': false, 'bands': []});
      final result = await hidden.fx.setBandLevel(0, 100);
      expect(result.available, isFalse);
      expect(result.config.levelsMb, isEmpty);
      expect(hidden.channel.methods, ['probe']);
      expect(hidden.store.saves, isEmpty);
    });

    test('setBandLevel clamps other out-of-range copied levels', () async {
      final ctx = _createFx(
        probe: _probe5(bands: _bands5(minMb: -1200, maxMb: 1200)),
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [5000, -5000, 100, 0, 0],
        },
      );
      final result = await ctx.fx.setBandLevel(2, 300);
      expect(result.config.levelsMb, [1200, -1200, 300, 0, 0]);
      expect(ctx.channel.applyArgs().last, {
        'enabled': true,
        'levelsMb': [1200, -1200, 300, 0, 0],
      });
      expect(ctx.store.saves.last, {
        'enabled': true,
        'presetId': 'custom',
        'levelsMb': [1200, -1200, 300, 0, 0],
      });
    });

    test(
      'setEnabled(true) custom pads short stored levels to band count',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': false,
            'presetId': 'custom',
            'levelsMb': [150],
          },
        );
        final result = await ctx.fx.setEnabled(true);
        expect(result.config.enabled, isTrue);
        expect(result.config.presetId, 'custom');
        expect(result.config.levelsMb, [150, 0, 0, 0, 0]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [150, 0, 0, 0, 0],
        });
      },
    );

    test('setBandLevel pads short custom levels and sets target', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [150],
        },
      );
      final result = await ctx.fx.setBandLevel(4, 250);
      expect(result.config.presetId, 'custom');
      expect(result.config.levelsMb, [150, 0, 0, 0, 250]);
      expect(ctx.channel.applyArgs().last, {
        'enabled': true,
        'levelsMb': [150, 0, 0, 0, 250],
      });
    });

    test('serialized mutations keep call order and last preset wins', () async {
      final channel = _FakeChannel()..probeResult = _probe5();
      final store = _FakeStore(
        initial: {
          'enabled': false,
          'presetId': 'flat',
          'levelsMb': [0, 0, 0, 0, 0],
        },
      );
      final fx = MusicAudioFx(channel: channel, library: store);
      addTearDown(fx.dispose);
      await fx.load();
      channel.calls.clear();
      channel.applyGate = Completer<void>();
      channel.applyStarted = Completer<void>();

      final first = fx.setBandLevel(0, 100);
      await channel.applyStarted!.future;
      final second = fx.applyPreset('rock');
      channel.applyGate!.complete();
      final results = await Future.wait([first, second]);

      expect(results[0].config.presetId, 'custom');
      expect(results[0].config.levelsMb, [100, 0, 0, 0, 0]);
      expect(results[1].config.presetId, 'rock');
      expect(results[1].config.levelsMb, [506, 48, 64, 460, 525]);
      expect(fx.state.value.config.presetId, 'rock');
      expect(store.saves.map((save) => save['presetId']).toList(), [
        'custom',
        'rock',
      ]);
      expect(store.saves.last['levelsMb'], [506, 48, 64, 460, 525]);
      expect(channel.applyArgs().map((args) => args['levelsMb']).toList(), [
        [100, 0, 0, 0, 0],
        [506, 48, 64, 460, 525],
      ]);
    });

    test(
      'load queued with a write does not overwrite the later mutation',
      () async {
        final channel = _FakeChannel()
          ..probeResult = _probe5()
          ..probeGate = Completer<void>()
          ..probeStarted = Completer<void>();
        final store = _FakeStore(
          initial: {
            'enabled': false,
            'presetId': 'flat',
            'levelsMb': [0, 0, 0, 0, 0],
          },
        );
        final fx = MusicAudioFx(channel: channel, library: store);
        addTearDown(fx.dispose);

        final loadFuture = fx.load();
        await channel.probeStarted!.future;
        final presetFuture = fx.applyPreset('rock');
        channel.probeGate!.complete();
        final results = await Future.wait([loadFuture, presetFuture]);

        expect(results[0].config.presetId, 'flat');
        expect(results[1].config.presetId, 'rock');
        expect(fx.state.value.config.presetId, 'rock');
        expect(store.saves.last['presetId'], 'rock');
      },
    );

    test('load after a write keeps the newer configuration', () async {
      final channel = _FakeChannel()..probeResult = _probe5();
      final store = _FakeStore(
        initial: {
          'enabled': false,
          'presetId': 'flat',
          'levelsMb': [0, 0, 0, 0, 0],
        },
      );
      final fx = MusicAudioFx(channel: channel, library: store);
      addTearDown(fx.dispose);
      await fx.load();
      channel.calls.clear();
      channel.applyGate = Completer<void>();
      channel.applyStarted = Completer<void>();

      final writeFuture = fx.applyPreset('rock');
      await channel.applyStarted!.future;
      final loadFuture = fx.load();
      channel.applyGate!.complete();
      final results = await Future.wait([writeFuture, loadFuture]);

      expect(results[0].config.presetId, 'rock');
      expect(results[1].config.presetId, 'rock');
      expect(results[1].config.levelsMb, [506, 48, 64, 460, 525]);
      expect(fx.state.value.config.presetId, 'rock');
      expect(store.saves.last['presetId'], 'rock');
    });

    test(
      'setEnabled(true) enables and applies current preset levels',
      () async {
        final ctx = _createFx(
          stored: {'enabled': false, 'presetId': 'vocal', 'levelsMb': []},
        );
        final result = await ctx.fx.setEnabled(true);
        expect(result.config.enabled, isTrue);
        expect(result.config.presetId, 'vocal');
        expect(result.config.levelsMb, [-206, 68, 464, 420, 50]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [-206, 68, 464, 420, 50],
        });
        expect(ctx.store.saves.last, {
          'enabled': true,
          'presetId': 'vocal',
          'levelsMb': [-206, 68, 464, 420, 50],
        });
      },
    );

    test(
      'setEnabled(false) preserves levels and applies enabled false',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [100, 200, 300, 400, 500],
          },
        );
        final result = await ctx.fx.setEnabled(false);
        expect(result.config.enabled, isFalse);
        expect(result.config.presetId, 'custom');
        expect(result.config.levelsMb, [100, 200, 300, 400, 500]);
        expect(ctx.channel.applyArgs().last, {
          'enabled': false,
          'levelsMb': [100, 200, 300, 400, 500],
        });
        expect(ctx.store.saves.single, {
          'enabled': false,
          'presetId': 'custom',
          'levelsMb': [100, 200, 300, 400, 500],
        });
      },
    );

    test('setEnabled(true) works without apply when unavailable', () async {
      final ctx = _createFx(
        probe: {'available': false, 'bands': []},
        stored: {
          'enabled': false,
          'presetId': 'custom',
          'levelsMb': [100],
        },
      );
      final result = await ctx.fx.setEnabled(true);
      expect(result.available, isFalse);
      expect(result.config.enabled, isTrue);
      expect(result.config.presetId, 'custom');
      expect(result.config.levelsMb, isEmpty);
      expect(ctx.channel.methods, ['probe']);
      expect(ctx.store.saves.single, {
        'enabled': true,
        'presetId': 'custom',
        'levelsMb': [],
      });
    });

    test('reset restores flat zero levels and disables the effect', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [506, 48, 64, 460, 525],
        },
      );
      final result = await ctx.fx.reset();
      expect(result.config.enabled, isFalse);
      expect(result.config.presetId, 'flat');
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
      expect(ctx.channel.applyArgs().last, {
        'enabled': false,
        'levelsMb': [0, 0, 0, 0, 0],
      });
      expect(ctx.store.saves.single, {
        'enabled': false,
        'presetId': 'flat',
        'levelsMb': [0, 0, 0, 0, 0],
      });
    });

    test('reset persists flat disabled config even when unavailable', () async {
      final ctx = _createFx(
        probe: {'available': false, 'bands': []},
        stored: {
          'enabled': true,
          'presetId': 'bass',
          'levelsMb': [900],
        },
      );
      final result = await ctx.fx.reset();
      expect(result.available, isFalse);
      expect(result.config.enabled, isFalse);
      expect(result.config.presetId, 'flat');
      expect(result.config.levelsMb, isEmpty);
      expect(ctx.channel.methods, ['probe']);
      expect(ctx.store.saves.single, {
        'enabled': false,
        'presetId': 'flat',
        'levelsMb': [],
      });
    });

    test(
      'mutations update state and apply even when persistence fails',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'flat',
            'levelsMb': [0, 0, 0, 0, 0],
          },
        );
        await ctx.fx.load();
        ctx.store.saveError = StateError('save failed');
        final result = await ctx.fx.applyPreset('bass');
        expect(result.config.presetId, 'bass');
        expect(result.config.enabled, isTrue);
        expect(result.config.levelsMb, [806, 432, 18, -180, -375]);
        expect(ctx.store.saves, isEmpty);
        expect(ctx.channel.applyArgs().last, {
          'enabled': true,
          'levelsMb': [806, 432, 18, -180, -375],
        });
      },
    );

    test('state notifies once per committed mutation', () async {
      final ctx = _createFx(
        stored: {
          'enabled': false,
          'presetId': 'flat',
          'levelsMb': [0, 0, 0, 0, 0],
        },
      );
      final snapshots = <EqualizerState>[];
      ctx.fx.state.addListener(() => snapshots.add(ctx.fx.state.value));

      await ctx.fx.load();
      expect(snapshots, hasLength(1));
      expect(snapshots.last.available, isTrue);

      await ctx.fx.applyPreset('jazz');
      expect(snapshots, hasLength(1));

      await ctx.fx.applyPreset('rock');
      expect(snapshots, hasLength(2));
      expect(snapshots.last.config.presetId, 'rock');

      await ctx.fx.setBandLevel(9, 100);
      expect(snapshots, hasLength(2));

      await ctx.fx.setBandLevel(0, 120);
      expect(snapshots, hasLength(3));
      expect(snapshots.last.config.presetId, 'custom');
      expect(snapshots.last.config.levelsMb.first, 120);

      await ctx.fx.setEnabled(false);
      expect(snapshots, hasLength(4));
      expect(snapshots.last.config.enabled, isFalse);

      await ctx.fx.reset();
      expect(snapshots, hasLength(5));
      expect(snapshots.last.config.presetId, 'flat');
      expect(snapshots.last.config.levelsMb, everyElement(0));
    });
  });

  group('MusicAudioFx session hooks', () {
    test(
      'attachSession is silent when disabled and detach is a no-op',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': false,
            'presetId': 'rock',
            'levelsMb': [506, 48, 64, 460, 525],
          },
        );
        await ctx.fx.attachSession();
        expect(ctx.channel.calls, isEmpty);
        expect(ctx.store.warmUps, 1);
        expect(ctx.store.saves, isEmpty);
        await ctx.fx.detach();
        expect(ctx.channel.calls, isEmpty);
      },
    );

    test(
      'attachSession applies custom levels and detach releases once',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [100, 200, 300, 400, 500],
          },
        );
        await ctx.fx.attachSession();
        expect(ctx.channel.methods, ['apply']);
        expect(ctx.channel.applyArgs().single, {
          'enabled': true,
          'levelsMb': [100, 200, 300, 400, 500],
        });
        expect(ctx.store.warmUps, 1);
        expect(ctx.store.saves, isEmpty);
        expect(ctx.fx.state.value.available, isFalse);

        await ctx.fx.detach();
        expect(ctx.channel.methods, ['apply', 'release']);
        await ctx.fx.detach();
        expect(ctx.channel.methods, ['apply', 'release']);
      },
    );

    test(
      'attachSession probes when built-in levels are not normalized yet',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'rock',
            'levelsMb': [506, 48, 64, 460, 525],
          },
        );
        await ctx.fx.attachSession();
        expect(ctx.channel.methods, ['probe', 'apply']);
        expect(ctx.channel.applyArgs().single, {
          'enabled': true,
          'levelsMb': [506, 48, 64, 460, 525],
        });
        expect(ctx.store.saves, isEmpty);
        expect(ctx.fx.state.value.available, isTrue);
        expect(ctx.fx.state.value.config.presetId, 'rock');
        await ctx.fx.detach();
        expect(ctx.channel.methods, ['probe', 'apply', 'release']);
      },
    );

    test('attachSession loads to fill missing built-in levels', () async {
      final ctx = _createFx(
        stored: {'enabled': true, 'presetId': 'bass', 'levelsMb': []},
      );
      await ctx.fx.attachSession();
      expect(ctx.channel.methods, ['probe', 'apply']);
      expect(ctx.channel.applyArgs().single, {
        'enabled': true,
        'levelsMb': [806, 432, 18, -180, -375],
      });
      expect(ctx.store.saves.single['levelsMb'], [806, 432, 18, -180, -375]);
      expect(ctx.fx.state.value.available, isTrue);
    });

    test('attachSession applies cached levels directly once loaded', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [506, 48, 64, 460, 525],
        },
      );
      await ctx.fx.load();
      ctx.channel.calls.clear();
      await ctx.fx.attachSession();
      expect(ctx.channel.methods, ['apply']);
      expect(ctx.channel.applyArgs().single, {
        'enabled': true,
        'levelsMb': [506, 48, 64, 460, 525],
      });
      expect(ctx.store.saves, isEmpty);
    });

    test(
      'attachSession applies custom config without probing empty levels',
      () async {
        final ctx = _createFx(
          stored: {'enabled': true, 'presetId': 'custom', 'levelsMb': []},
        );
        await ctx.fx.attachSession();
        expect(ctx.channel.methods, ['apply']);
        expect(ctx.channel.applyArgs().single, {
          'enabled': true,
          'levelsMb': [],
        });
        await ctx.fx.detach();
        expect(ctx.channel.methods, ['apply', 'release']);
      },
    );

    test(
      'attachSession swallows apply failures and still tracks session',
      () async {
        final ctx = _createFx(
          stored: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [100],
          },
        );
        ctx.channel.applyError = PlatformException(code: 'boom');
        await ctx.fx.attachSession();
        expect(ctx.channel.methods, ['apply']);
        await ctx.fx.detach();
        expect(ctx.channel.methods, ['apply', 'release']);
      },
    );

    test('detach swallows release failures and stays idempotent', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [100],
        },
      );
      await ctx.fx.attachSession();
      ctx.channel.releaseError = PlatformException(code: 'release_failed');
      await ctx.fx.detach();
      await ctx.fx.detach();
      expect(ctx.channel.methods, ['apply', 'release']);
    });

    test(
      'detach during in-flight attach config load cancels without calls',
      () async {
        final store =
            _FakeStore(
                initial: {
                  'enabled': true,
                  'presetId': 'custom',
                  'levelsMb': [100, 200, 300, 400, 500],
                },
              )
              ..warmUpGate = Completer<void>()
              ..warmUpStarted = Completer<void>();
        final ctx = _createFx(store: store);
        final attachFuture = ctx.fx.attachSession();
        await store.warmUpStarted!.future;
        await ctx.fx.detach();
        store.warmUpGate!.complete();
        await attachFuture;
        expect(ctx.channel.calls, isEmpty);
        await ctx.fx.detach();
        expect(ctx.channel.calls, isEmpty);
      },
    );

    test(
      'detach during in-flight attach load probe cancels without apply',
      () async {
        final channel = _FakeChannel()
          ..probeResult = _probe5()
          ..probeGate = Completer<void>()
          ..probeStarted = Completer<void>();
        final store = _FakeStore(
          initial: {
            'enabled': true,
            'presetId': 'rock',
            'levelsMb': [506, 48, 64, 460, 525],
          },
        );
        final fx = MusicAudioFx(channel: channel, library: store);
        addTearDown(fx.dispose);
        final attachFuture = fx.attachSession();
        await channel.probeStarted!.future;
        await fx.detach();
        channel.probeGate!.complete();
        await attachFuture;
        expect(channel.methods, ['probe']);
        expect(fx.state.value.available, isFalse);
        await fx.detach();
        expect(channel.methods, ['probe']);
      },
    );

    test(
      'detach during in-flight attach apply releases once and clears state',
      () async {
        final channel = _FakeChannel()
          ..probeResult = _probe5()
          ..applyGate = Completer<void>()
          ..applyStarted = Completer<void>();
        final store = _FakeStore(
          initial: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [100, 200, 300, 400, 500],
          },
        );
        final fx = MusicAudioFx(channel: channel, library: store);
        addTearDown(fx.dispose);
        final attachFuture = fx.attachSession();
        await channel.applyStarted!.future;
        await fx.detach();
        channel.applyGate!.complete();
        await attachFuture;
        expect(channel.methods, ['apply', 'release']);
        await fx.detach();
        expect(channel.methods, ['apply', 'release']);
      },
    );

    test('consecutive attach attach detach releases exactly once', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'custom',
          'levelsMb': [100],
        },
      );
      await ctx.fx.attachSession();
      await ctx.fx.attachSession();
      expect(ctx.channel.methods, ['apply', 'apply']);
      await ctx.fx.detach();
      expect(ctx.channel.methods, ['apply', 'apply', 'release']);
    });

    test('attachSession degrades on MissingPluginException', () async {
      final ctx = _createFx(
        stored: {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [506, 48, 64, 460, 525],
        },
      );
      ctx.channel.probeError = MissingPluginException('no plugin');
      await ctx.fx.attachSession();
      expect(ctx.channel.methods, ['probe']);
      expect(ctx.fx.state.value.available, isFalse);
      await ctx.fx.detach();
      expect(ctx.channel.methods, ['probe']);
    });

    test('dispose disposes the state notifier and is idempotent', () async {
      final channel = _FakeChannel()..probeResult = _probe5();
      final fx = MusicAudioFx(channel: channel, library: _FakeStore());
      fx.dispose();
      fx.dispose();
      expect(
        () => fx.state.addListener(() {}),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('disposed'),
          ),
        ),
      );
      final result = await fx.load();
      expect(result.available, isFalse);
      await fx.attachSession();
      await fx.detach();
      expect(channel.calls, isEmpty);
    });

    test('dispose during in-flight probe leaves state untouched', () async {
      final channel = _FakeChannel()
        ..probeResult = _probe5()
        ..probeGate = Completer<void>()
        ..probeStarted = Completer<void>();
      final fx = MusicAudioFx(channel: channel, library: _FakeStore());
      var notifications = 0;
      fx.state.addListener(() => notifications++);
      final loadFuture = fx.load();
      await channel.probeStarted!.future;
      fx.dispose();
      fx.dispose();
      channel.probeGate!.complete();
      final result = await loadFuture;
      expect(result.available, isFalse);
      expect(fx.state.value.available, isFalse);
      expect(notifications, 0);
      expect(channel.methods, ['probe']);
      final after = await fx.load();
      expect(after.available, isFalse);
      expect(channel.methods, ['probe']);
    });

    test(
      'dispose during in-flight apply skips persist and state write',
      () async {
        final channel = _FakeChannel()
          ..probeResult = _probe5()
          ..applyGate = Completer<void>()
          ..applyStarted = Completer<void>();
        final store = _FakeStore();
        final fx = MusicAudioFx(channel: channel, library: store);
        var notifications = 0;
        fx.state.addListener(() => notifications++);
        final future = fx.setBandLevel(0, 120);
        await channel.applyStarted!.future;
        fx.dispose();
        channel.applyGate!.complete();
        final result = await future;
        expect(result.available, isFalse);
        expect(fx.state.value.available, isFalse);
        expect(store.saves, isEmpty);
        expect(notifications, 0);
        expect(channel.methods, ['probe', 'apply']);
      },
    );

    test('default channel routes through PlatformChannels.invoke', () async {
      final calls = <({String channel, String method, dynamic args})>[];
      PlatformChannels.invoke = (channel, method, args) async {
        calls.add((channel: channel, method: method, args: args));
        if (channel == 'fqapp/music_audio_fx' && method == 'probe') {
          return _probe5();
        }
        if (channel == 'fqapp/music_audio_fx' && method == 'apply') {
          return true;
        }
        return null;
      };
      addTearDown(() => PlatformChannels.invoke = null);
      final fx = MusicAudioFx(
        library: _FakeStore(
          initial: {
            'enabled': true,
            'presetId': 'custom',
            'levelsMb': [10, 20, 30, 40, 50],
          },
        ),
      );
      addTearDown(fx.dispose);
      await fx.attachSession();
      await fx.load();
      await fx.detach();
      expect(calls.map((call) => call.channel).toSet(), {
        'fqapp/music_audio_fx',
      });
      expect(calls.map((call) => call.method).toList(), [
        'apply',
        'probe',
        'apply',
        'release',
      ]);
    });
  });

  group('MusicLibraryStore state:equalizer persistence', () {
    late Directory temp;
    late MusicLibraryStore store;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fqapp-eq-store-');
      Hive.init(temp.path);
      store = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await store.warmUp();
    });

    tearDown(() async {
      await Hive.close();
      try {
        await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
      } catch (_) {}
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    });

    test('saveEqualizerConfig round-trips without side effects', () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('state:playback', {
        'queueIds': ['music_a'],
        'index': 2,
        'positionMs': 500,
      });
      await box.put('track:music_a', {
        'id': 'music_a',
        'title': 'A',
        'filePath': '/tmp/a.mp3',
        'sourceName': 'a.mp3',
        'sizeBytes': 4,
        'addedAt': 1,
      });
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [100, -200, 300],
      };

      await store.saveEqualizerConfig(config);

      expect(box.get('state:equalizer'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_a']);
      expect(playback?.index, 2);
      expect(playback?.positionMs, 500);
      expect(store.trackById('music_a'), isNotNull);

      final read = store.equalizerConfig();
      expect(read, config);
      read!['enabled'] = false;
      (read['levelsMb'] as List).add(999);
      expect(store.equalizerConfig(), config);
    });

    test('equalizerConfig tolerates missing and corrupt records', () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(store.equalizerConfig(), isNull);
      for (final raw in <Object?>[
        'oops',
        42,
        [1, 2],
        true,
      ]) {
        await box.put('state:equalizer', raw);
        expect(store.equalizerConfig(), isNull, reason: '$raw');
      }
      await box.put('state:equalizer', {
        'enabled': true,
        'presetId': 'bass',
        'levelsMb': [1],
      });
      expect(store.equalizerConfig(), {
        'enabled': true,
        'presetId': 'bass',
        'levelsMb': [1],
      });
      await box.delete('state:equalizer');
      expect(store.equalizerConfig(), isNull);
    });

    test(
      'saveEqualizerConfig throws StateError when box is unavailable',
      () async {
        final unavailable = MusicLibraryStore(
          hive: _BrokenHive(),
          directoryResolver: () async => temp,
        );
        expect(unavailable.equalizerConfig(), isNull);
        await expectLater(
          unavailable.saveEqualizerConfig({
            'enabled': true,
            'presetId': 'flat',
            'levelsMb': [],
          }),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '音乐库存储不可用',
            ),
          ),
        );
      },
    );

    test(
      'saveEqualizerConfig propagates put failures without bumping changes',
      () async {
        final hive = _FailPutHive();
        final failing = MusicLibraryStore(
          hive: hive,
          directoryResolver: () async => temp,
        );
        await failing.warmUp();
        await failing.saveEqualizerConfig({
          'enabled': false,
          'presetId': 'flat',
          'levelsMb': [],
        });
        expect(failing.changes.value, 0);
        hive.failPut = true;
        await expectLater(
          failing.saveEqualizerConfig({
            'enabled': true,
            'presetId': 'rock',
            'levelsMb': [1],
          }),
          throwsA(isA<HiveError>()),
        );
        expect(failing.changes.value, 0);
        expect(failing.equalizerConfig(), {
          'enabled': false,
          'presetId': 'flat',
          'levelsMb': [],
        });
        hive.failPut = false;
        await failing.saveEqualizerConfig({
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [1],
        });
        expect(failing.equalizerConfig(), {
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [1],
        });
      },
    );

    test('MusicAudioFx persists through the real store and restores', () async {
      final fx = MusicAudioFx(
        channel: _FakeChannel()..probeResult = _probe5(),
        library: store,
      );
      addTearDown(fx.dispose);
      final applied = await fx.applyPreset('vocal');
      expect(applied.available, isTrue);
      expect(applied.config.levelsMb, [-206, 68, 464, 420, 50]);
      final raw = Hive.box<dynamic>(
        MusicLibraryStore.boxName,
      ).get('state:equalizer');
      expect(raw, {
        'enabled': true,
        'presetId': 'vocal',
        'levelsMb': [-206, 68, 464, 420, 50],
      });
      expect(store.changes.value, 0);

      final channel2 = _FakeChannel()..probeResult = _probe5();
      final fx2 = MusicAudioFx(channel: channel2, library: store);
      addTearDown(fx2.dispose);
      final loaded = await fx2.load();
      expect(loaded.config.enabled, isTrue);
      expect(loaded.config.presetId, 'vocal');
      expect(loaded.config.levelsMb, [-206, 68, 464, 420, 50]);
      expect(channel2.applyArgs().single, {
        'enabled': true,
        'levelsMb': [-206, 68, 464, 420, 50],
      });
      expect(store.changes.value, 0);
    });

    test('MusicAudioFx degrades with an unavailable real store', () async {
      final channel = _FakeChannel()..probeResult = _probe5();
      final broken = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      final fx = MusicAudioFx(channel: channel, library: broken);
      addTearDown(fx.dispose);
      final result = await fx.load();
      expect(result.available, isTrue);
      expect(result.config.enabled, isFalse);
      expect(result.config.presetId, 'flat');
      expect(result.config.levelsMb, [0, 0, 0, 0, 0]);
    });
  });
}
