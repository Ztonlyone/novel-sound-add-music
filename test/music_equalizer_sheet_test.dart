import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_equalizer_sheet.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_appearance.dart';
import 'package:fqapp/services/music_audio_fx.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/music_spectrum.dart';
import 'package:fqapp/services/music_spectrum_style.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/spectrum_visualizer.dart';

/// 5 段测试频段；范围为标准 ±12 dB。
const List<EqualizerBand> _testBands = <EqualizerBand>[
  EqualizerBand(index: 0, centerHz: 60, minMb: -1200, maxMb: 1200),
  EqualizerBand(index: 1, centerHz: 230, minMb: -1200, maxMb: 1200),
  EqualizerBand(index: 2, centerHz: 910, minMb: -1200, maxMb: 1200),
  EqualizerBand(index: 3, centerHz: 3600, minMb: -1200, maxMb: 1200),
  EqualizerBand(index: 4, centerHz: 14000, minMb: -1200, maxMb: 1200),
];

EqualizerState _availableState({
  bool available = true,
  bool enabled = true,
  String presetId = 'rock',
  List<int> levelsMb = const <int>[300, 0, -200, 100, 50],
  List<EqualizerBand> bands = _testBands,
}) => EqualizerState(
  available: available,
  bands: bands,
  config: EqualizerConfig(
    enabled: enabled,
    presetId: presetId,
    levelsMb: levelsMb,
  ),
);

/// 内存 [MusicAudioFx] 替身：不触碰真实通道 / Hive，记录全部调用。
///
/// 与真实服务一致：每次写入都会同步更新 [state]、维护按位置对齐的
/// `levelsMb` 并镜像到 [loadResult]，供面板重新 `load()` 时读到最新配置。
class _FakeAudioFx implements MusicAudioFx {
  _FakeAudioFx({
    EqualizerState initial = const EqualizerState(available: false),
  }) : state = ValueNotifier<EqualizerState>(initial);

  @override
  final ValueNotifier<EqualizerState> state;

  EqualizerState loadResult = const EqualizerState(available: false);
  Object? loadError;
  Completer<void>? loadGate;
  int loadCalls = 0;

  Object? mutationError;

  /// 按 `setBandLevelCalls` 的下标注入延迟闸门：可用 Completer 模拟慢回写。
  final Map<int, Completer<void>> setBandLevelGates = <int, Completer<void>>{};

  final List<String> calls = <String>[];
  final List<String> applyPresetCalls = <String>[];
  final List<({int index, int levelMb})> setBandLevelCalls =
      <({int index, int levelMb})>[];
  final List<bool> setEnabledCalls = <bool>[];
  int resetCalls = 0;
  int attachSessionCalls = 0;
  int detachCalls = 0;
  bool disposed = false;

  @override
  Future<EqualizerState> load() async {
    loadCalls++;
    calls.add('load');
    final gate = loadGate;
    if (gate != null) await gate.future;
    final error = loadError;
    if (error != null) throw error;
    state.value = loadResult;
    return state.value;
  }

  /// 按频段位置对齐的当前增益：长度匹配用原列表，否则按预设补齐。
  List<int> _currentLevels(EqualizerState current) {
    if (current.bands.isEmpty) return const <int>[];
    if (current.config.levelsMb.length == current.bands.length) {
      return List<int>.of(current.config.levelsMb);
    }
    if (current.config.presetId == 'flat') {
      return List<int>.filled(current.bands.length, 0);
    }
    if (current.config.presetId == 'custom') {
      return List<int>.filled(current.bands.length, 0);
    }
    return List<int>.filled(current.bands.length, 300);
  }

  void _publish(EqualizerState next) {
    state.value = next;
    loadResult = next;
  }

  @override
  Future<EqualizerState> applyPreset(String presetId) async {
    calls.add('applyPreset:$presetId');
    applyPresetCalls.add(presetId);
    final error = mutationError;
    if (error != null) throw error;
    final current = state.value;
    final List<int> levels;
    if (presetId == 'flat') {
      levels = List<int>.filled(current.bands.length, 0);
    } else if (presetId == 'custom') {
      levels = _currentLevels(current);
    } else {
      levels = List<int>.filled(current.bands.length, 300);
    }
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: true,
          presetId: presetId,
          levelsMb: levels,
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> setBandLevel(int bandIndex, int levelMb) async {
    final callIndex = setBandLevelCalls.length;
    calls.add('setBandLevel:$bandIndex:$levelMb');
    setBandLevelCalls.add((index: bandIndex, levelMb: levelMb));
    final gate = setBandLevelGates[callIndex];
    if (gate != null) await gate.future;
    final error = mutationError;
    if (error != null) throw error;
    final current = state.value;
    if (bandIndex < 0 || bandIndex >= current.bands.length) return current;
    final band = current.bands[bandIndex];
    final clamped = levelMb.clamp(band.minMb, band.maxMb).toInt();
    final levels = _currentLevels(current);
    levels[bandIndex] = clamped;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: current.config.enabled,
          presetId: 'custom',
          levelsMb: levels,
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> setEnabled(bool enabled) async {
    calls.add('setEnabled:$enabled');
    setEnabledCalls.add(enabled);
    final error = mutationError;
    if (error != null) throw error;
    final current = state.value;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: enabled,
          presetId: current.config.presetId,
          levelsMb: _currentLevels(current),
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> reset() async {
    calls.add('reset');
    resetCalls++;
    final error = mutationError;
    if (error != null) throw error;
    final current = state.value;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: false,
          presetId: 'flat',
          levelsMb: List<int>.filled(current.bands.length, 0),
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<void> attachSession() async {
    attachSessionCalls++;
  }

  @override
  Future<void> detach() async {
    detachCalls++;
  }

  @override
  void dispose() {
    disposed = true;
    state.dispose();
  }
}

/// 内存 [MusicSpectrum] 替身：不触碰真实通道，记录 start/stop 并可控状态。
class _FakeSpectrum implements MusicSpectrum {
  _FakeSpectrum({MusicSpectrumState initial = const MusicSpectrumState()})
    : state = ValueNotifier<MusicSpectrumState>(initial);

  @override
  final ValueNotifier<MusicSpectrumState> state;

  final List<String> calls = <String>[];
  int startCalls = 0;
  int stopCalls = 0;
  int _generation = 0;

  /// 无 [startGate] 时 start 返回的结果。
  MusicSpectrumStartOutcome outcome = MusicSpectrumStartOutcome.started;

  /// 模拟真实服务：start 一开始先同步置 requesting（清其余状态位）。
  bool markRequesting = true;

  /// 模拟真实服务：start 结束时把结果写回 state（false 模拟异常替身）。
  bool applyOutcome = true;

  /// 非空时 start 置 requesting 后等待该门，完成后按门的结果收尾。
  Completer<MusicSpectrumStartOutcome>? startGate;

  /// 非空时 start 抛出该异常（验证 UI 不崩溃）。
  Object? startError;

  /// stop 时是否重置 state（真实服务语义）。
  bool resetOnStop = true;

  void publishActive([List<double>? bars]) {
    state.value = MusicSpectrumState(
      active: true,
      bars: bars ?? List<double>.filled(kSpectrumBarCount, 0.0),
      samplingRate: 44100,
    );
  }

  @override
  Future<MusicSpectrumStartOutcome> start() async {
    startCalls++;
    calls.add('start');
    final error = startError;
    if (error != null) throw error;
    // 对齐真实服务：已 active 直接返回 started，不改状态/不置 requesting。
    if (state.value.active) return MusicSpectrumStartOutcome.started;
    final gen = ++_generation;
    if (markRequesting) {
      state.value = const MusicSpectrumState(requesting: true);
    }
    final gate = startGate;
    final result = gate != null ? await gate.future : outcome;
    // 对齐真实服务 generation：期间 stop() 过则迟到结果作废，不写 state。
    if (gen != _generation) return MusicSpectrumStartOutcome.failed;
    if (applyOutcome) {
      switch (result) {
        case MusicSpectrumStartOutcome.started:
          publishActive();
        case MusicSpectrumStartOutcome.permissionDenied:
          state.value = const MusicSpectrumState(permissionDenied: true);
        case MusicSpectrumStartOutcome.unavailable:
          state.value = const MusicSpectrumState(unavailable: true);
        case MusicSpectrumStartOutcome.busy:
          // 对齐真实 START_BUSY：state 复位为 idle（可重试）。
          state.value = const MusicSpectrumState();
        case MusicSpectrumStartOutcome.failed:
          state.value = const MusicSpectrumState();
      }
    }
    return result;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    calls.add('stop');
    _generation++;
    if (resetOnStop) state.value = const MusicSpectrumState();
  }

  @override
  void dispose() {}
}

/// 记录方法调用的频谱 MethodChannel 替身（配真实 [MusicSpectrum]）。
class _RecordingSpectrumChannel extends AppMethodChannel {
  _RecordingSpectrumChannel() : super(kMusicSpectrumChannel);

  final List<String> calls = <String>[];
  Map<String, dynamic> startResponse = const <String, dynamic>{
    'started': true,
    'granted': true,
  };

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(method);
    if (method == 'start') return startResponse as T?;
    return null;
  }
}

/// 可手动注入帧/停止事件的频谱 EventChannel 替身。
class _FakeSpectrumEvents extends AppEventChannel {
  _FakeSpectrumEvents() : super(kMusicSpectrumFramesChannel);

  final StreamController<dynamic> controller =
      StreamController<dynamic>.broadcast(sync: true);

  @override
  Stream<dynamic> receiveBroadcastStream([dynamic args]) => controller.stream;
}

Widget _app(
  Widget home, {
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
  Locale locale = const Locale('zh', 'CN'),
}) => MaterialApp(
  theme: AppTheme.createTheme(
    Brightness.light,
    style: AppThemeStyle.classic,
    einkMode: eink,
  ),
  themeAnimationDuration: Duration.zero,
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: disableAnimations,
      textScaler: TextScaler.linear(textScale),
    ),
    child: child!,
  ),
  home: home,
);

/// 通过真实的 `showModalBottomSheet` 路由打开面板的宿主页。
Widget _sheetHost(
  _FakeAudioFx audioFx, {
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
  Locale locale = const Locale('zh', 'CN'),
  MusicSpectrum? spectrum,
  MusicAppearanceStore? appearance,
  MusicPlayer? player,
}) => _app(
  Scaffold(
    body: Builder(
      builder: (context) => Center(
        child: ElevatedButton(
          key: const ValueKey('open-eq-sheet'),
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: false,
            backgroundColor: Colors.transparent,
            elevation: 0,
            builder: (_) => MusicEqualizerSheet(
              audioFx: audioFx,
              spectrum: spectrum,
              appearance: appearance,
              player: player,
            ),
          ),
          child: const Text('open'),
        ),
      ),
    ),
  ),
  disableAnimations: disableAnimations,
  eink: eink,
  textScale: textScale,
  locale: locale,
);

Future<void> _mountSheet(
  WidgetTester tester,
  _FakeAudioFx audioFx, {
  bool disableAnimations = false,
  bool eink = false,
  double textScale = 1.0,
  Size size = const Size(390, 640),
  Locale locale = const Locale('zh', 'CN'),
  MusicSpectrum? spectrum,
  MusicAppearanceStore? appearance,
  MusicPlayer? player,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    _sheetHost(
      audioFx,
      disableAnimations: disableAnimations,
      eink: eink,
      textScale: textScale,
      locale: locale,
      spectrum: spectrum,
      appearance: appearance,
      player: player,
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('open-eq-sheet')));
  await tester.pumpAndSettle();
}

/// 直接挂载面板（不走 modal 路由），用于依赖切换与卸载场景。
Widget _directHost(
  _FakeAudioFx audioFx, {
  MusicSpectrum? spectrum,
  MusicAppearanceStore? appearance,
  MusicPlayer? player,
}) => _app(
  Scaffold(
    body: MusicEqualizerSheet(
      audioFx: audioFx,
      spectrum: spectrum,
      appearance: appearance,
      player: player,
    ),
  ),
);

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Slider _slider(WidgetTester tester, int index) =>
    tester.widget<Slider>(find.byKey(ValueKey('music-eq-band-$index')));

ChoiceChip _chip(WidgetTester tester, String id) =>
    tester.widget<ChoiceChip>(find.byKey(ValueKey('music-eq-preset-$id')));

bool _chipSelected(WidgetTester tester, String id) =>
    _chip(tester, id).selected;

Switch _enableSwitch(WidgetTester tester) =>
    tester.widget<Switch>(find.byKey(const ValueKey('music-eq-enable')));

Switch _spectrumToggle(WidgetTester tester) => tester.widget<Switch>(
  find.byKey(const ValueKey('music-eq-spectrum-toggle')),
);

String? _spectrumStatus(WidgetTester tester) {
  final finder = find.byKey(const ValueKey('music-eq-spectrum-status'));
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<Text>(finder).data;
}

SpectrumVisualizerPainter _spectrumPainter(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byKey(const ValueKey('music-eq-spectrum-canvas')),
      matching: find.byType(CustomPaint),
    ),
  );
  return paint.painter! as SpectrumVisualizerPainter;
}

/// 仅记录频谱样式配置的内存曲库替身（供 [MusicAppearanceStore] 持久化断言）。
class _FakeAppearanceLibrary extends MusicLibraryStore {
  Map<String, dynamic>? spectrumConfig;
  final List<Map<String, dynamic>> savedSpectrumConfigs =
      <Map<String, dynamic>>[];

  @override
  bool get isReady => true;

  @override
  Map<String, dynamic>? spectrumStyleConfig() =>
      spectrumConfig == null ? null : Map<String, dynamic>.of(spectrumConfig!);

  @override
  Future<void> saveSpectrumStyleConfig(Map<String, dynamic> config) async {
    final copy = Map<String, dynamic>.of(config);
    savedSpectrumConfigs.add(copy);
    spectrumConfig = copy;
  }
}

/// 只提供当前曲目（含封面路径）的最小播放器替身。
class _FakeCoverPlayer extends ChangeNotifier implements MusicPlayer {
  _FakeCoverPlayer(this._current);

  MusicTrack? _current;

  @override
  MusicTrack? get current => _current;

  void setCurrent(MusicTrack? track) {
    _current = track;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 8×8 PNG：左半红、右半蓝（供封面取色测试的真实解码输入）。
const String _coverPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAF0lEQVR4nGN4pqHxHxlrBDxDwQwjQwEAEA2SQVp+RvMAAAAASUVORK5CYII=';

MusicTrack _coverTrack(String id, {String coverPath = ''}) => MusicTrack(
  id: id,
  title: '封面曲$id',
  artist: '',
  album: '',
  filePath: 'music/$id.mp3',
  sourceName: '$id.mp3',
  sizeBytes: 1,
  addedAt: 1,
  coverPath: coverPath,
);

bool _isGrayscale(Color color) => color.r == color.g && color.g == color.b;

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

  testWidgets('加载中显示静态文案且无进度圈；加载完成后进入不可用态', (tester) async {
    final gate = Completer<void>();
    final fx = _FakeAudioFx()
      ..loadGate = gate
      ..loadResult = const EqualizerState(available: false);
    await _mountSheet(tester, fx);

    expect(fx.loadCalls, 1);
    expect(find.byKey(const ValueKey('music-eq-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-handle')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-close')), findsOneWidget);
    expect(find.text('均衡器'), findsOneWidget);
    expect(find.text('加载中…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
    expect(find.byType(Slider), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('加载中…'), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsOneWidget);
    expect(find.text('当前设备不支持均衡器'), findsOneWidget);
    expect(find.byIcon(LucideIcons.sliders_horizontal), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
    expect(find.byType(Slider), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不可用态显示说明文案、无开关/预设/滑块，窄屏矮视口不溢出', (tester) async {
    for (final size in const <Size>[
      Size(320, 300),
      Size(1280, 800),
      Size(640, 300),
    ]) {
      final fx = _FakeAudioFx()
        ..loadResult = const EqualizerState(available: false);
      await _mountSheet(tester, fx, size: size, textScale: 1.5);
      expect(
        find.byKey(const ValueKey('music-eq-unavailable')),
        findsOneWidget,
        reason: '$size',
      );
      expect(find.text('当前设备不支持均衡器'), findsOneWidget, reason: '$size');
      expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
      expect(find.byType(Slider), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull, reason: '$size');
      final rect = tester.getRect(find.byKey(const ValueKey('music-eq-sheet')));
      expect(rect.width, lessThanOrEqualTo(640.5), reason: '$size');
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$size');
      expect(rect.right, lessThanOrEqualTo(size.width + 0.5), reason: '$size');
      await _unmount(tester);
    }
  });

  testWidgets('可用态显示开关、7 个预设按顺序、频段滑块与频率/增益文本', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'rock',
        levelsMb: const <int>[300, 0, -200, 100, 50],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsNothing);
    expect(find.text('启用均衡器'), findsOneWidget);
    expect(_enableSwitch(tester).value, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 7 个预设按契约顺序排列（横向），文案走 l10n。
    expect(kEqualizerPresetOrder, const <String>[
      'flat',
      'pop',
      'rock',
      'classical',
      'vocal',
      'bass',
      'custom',
    ]);
    const labels = <String, String>{
      'flat': '平直',
      'pop': '流行',
      'rock': '摇滚',
      'classical': '古典',
      'vocal': '人声',
      'bass': '低音增强',
      'custom': '自定义',
    };
    var previousX = double.negativeInfinity;
    for (final id in kEqualizerPresetOrder) {
      final chip = find.byKey(ValueKey('music-eq-preset-$id'));
      expect(chip, findsOneWidget, reason: id);
      expect(
        find.descendant(of: chip, matching: find.text(labels[id]!)),
        findsOneWidget,
        reason: id,
      );
      final x = tester.getTopLeft(chip).dx;
      expect(x, greaterThan(previousX), reason: 'order at $id');
      previousX = x;
      expect(_chipSelected(tester, id), id == 'rock', reason: id);
    }

    // 每个频段一行：频率文本、dB 文本、Slider 范围与当前值。
    expect(find.byType(Slider), findsNWidgets(5));
    const hzTexts = <String>[
      '60 Hz',
      '230 Hz',
      '910 Hz',
      '3600 Hz',
      '14000 Hz',
    ];
    const dbTexts = <String>['+3 dB', '0 dB', '-2 dB', '+1 dB', '+0.5 dB'];
    const values = <double>[3.0, 0.0, -2.0, 1.0, 0.5];
    final palette = HomePalette.of(
      tester.element(find.byType(MusicEqualizerSheet)),
    );
    final sw = _enableSwitch(tester);
    for (var i = 0; i < _testBands.length; i++) {
      expect(find.text(hzTexts[i]), findsOneWidget, reason: 'band $i hz');
      expect(find.text(dbTexts[i]), findsOneWidget, reason: 'band $i db');
      final slider = _slider(tester, i);
      expect(slider.min, -12.0, reason: 'band $i min');
      expect(slider.max, 12.0, reason: 'band $i max');
      expect(slider.value, values[i], reason: 'band $i value');
      expect(slider.divisions, 48, reason: 'band $i divisions');
      expect(slider.activeColor, HomePalette.accent, reason: 'band $i active');
      expect(slider.activeColor, palette.accentFill, reason: 'band $i accent');
      expect(slider.inactiveColor, palette.line, reason: 'band $i inactive');
      expect(slider.thumbColor, palette.accentFill, reason: 'band $i thumb');
      expect(
        slider.overlayColor?.resolve(<WidgetState>{}),
        palette.accentFill.withValues(alpha: 0.12),
        reason: 'band $i overlay',
      );
      expect(slider.label, hzTexts[i], reason: 'band $i slider label');
      expect(
        slider.semanticFormatterCallback,
        isNotNull,
        reason: 'band $i semantic formatter',
      );
    }

    // 非墨水屏：开关/滑块沿用主题 accent 与 line（与墨水屏黑白可区分）。
    expect(palette.eink, isFalse);
    expect(_isGrayscale(palette.accentFill), isFalse);
    expect(sw.activeTrackColor, palette.accentFill);
    expect(sw.activeThumbColor, palette.onAccent);
    expect(sw.inactiveTrackColor, palette.line);
    expect(sw.inactiveThumbColor, palette.surface);
    expect(sw.trackOutlineColor?.resolve(<WidgetState>{}), palette.line);
    expect(sw.activeTrackColor, isNot(sw.inactiveTrackColor));
    expect(sw.activeTrackColor, isNot(Colors.black));
    expect(sw.inactiveTrackColor, isNot(Colors.white));

    // 重置按钮与卡片/把手/关闭按钮。
    expect(find.byKey(const ValueKey('music-eq-reset')), findsOneWidget);
    expect(find.text('重置'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-handle')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-close')), findsOneWidget);
    final sheet = tester.widget<Material>(
      find.byKey(const ValueKey('music-eq-sheet')),
    );
    expect(sheet.color, palette.surface);
    expect(sheet.borderRadius, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滑块范围按 ±12 dB 裁剪、divisions 按范围计算', (tester) async {
    const bands = <EqualizerBand>[
      EqualizerBand(index: 0, centerHz: 60, minMb: -1500, maxMb: 1500),
      EqualizerBand(index: 1, centerHz: 230, minMb: -300, maxMb: 300),
    ];
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        bands: bands,
        levelsMb: const <int>[1200, -300],
        presetId: 'custom',
      );
    await _mountSheet(tester, fx, size: const Size(390, 700));

    final wide = _slider(tester, 0);
    expect(wide.min, -12.0);
    expect(wide.max, 12.0);
    expect(wide.divisions, 48);
    expect(wide.value, 12.0);
    expect(find.text('+12 dB'), findsOneWidget);

    final narrow = _slider(tester, 1);
    expect(narrow.min, -3.0);
    expect(narrow.max, 3.0);
    expect(narrow.divisions, 12);
    expect(narrow.value, -3.0);
    expect(find.text('-3 dB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开关切换调用 setEnabled 并随 state 更新', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: false,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx);
    expect(_enableSwitch(tester).value, isFalse);

    await tester.tap(find.byKey(const ValueKey('music-eq-enable')));
    await tester.pumpAndSettle();
    expect(fx.setEnabledCalls, <bool>[true]);
    expect(_enableSwitch(tester).value, isTrue);

    await tester.tap(find.byKey(const ValueKey('music-eq-enable')));
    await tester.pumpAndSettle();
    expect(fx.setEnabledCalls, <bool>[true, false]);
    expect(_enableSwitch(tester).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击预设 chip 调用 applyPreset，选中态切换（含 custom）', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));
    expect(_chipSelected(tester, 'flat'), isTrue);
    expect(_chipSelected(tester, 'rock'), isFalse);

    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    expect(fx.applyPresetCalls, <String>['rock']);
    expect(_chipSelected(tester, 'rock'), isTrue);
    expect(_chipSelected(tester, 'flat'), isFalse);
    expect(find.text('+3 dB'), findsNWidgets(5));

    // 窄屏下最右侧 custom 可能超出横向视口，先滚动到可见。
    await tester.ensureVisible(
      find.byKey(const ValueKey('music-eq-preset-custom')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-eq-preset-custom')));
    await tester.pumpAndSettle();
    expect(fx.applyPresetCalls, <String>['rock', 'custom']);
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(_chipSelected(tester, 'rock'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('onChanged 120ms 防抖后只提交一次，按 band 范围裁剪并切到 custom', (tester) async {
    const bands = <EqualizerBand>[
      EqualizerBand(index: 0, centerHz: 60, minMb: -600, maxMb: 600),
      EqualizerBand(index: 1, centerHz: 230, minMb: -1200, maxMb: 1200),
    ];
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0],
        bands: bands,
      );
    await _mountSheet(tester, fx, size: const Size(390, 700));
    expect(_slider(tester, 0).min, -6.0);
    expect(_slider(tester, 0).max, 6.0);

    // 9.0 dB 超出 band 范围（±6 dB）→ 裁剪为 600 mB。
    _slider(tester, 0).onChanged!(9.0);
    await tester.pump();
    // 预览立即反映到 UI，但尚未调用服务。
    expect(fx.setBandLevelCalls, isEmpty);
    expect(_slider(tester, 0).value, 6.0);
    expect(find.text('+6 dB'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 50));
    expect(fx.setBandLevelCalls, isEmpty);

    await tester.pump(const Duration(milliseconds: 70));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 600),
    ]);
    expect(fx.calls, <String>['load', 'setBandLevel:0:600']);
    expect(_slider(tester, 0).value, 6.0);
    expect(find.text('+6 dB'), findsOneWidget);
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续 onChanged 重置计时；onChangeEnd 立即提交一次且不与防抖重复', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 1).onChanged!(-1.5);
    await tester.pump(const Duration(milliseconds: 80));
    _slider(tester, 1).onChanged!(-2.5);
    await tester.pump(const Duration(milliseconds: 80));
    // 距第一次 onChanged 已 160ms，但第二次重置了 120ms 计时。
    expect(fx.setBandLevelCalls, isEmpty);
    expect(_slider(tester, 1).value, -2.5);
    expect(find.text('-2.5 dB'), findsOneWidget);

    // 计时到点：只提交最后的值一次。
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 1, levelMb: -250),
    ]);
    expect(_slider(tester, 1).value, -2.5);

    // onChanged + onChangeEnd：立即一次，随后不再被 Timer 重复调用。
    _slider(tester, 1).onChanged!(4.0);
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));
    _slider(tester, 1).onChangeEnd!(4.0);
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 1, levelMb: -250),
      (index: 1, levelMb: 400),
    ]);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(2));
    expect(_slider(tester, 1).value, 4.0);
    expect(find.text('+4 dB'), findsOneWidget);
    expect(_chipSelected(tester, 'custom'), isTrue);

    // 仅 onChangeEnd（如点击轨道）也立即提交一次。
    _slider(tester, 2).onChangeEnd!(-3.0);
    await tester.pump();
    expect(fx.setBandLevelCalls.last, (index: 2, levelMb: -300));
    expect(_slider(tester, 2).value, -3.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实拖动滑块只提交一次且选中 custom', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));
    final sliderFinder = find.byKey(const ValueKey('music-eq-band-0'));
    await tester.ensureVisible(sliderFinder);
    await tester.pumpAndSettle();

    await tester.drag(sliderFinder, const Offset(60, 0));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));
    expect(fx.setBandLevelCalls.single.index, 0);
    expect(fx.setBandLevelCalls.single.levelMb, inInclusiveRange(-1200, 1200));
    expect(fx.setBandLevelCalls.single.levelMb, isNot(0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(fx.setBandLevelCalls, hasLength(1));
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换预设/重置取消防抖并清空预览，不提交拖动值', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(5.0);
    await tester.pump();
    expect(_slider(tester, 0).value, 5.0);
    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    // 预设写入后滑块值取预设（fake 为 +3 dB），不再保留预览。
    expect(_slider(tester, 0).value, 3.0);
    expect(find.text('+3 dB'), findsNWidgets(5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(fx.setBandLevelCalls, isEmpty);
    expect(fx.applyPresetCalls, <String>['rock']);

    // 拖动后重置：取消防抖、调用 reset、回到平直与关闭。
    _slider(tester, 1).onChanged!(-4.0);
    await tester.pump();
    expect(_slider(tester, 1).value, -4.0);
    await tester.tap(find.byKey(const ValueKey('music-eq-reset')));
    await tester.pumpAndSettle();
    expect(fx.resetCalls, 1);
    expect(_enableSwitch(tester).value, isFalse);
    expect(_chipSelected(tester, 'flat'), isTrue);
    expect(_chipSelected(tester, 'rock'), isFalse);
    for (var i = 0; i < 5; i++) {
      expect(_slider(tester, i).value, 0.0, reason: 'band $i');
    }
    expect(find.text('0 dB'), findsNWidgets(5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(fx.setBandLevelCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重置按钮调用 reset 并恢复平直/关闭', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'bass',
        levelsMb: const <int>[600, 500, 300, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));
    expect(_chipSelected(tester, 'bass'), isTrue);
    expect(_enableSwitch(tester).value, isTrue);
    expect(_slider(tester, 0).value, 6.0);

    final reset = find.byKey(const ValueKey('music-eq-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(fx.resetCalls, 1);
    expect(_enableSwitch(tester).value, isFalse);
    expect(_chipSelected(tester, 'flat'), isTrue);
    expect(_chipSelected(tester, 'bass'), isFalse);
    expect(_slider(tester, 0).value, 0.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外部 state 变更实时反映并清空预览', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));
    _slider(tester, 0).onChanged!(2.0);
    await tester.pump();
    expect(_slider(tester, 0).value, 2.0);

    // 外部（非本面板拖动）更新配置：预览被清空、挂起的防抖取消，显示新配置值。
    fx.state.value = _availableState(
      enabled: false,
      presetId: 'vocal',
      levelsMb: const <int>[-100, 200, 400, 200, -100],
    );
    await tester.pump();
    expect(_slider(tester, 0).value, -1.0);
    expect(find.text('-1 dB'), findsNWidgets(2)); // band 0 与 band 4 均为 -100 mB
    expect(_chipSelected(tester, 'vocal'), isTrue);
    expect(_enableSwitch(tester).value, isFalse);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(fx.setBandLevelCalls, isEmpty);
    expect(_chipSelected(tester, 'vocal'), isTrue);
    expect(_slider(tester, 0).value, -1.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭按钮通过 maybePop 关闭模态面板', (tester) async {
    final fx = _FakeAudioFx()..loadResult = _availableState();
    await _mountSheet(tester, fx);
    expect(find.byType(MusicEqualizerSheet), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-eq-close')));
    await tester.pumpAndSettle();
    expect(find.byType(MusicEqualizerSheet), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-sheet')), findsNothing);
    expect(find.byKey(const ValueKey('open-eq-sheet')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp/1280dp 与矮视口（640x300）下可用态不溢出且可滚动', (tester) async {
    for (final size in const <Size>[
      Size(320, 640),
      Size(1280, 800),
      Size(640, 300),
    ]) {
      final fx = _FakeAudioFx()
        ..loadResult = _availableState(
          levelsMb: const <int>[300, 0, -200, 100, 50],
        );
      await _mountSheet(tester, fx, size: size);
      expect(find.byKey(const ValueKey('music-eq-sheet')), findsOneWidget);
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '$size');
      final rect = tester.getRect(find.byKey(const ValueKey('music-eq-sheet')));
      expect(rect.width, lessThanOrEqualTo(640.5), reason: '$size');
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$size');
      expect(rect.right, lessThanOrEqualTo(size.width + 0.5), reason: '$size');
      expect(rect.top, greaterThanOrEqualTo(0), reason: '$size');
      expect(
        rect.bottom,
        lessThanOrEqualTo(size.height + 0.5),
        reason: '$size',
      );
      if (size.width > 640) {
        expect(rect.left, closeTo((size.width - 640) / 2, 0.5));
      }

      // 横向预设滚动到最右：custom 可见并可点击。
      await tester.ensureVisible(
        find.byKey(const ValueKey('music-eq-preset-custom')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-eq-preset-custom')));
      await tester.pumpAndSettle();
      expect(fx.applyPresetCalls, <String>['custom'], reason: '$size');

      // 纵向滚动到底部重置按钮可点。
      final reset = find.byKey(const ValueKey('music-eq-reset'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(fx.resetCalls, 1, reason: '$size');
      expect(tester.takeException(), isNull, reason: '$size');
      await _unmount(tester);
    }
  });

  testWidgets('墨水屏：面板无彩色、无进度圈，文字仅黑白', (tester) async {
    einkModeNotifier.value = true;
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[300, 0, -200, 100, 50],
      );
    await _mountSheet(tester, fx, eink: true, size: const Size(390, 900));
    final sheetContext = tester.element(find.byType(MusicEqualizerSheet));
    final palette = HomePalette.of(sheetContext);
    expect(palette.eink, isTrue);
    expect(palette.ink, Colors.black);
    expect(palette.muted, Colors.black);
    expect(palette.accentFill, Colors.black);
    expect(palette.onAccent, Colors.white);
    expect(palette.line, Colors.black);
    expect(palette.surface, Colors.white);
    expect(Theme.of(sheetContext).colorScheme.primary, Colors.black);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    final allowed = <Color>{Colors.black, Colors.white};
    for (final element
        in find
            .descendant(
              of: find.byType(MusicEqualizerSheet),
              matching: find.byType(Text),
            )
            .evaluate()) {
      final text = element.widget as Text;
      final color = text.style?.color;
      if (color != null) {
        expect(allowed.contains(color), isTrue, reason: text.data ?? '$text');
      }
    }
    for (final element
        in find
            .descendant(
              of: find.byType(MusicEqualizerSheet),
              matching: find.byType(Icon),
            )
            .evaluate()) {
      final icon = element.widget as Icon;
      if (icon.color != null) {
        expect(allowed.contains(icon.color), isTrue, reason: '${icon.icon}');
      }
    }

    final handle = tester.widget<Container>(
      find.byKey(const ValueKey('music-eq-handle')),
    );
    expect((handle.decoration! as BoxDecoration).color, Colors.black);

    // 墨水屏滑块：黑轨道激活 / 中性灰未激活 / 黑滑块；无彩色。
    for (var i = 0; i < _testBands.length; i++) {
      final slider = _slider(tester, i);
      expect(slider.activeColor, Colors.black);
      expect(slider.inactiveColor, const Color(0xFFBDBDBD));
      expect(slider.activeColor, isNot(slider.inactiveColor));
      expect(slider.thumbColor, Colors.black);
      final overlay = slider.overlayColor?.resolve(<WidgetState>{});
      expect(overlay, isNotNull);
      expect(_isGrayscale(overlay!), isTrue);
      expect(_isGrayscale(slider.activeColor!), isTrue);
      expect(_isGrayscale(slider.inactiveColor!), isTrue);
      expect(_isGrayscale(slider.thumbColor!), isTrue);
      expect(slider.inactiveColor, isNot(Colors.black));
      expect(slider.inactiveColor, isNot(Colors.white));
    }

    // 墨水屏开关：开 = 黑轨白滑块；关 = 白轨黑描边黑滑块，黑白反转可辨。
    final sw = _enableSwitch(tester);
    expect(sw.value, isTrue);
    expect(sw.activeThumbColor, Colors.white);
    expect(sw.activeTrackColor, Colors.black);
    expect(sw.inactiveThumbColor, Colors.black);
    expect(sw.inactiveTrackColor, Colors.white);
    expect(sw.trackOutlineColor?.resolve(<WidgetState>{}), Colors.black);
    expect(sw.activeTrackColor, isNot(sw.inactiveTrackColor));
    expect(sw.activeThumbColor, isNot(sw.inactiveThumbColor));
    expect(_isGrayscale(sw.activeThumbColor!), isTrue);
    expect(_isGrayscale(sw.activeTrackColor!), isTrue);
    expect(_isGrayscale(sw.inactiveThumbColor!), isTrue);
    expect(_isGrayscale(sw.inactiveTrackColor!), isTrue);

    // 主题色板本身亦无彩色残留（黑白灰以外不应出现）。
    final scheme = Theme.of(sheetContext).colorScheme;
    for (final color in <Color>[
      scheme.primary,
      scheme.onPrimary,
      scheme.primaryContainer,
      scheme.onPrimaryContainer,
      scheme.secondary,
      scheme.onSecondary,
      scheme.secondaryContainer,
      scheme.onSecondaryContainer,
      scheme.tertiary,
      scheme.onTertiary,
      scheme.error,
      scheme.onError,
      scheme.errorContainer,
      scheme.onErrorContainer,
      scheme.surface,
      scheme.onSurface,
      scheme.onSurfaceVariant,
      scheme.outline,
      scheme.outlineVariant,
      scheme.shadow,
      scheme.scrim,
      scheme.inverseSurface,
      scheme.onInverseSurface,
      scheme.inversePrimary,
      scheme.surfaceTint,
    ]) {
      expect(_isGrayscale(color), isTrue, reason: '$color');
    }

    // 选中的预设 chip：黑底白字；未选中：白底黑字。
    final flatChip = _chip(tester, 'flat');
    expect(flatChip.labelStyle?.color, Colors.white);
    expect(flatChip.selectedColor, Colors.black);
    expect(flatChip.backgroundColor, Colors.white);
    final popChip = _chip(tester, 'pop');
    expect(popChip.labelStyle?.color, Colors.black);
    expect(popChip.selectedColor, Colors.black);
    expect(popChip.backgroundColor, Colors.white);

    // 关态：白轨黑滑块，与开态相反且仍无彩色。
    await tester.tap(find.byKey(const ValueKey('music-eq-enable')));
    await tester.pumpAndSettle();
    final offSwitch = _enableSwitch(tester);
    expect(offSwitch.value, isFalse);
    expect(offSwitch.inactiveTrackColor, Colors.white);
    expect(offSwitch.inactiveThumbColor, Colors.black);
    expect(offSwitch.inactiveTrackColor, isNot(offSwitch.activeTrackColor));
    expect(offSwitch.inactiveThumbColor, isNot(offSwitch.activeThumbColor));
    expect(_isGrayscale(offSwitch.inactiveTrackColor!), isTrue);
    expect(_isGrayscale(offSwitch.inactiveThumbColor!), isTrue);

    // 可用态切到不可用态同样无进度圈、文字黑白。
    fx.state.value = const EqualizerState(available: false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final unavailable = tester.widget<Text>(
      find.byKey(const ValueKey('music-eq-unavailable')),
    );
    expect(unavailable.style?.color, Colors.black);
    expect(tester.takeException(), isNull);
  });

  testWidgets('load 抛异常不崩溃并显示不可用态', (tester) async {
    final fx = _FakeAudioFx()..loadError = StateError('probe failed');
    await _mountSheet(tester, fx);
    expect(fx.loadCalls, 1);
    expect(find.text('加载中…'), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsOneWidget);
    expect(find.text('当前设备不支持均衡器'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.byKey(const ValueKey('music-eq-spectrum-toggle')),
      findsNothing,
    );
    expect(find.text('频谱'), findsNothing);
    expect(find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('各操作抛异常时面板不崩溃且保持当前状态', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: false,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));
    fx.mutationError = StateError('channel failed');

    await tester.tap(find.byKey(const ValueKey('music-eq-enable')));
    await tester.pumpAndSettle();
    expect(fx.setEnabledCalls, <bool>[true]);
    expect(_enableSwitch(tester).value, isFalse);

    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    expect(fx.applyPresetCalls, <String>['rock']);
    expect(_chipSelected(tester, 'flat'), isTrue);

    _slider(tester, 0).onChangeEnd!(4.0);
    await tester.pumpAndSettle();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
    ]);
    expect(_slider(tester, 0).value, 0.0);

    final reset = find.byKey(const ValueKey('music-eq-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(fx.resetCalls, 1);
    expect(_enableSwitch(tester).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载中卸载面板后迟到的 load 结果被忽略且不抛异常', (tester) async {
    final gate = Completer<void>();
    final fx = _FakeAudioFx()
      ..loadGate = gate
      ..loadResult = _availableState();
    await tester.binding.setSurfaceSize(const Size(390, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_directHost(fx));
    await tester.pump();
    expect(find.text('加载中…'), findsOneWidget);
    expect(fx.loadCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
    // 监听已移除，迟到通知不会触发已卸载面板的 setState。
    fx.state.value = _availableState();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('didUpdateWidget 更换 audioFx 切换监听并重新加载', (tester) async {
    final fxA = _FakeAudioFx()
      ..loadResult = _availableState(
        presetId: 'rock',
        levelsMb: const <int>[300, 0, -200, 100, 50],
      );
    final fxB = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: false,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(_directHost(fxA));
    await tester.pumpAndSettle();
    expect(fxA.loadCalls, 1);
    expect(_chipSelected(tester, 'rock'), isTrue);

    await tester.pumpWidget(_directHost(fxB));
    await tester.pumpAndSettle();
    expect(fxB.loadCalls, 1);
    expect(_chipSelected(tester, 'flat'), isTrue);
    expect(_enableSwitch(tester).value, isFalse);

    // 旧 fake 的后续通知不再影响面板。
    fxA.state.value = _availableState(
      enabled: true,
      presetId: 'vocal',
      levelsMb: const <int>[0, 0, 0, 0, 0],
    );
    await tester.pump();
    expect(_chipSelected(tester, 'flat'), isTrue);
    expect(_chipSelected(tester, 'vocal'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标题语义为 header 且只朗读一次；关闭按钮有 tooltip', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx);
      final headerFinder = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.header == true &&
            widget.properties.label == '均衡器',
      );
      expect(headerFinder, findsOneWidget);
      final node = tester.getSemantics(headerFinder);
      expect(node.flagsCollection.isHeader, isTrue);
      expect(node.label, '均衡器');
      // 文案被 ExcludeSemantics 包裹，避免语义树重复朗读。
      expect(
        find.descendant(
          of: find.byType(ExcludeSemantics),
          matching: find.text('均衡器'),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('均衡器'), findsOneWidget);
      final close = tester.widget<IconButton>(
        find.byKey(const ValueKey('music-eq-close')),
      );
      expect(close.tooltip, '关闭');
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('读屏语义：启用行合并标签与 toggled 状态，滑块含频率与 dB', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final fx = _FakeAudioFx()
        ..loadResult = _availableState(
          enabled: true,
          presetId: 'rock',
          levelsMb: const <int>[300, 0, -200, 100, 50],
        );
      await _mountSheet(tester, fx, size: const Size(390, 900));

      final enableFinder = find.byKey(const ValueKey('music-eq-enable'));
      final enableNode = tester.getSemantics(enableFinder);
      expect(enableNode.label, '启用均衡器');
      expect(enableNode.flagsCollection.isToggled, ui.Tristate.isTrue);
      expect(
        enableNode.getSemanticsData().hasAction(ui.SemanticsAction.tap),
        isTrue,
      );
      expect(find.bySemanticsLabel('启用均衡器'), findsOneWidget);

      const hzTexts = <String>[
        '60 Hz',
        '230 Hz',
        '910 Hz',
        '3600 Hz',
        '14000 Hz',
      ];
      const dbTexts = <String>['+3 dB', '0 dB', '-2 dB', '+1 dB', '+0.5 dB'];
      for (var i = 0; i < _testBands.length; i++) {
        final nodeFinder = find.descendant(
          of: find.byKey(ValueKey('music-eq-band-$i')),
          matching: find.bySemanticsLabel(hzTexts[i]),
        );
        expect(nodeFinder, findsOneWidget, reason: 'band $i semantics node');
        final node = tester.getSemantics(nodeFinder);
        expect(node.label, hzTexts[i], reason: 'band $i label');
        expect(node.value, dbTexts[i], reason: 'band $i value');
        final data = node.getSemanticsData();
        expect(
          data.hasAction(ui.SemanticsAction.increase),
          isTrue,
          reason: 'band $i increase',
        );
        expect(
          data.hasAction(ui.SemanticsAction.decrease),
          isTrue,
          reason: 'band $i decrease',
        );
      }

      // 关闭后 toggled 状态同步变化，标签仍与开关合并。
      await tester.tap(enableFinder);
      await tester.pumpAndSettle();
      final offNode = tester.getSemantics(enableFinder);
      expect(offNode.label, '启用均衡器');
      expect(offNode.flagsCollection.isToggled, ui.Tristate.isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('防抖提交后原地松手不重复提交；停顿后改值松手再提交一次', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(4.0);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
    ]);
    expect(fx.state.value.config.levelsMb[0], 400);

    // 计时已提交后原地松手同一值：仍只一次调用。
    _slider(tester, 0).onChangeEnd!(4.0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(fx.setBandLevelCalls, hasLength(1));
    expect(_slider(tester, 0).value, 4.0);

    // 停顿后再改 5.0 松手：提交第 2 次且不重复。
    _slider(tester, 0).onChanged!(5.0);
    await tester.pump();
    _slider(tester, 0).onChangeEnd!(5.0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
      (index: 0, levelMb: 500),
    ]);
    expect(fx.state.value.config.levelsMb[0], 500);
    expect(_slider(tester, 0).value, 5.0);
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('两个滑块依次 onChanged 不松手：各自 120ms 防抖互不取消，各提交一次', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(2.0);
    _slider(tester, 1).onChanged!(-3.5);
    await tester.pump(const Duration(milliseconds: 119));
    await tester.pump();
    expect(fx.setBandLevelCalls, isEmpty);
    expect(_slider(tester, 0).value, 2.0);
    expect(_slider(tester, 1).value, -3.5);

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(2));
    expect(
      fx.setBandLevelCalls,
      containsAll(<({int index, int levelMb})>[
        (index: 0, levelMb: 200),
        (index: 1, levelMb: -350),
      ]),
    );
    expect(fx.state.value.config.levelsMb[0], 200);
    expect(fx.state.value.config.levelsMb[1], -350);
    expect(_chipSelected(tester, 'custom'), isTrue);
    await tester.pump(const Duration(milliseconds: 300));
    expect(fx.setBandLevelCalls, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('band0 提交在途时拖 band1：旧回写不清 band1 预览且最终一致', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    final gate0 = Completer<void>();
    fx.setBandLevelGates[0] = gate0;
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(4.0);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
    ]);
    expect(fx.state.value.config.levelsMb[0], 0, reason: '回写尚未完成');
    expect(_slider(tester, 0).value, 4.0);

    // band0 在途时拖 band1（尚未触发防抖提交）。
    _slider(tester, 1).onChanged!(5.0);
    await tester.pump();
    expect(_slider(tester, 1).value, 5.0);
    expect(find.text('+5 dB'), findsOneWidget);

    // band0 旧回写到达：state 更新为 band0=400，不得清掉 band1 的预览。
    gate0.complete();
    await tester.pump();
    expect(fx.state.value.config.levelsMb[0], 400);
    expect(_slider(tester, 0).value, 4.0);
    expect(_slider(tester, 1).value, 5.0, reason: '旧回写不清 band1 预览');
    expect(find.text('+5 dB'), findsOneWidget);

    // band1 防抖到点提交，最终显示与 state 一致。
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
      (index: 1, levelMb: 500),
    ]);
    expect(fx.state.value.config.levelsMb[0], 400);
    expect(fx.state.value.config.levelsMb[1], 500);
    expect(fx.state.value.config.presetId, 'custom');
    expect(_slider(tester, 0).value, 4.0);
    expect(_slider(tester, 1).value, 5.0);
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('band0 提交在途时切预设：旧回写不清新拖动预览且最终一致', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    final gate0 = Completer<void>();
    fx.setBandLevelGates[0] = gate0;
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(4.0);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));

    // 旧提交仍在途时切换预设：立即清空旧预览并请求 rock。
    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    expect(fx.applyPresetCalls, <String>['rock']);
    expect(_chipSelected(tester, 'rock'), isTrue);
    for (var i = 0; i < _testBands.length; i++) {
      expect(_slider(tester, i).value, 3.0, reason: 'band $i rock');
    }

    // 切预设后开始拖 band1，旧提交才完成并回写。
    _slider(tester, 1).onChanged!(5.0);
    await tester.pump();
    gate0.complete();
    await tester.pump();
    // 旧回写（fake 按当前状态叠加 band0=400）不清 band1 预览。
    expect(_slider(tester, 0).value, 4.0);
    expect(_slider(tester, 1).value, 5.0);
    expect(find.text('+5 dB'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
      (index: 1, levelMb: 500),
    ]);
    // 最终显示与 state / 调用一致。
    expect(fx.state.value.config.levelsMb, <int>[400, 500, 300, 300, 300]);
    expect(_slider(tester, 0).value, 4.0);
    expect(_slider(tester, 1).value, 5.0);
    expect(_slider(tester, 2).value, 3.0);
    expect(_chipSelected(tester, 'custom'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切预设后旧提交完成不清理同频段新拖动预览，最终以新提交为准', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    final gate0 = Completer<void>();
    fx.setBandLevelGates[0] = gate0;
    await _mountSheet(tester, fx, size: const Size(390, 900));

    _slider(tester, 0).onChanged!(4.0);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));

    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    expect(_slider(tester, 0).value, 3.0);

    // 新预览出现后（防抖未到点），旧提交才完成并回写。
    _slider(tester, 0).onChanged!(6.0);
    await tester.pump();
    expect(_slider(tester, 0).value, 6.0);
    gate0.complete();
    await tester.pump();
    expect(_slider(tester, 0).value, 6.0, reason: '旧回调不清理新预览');
    expect(find.text('+6 dB'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
      (index: 0, levelMb: 400),
      (index: 0, levelMb: 600),
    ]);
    expect(fx.state.value.config.levelsMb[0], 600);
    expect(_slider(tester, 0).value, 6.0);
    expect(_slider(tester, 1).value, 3.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接近零的负增益（-4 mB 等）显示为 0 dB 而非 -0 dB', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'custom',
        levelsMb: const <int>[-4, 4, -40, -1, 100],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    expect(find.text('0 dB'), findsNWidgets(3));
    expect(find.text('-0 dB'), findsNothing);
    expect(find.text('+0 dB'), findsNothing);
    expect(find.text('-0.4 dB'), findsOneWidget);
    expect(find.text('+1 dB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('卸载时仍有防抖计时器/在途提交：不泄漏、不提交、不 setState', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    final gate = Completer<void>();
    fx.setBandLevelGates[0] = gate;
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_directHost(fx));
    await tester.pumpAndSettle();

    // band0 提交进入在途；band1 仅挂起防抖计时器。
    _slider(tester, 0).onChanged!(4.0);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));
    _slider(tester, 1).onChanged!(5.0);
    await tester.pump();
    expect(fx.setBandLevelCalls, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(fx.setBandLevelCalls, hasLength(1), reason: '挂起的防抖不应再提交');

    // 卸载后在途提交完成：不触发已卸载面板 setState，也不抛异常。
    gate.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('不可用态动态切换为可用态显示控件，再切回不可用态', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = const EqualizerState(available: false);
    await _mountSheet(tester, fx, size: const Size(390, 900));
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
    expect(find.byType(Slider), findsNothing);

    fx.state.value = _availableState(
      enabled: true,
      presetId: 'rock',
      levelsMb: const <int>[300, 0, -200, 100, 50],
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsNothing);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(5));
    expect(find.byType(ChoiceChip), findsNWidgets(7));
    expect(find.byKey(const ValueKey('music-eq-reset')), findsOneWidget);
    expect(_enableSwitch(tester).value, isTrue);
    expect(_chipSelected(tester, 'rock'), isTrue);
    expect(_slider(tester, 0).value, 3.0);

    fx.state.value = const EqualizerState(available: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('music-eq-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
    expect(find.byType(Slider), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('可用态 320dp + textScale 1.5 不溢出且控件可操作', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'rock',
        levelsMb: const <int>[300, 0, -200, 100, 50],
      );
    await _mountSheet(tester, fx, size: const Size(320, 640), textScale: 1.5);
    expect(find.byKey(const ValueKey('music-eq-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-eq-enable')), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(5));
    expect(tester.takeException(), isNull);
    final rect = tester.getRect(find.byKey(const ValueKey('music-eq-sheet')));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.right, lessThanOrEqualTo(320.5));
    expect(rect.bottom, lessThanOrEqualTo(640.5));

    final reset = find.byKey(const ValueKey('music-eq-reset'));
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(fx.resetCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fake 写入后同步 loadResult 并按位置维护 levelsMb（对齐真实服务）', (tester) async {
    final fx = _FakeAudioFx()
      ..loadResult = _availableState(
        enabled: true,
        presetId: 'flat',
        levelsMb: const <int>[0, 0, 0, 0, 0],
      );
    await _mountSheet(tester, fx, size: const Size(390, 900));

    await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
    await tester.pumpAndSettle();
    expect(fx.loadResult.config.enabled, isTrue);
    expect(fx.loadResult.config.presetId, 'rock');
    expect(fx.loadResult.config.levelsMb, <int>[300, 300, 300, 300, 300]);

    _slider(tester, 1).onChangeEnd!(
      9.0,
    ); // clamp 到 band 上限 +12 dB? 不，9 dB=900 在 ±1200 内
    await tester.pump();
    expect(fx.state.value.config.presetId, 'custom');
    expect(fx.state.value.config.levelsMb, <int>[300, 900, 300, 300, 300]);
    expect(fx.loadResult, same(fx.state.value));

    const narrowBands = <EqualizerBand>[
      EqualizerBand(index: 0, centerHz: 60, minMb: -300, maxMb: 300),
      EqualizerBand(index: 1, centerHz: 230, minMb: -300, maxMb: 300),
    ];
    fx.state.value = _availableState(
      bands: narrowBands,
      enabled: true,
      presetId: 'custom',
      levelsMb: const <int>[0, 0],
    );
    await tester.pump();
    _slider(tester, 0).onChangeEnd!(9.0);
    await tester.pump();
    expect(fx.setBandLevelCalls.last, (index: 0, levelMb: 300));
    expect(fx.state.value.config.levelsMb, <int>[300, 0]);
    expect(fx.loadResult, same(fx.state.value));

    // 直接调用 fake：超出 band 范围的值被 clamp，且按列表位置写入。
    await fx.setBandLevel(1, -900);
    expect(fx.state.value.config.presetId, 'custom');
    expect(fx.state.value.config.levelsMb, <int>[300, -300]);
    expect(fx.loadResult, same(fx.state.value));
    await tester.pump();

    await tester.ensureVisible(find.byKey(const ValueKey('music-eq-reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-eq-reset')));
    await tester.pumpAndSettle();
    expect(fx.state.value.config.enabled, isFalse);
    expect(fx.state.value.config.presetId, 'flat');
    expect(fx.state.value.config.levelsMb, <int>[0, 0]);
    expect(fx.loadResult, same(fx.state.value));
    expect(tester.takeException(), isNull);
  });

  group('频谱可视化（契约 §3）', () {
    test('SpectrumVisualizerPainter shouldRepaint 比较形态/bars/颜色/基线', () {
      const colors = <Color>[Color(0xFF22D3EE), Color(0xFF818CF8)];
      const otherColors = <Color>[Color(0xFFEF5038), Color(0xFF818CF8)];
      const baselineColor = Color(0xFFE8E4DE);
      final painter = SpectrumVisualizerPainter(
        form: SpectrumForm.neonBars,
        bars: const <double>[0.1, 0.2],
        colors: colors,
        baselineColor: baselineColor,
      );
      expect(
        painter.shouldRepaint(
          SpectrumVisualizerPainter(
            form: SpectrumForm.neonBars,
            bars: const <double>[0.1, 0.2],
            colors: const <Color>[Color(0xFF22D3EE), Color(0xFF818CF8)],
            baselineColor: baselineColor,
          ),
        ),
        isFalse,
      );
      expect(
        painter.shouldRepaint(
          SpectrumVisualizerPainter(
            form: SpectrumForm.neonBars,
            bars: const <double>[0.1, 0.3],
            colors: colors,
            baselineColor: baselineColor,
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          SpectrumVisualizerPainter(
            form: SpectrumForm.dotMatrix,
            bars: const <double>[0.1, 0.2],
            colors: colors,
            baselineColor: baselineColor,
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          SpectrumVisualizerPainter(
            form: SpectrumForm.neonBars,
            bars: const <double>[0.1, 0.2],
            colors: otherColors,
            baselineColor: baselineColor,
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          SpectrumVisualizerPainter(
            form: SpectrumForm.neonBars,
            bars: const <double>[0.1, 0.2],
            colors: colors,
            baselineColor: Color(0xFF000000),
          ),
        ),
        isTrue,
      );
    });

    testWidgets('SpectrumVisualizerPainter 绘制：不足补 0、非有限/越界值不抛异常', (
      tester,
    ) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: CustomPaint(
              size: const Size(200, 80),
              painter: const SpectrumVisualizerPainter(
                form: SpectrumForm.neonBars,
                bars: <double>[0.5, -1.0, 2.0, double.nan, double.infinity],
                colors: <Color>[Color(0xFFEF5038), Color(0xFF818CF8)],
                baselineColor: Color(0xFFE8E4DE),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CustomPaint(
            size: Size.zero,
            painter: const SpectrumVisualizerPainter(
              form: SpectrumForm.neonBars,
              bars: <double>[],
              colors: <Color>[],
              baselineColor: Color(0xFFE8E4DE),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('可用态非墨水屏显示频谱区块（标题/开关/说明），初始无画布且语义为显示频谱', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        final fake = _FakeSpectrum();
        final fx = _FakeAudioFx()..loadResult = _availableState();
        await _mountSheet(
          tester,
          fx,
          spectrum: fake,
          size: const Size(390, 900),
        );
        final palette = HomePalette.of(
          tester.element(find.byType(MusicEqualizerSheet)),
        );
        final toggleFinder = find.byKey(
          const ValueKey('music-eq-spectrum-toggle'),
        );
        expect(toggleFinder, findsOneWidget);
        expect(find.text('频谱'), findsOneWidget);
        expect(find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('music-eq-spectrum-canvas')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('music-eq-spectrum-status')),
          findsNothing,
        );
        expect(fake.startCalls, 0);
        expect(fake.stopCalls, 0);

        final title = tester.widget<Text>(find.text('频谱'));
        expect(title.style?.fontSize, inInclusiveRange(14.0, 15.0));
        expect(title.style?.fontWeight, FontWeight.w600);
        expect(title.style?.color, palette.ink);
        expect(title.maxLines, 1);
        final note = tester.widget<Text>(
          find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'),
        );
        expect(note.style?.fontSize, inInclusiveRange(11.5, 12.0));
        expect(note.style?.color, palette.muted);
        expect(note.maxLines, isNull);
        final icon = tester.widget<Icon>(find.byIcon(LucideIcons.audio_lines));
        expect(icon.size, 18);
        expect(icon.color, palette.muted);

        final toggle = _spectrumToggle(tester);
        expect(toggle.value, isFalse);
        expect(toggle.onChanged, isNotNull);
        expect(toggle.activeTrackColor, palette.accentFill);
        expect(toggle.activeThumbColor, palette.onAccent);
        expect(toggle.inactiveTrackColor, palette.line);
        expect(toggle.inactiveThumbColor, palette.surface);
        expect(
          toggle.trackOutlineColor?.resolve(<WidgetState>{}),
          palette.line,
        );

        // 位置：启用均衡器开关行下方、预设 chips 上方。
        final enableY = tester
            .getTopLeft(find.byKey(const ValueKey('music-eq-enable')))
            .dy;
        final toggleY = tester.getTopLeft(toggleFinder).dy;
        final presetY = tester
            .getTopLeft(find.byKey(const ValueKey('music-eq-preset-flat')))
            .dy;
        expect(enableY, lessThan(toggleY));
        expect(toggleY, lessThan(presetY));

        // 语义：合并节点 label=显示频谱、toggled=false，不重复朗读可见标题。
        final node = tester.getSemantics(toggleFinder);
        expect(node.label, '显示频谱');
        expect(node.flagsCollection.isToggled, ui.Tristate.isFalse);
        expect(
          node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
        expect(find.bySemanticsLabel('显示频谱'), findsOneWidget);
        expect(find.bySemanticsLabel('频谱'), findsNothing);

        // 开启后 semantics 仍唯一，toggled 同步为 true。
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(fake.startCalls, 1);
        final onNode = tester.getSemantics(toggleFinder);
        expect(onNode.label, '显示频谱');
        expect(onNode.flagsCollection.isToggled, ui.Tristate.isTrue);
        expect(find.bySemanticsLabel('显示频谱'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('点击频谱开关：requesting 等待授权且开关禁用，active 出现画布并仅画布随 bars 重建', (
      tester,
    ) async {
      final fake = _FakeSpectrum();
      final gate = Completer<MusicSpectrumStartOutcome>();
      fake.startGate = gate;
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );
      expect(canvasFinder, findsNothing);

      await tester.tap(toggleFinder);
      await tester.pump();
      expect(fake.startCalls, 1);
      expect(fake.calls, <String>['start']);
      expect(_spectrumStatus(tester), '等待授权…');
      final waiting = _spectrumToggle(tester);
      expect(waiting.value, isTrue);
      expect(waiting.onChanged, isNull, reason: '请求中开关禁用');
      expect(canvasFinder, findsNothing);
      final statusText = tester.widget<Text>(
        find.byKey(const ValueKey('music-eq-spectrum-status')),
      );
      expect(statusText.style?.color, palette.muted);

      gate.complete(MusicSpectrumStartOutcome.started);
      await tester.pumpAndSettle();
      expect(fake.state.value.active, isTrue);
      expect(fake.state.value.requesting, isFalse);
      expect(_spectrumStatus(tester), isNull);
      final active = _spectrumToggle(tester);
      expect(active.value, isTrue);
      expect(active.onChanged, isNotNull);

      expect(canvasFinder, findsOneWidget);
      final canvasSize = tester.getSize(canvasFinder);
      expect(canvasSize.height, 120);
      expect(canvasSize.width, greaterThan(0));
      final container = tester.widget<Container>(canvasFinder);
      expect(container.constraints?.minHeight, 120);
      expect(container.constraints?.maxHeight, 120);
      expect(container.padding, const EdgeInsets.fromLTRB(10, 10, 10, 10));
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, palette.soft);
      expect(decoration.borderRadius, BorderRadius.circular(10));
      expect(decoration.border, Border.all(color: palette.line, width: 0.8));
      expect(
        find.ancestor(of: canvasFinder, matching: find.byType(RepaintBoundary)),
        findsWidgets,
      );

      final firstPainter = _spectrumPainter(tester);
      expect(firstPainter.bars, hasLength(kSpectrumBarCount));
      expect(firstPainter.bars.every((value) => value == 0.0), isTrue);
      expect(firstPainter.bars, fake.state.value.bars);
      expect(firstPainter.form, SpectrumForm.neonBars);
      expect(
        firstPainter.colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );
      expect(firstPainter.baselineColor, palette.line);

      // 记下画布以外的组件实例：bars 帧更新不应重建整个 sheet / section。
      final switchBefore = tester.widget<Switch>(toggleFinder);
      final headerBefore = tester.widget<Text>(find.text('均衡器'));
      final containerBefore = tester.widget<Container>(canvasFinder);
      final nextBars = List<double>.generate(
        kSpectrumBarCount,
        (i) => (i + 1) / kSpectrumBarCount,
      );
      fake.publishActive(nextBars);
      await tester.pump();
      final secondPainter = _spectrumPainter(tester);
      expect(secondPainter.bars, nextBars);
      expect(secondPainter.shouldRepaint(firstPainter), isTrue);
      expect(tester.widget<Switch>(toggleFinder), same(switchBefore));
      expect(tester.widget<Text>(find.text('均衡器')), same(headerBefore));
      expect(tester.widget<Container>(canvasFinder), same(containerBefore));
      expect(
        tester
            .widget<CustomPaint>(
              find.descendant(
                of: canvasFinder,
                matching: find.byType(CustomPaint),
              ),
            )
            .painter,
        same(secondPainter),
      );

      // 再发一帧相同 bars：新 painter 但 shouldRepaint=false。
      final sameBars = List<double>.of(nextBars);
      fake.publishActive(sameBars);
      await tester.pump();
      final thirdPainter = _spectrumPainter(tester);
      expect(thirdPainter.bars, sameBars);
      expect(thirdPainter.shouldRepaint(secondPainter), isFalse);

      // 关闭开关：stop 调用、画布消失、开关 off。
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.stopCalls, 1);
      expect(fake.calls, <String>['start', 'stop']);
      expect(canvasFinder, findsNothing);
      expect(_spectrumStatus(tester), isNull);
      final off = _spectrumToggle(tester);
      expect(off.value, isFalse);
      expect(off.onChanged, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('关闭面板与直接卸载不 stop：active 保持，重新打开显示开关 on + 画布', (tester) async {
      final fake = _FakeSpectrum();
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      await tester.tap(find.byKey(const ValueKey('music-eq-spectrum-toggle')));
      await tester.pumpAndSettle();
      expect(fake.state.value.active, isTrue);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsOneWidget,
      );
      expect(fake.stopCalls, 0);

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      // 面板关闭不再停止采集，state 保持 active。
      expect(fake.stopCalls, 0);
      expect(fake.state.value.active, isTrue);

      // 再次打开：不重新 start，由 state 驱动显示开关 on + 画布。
      await tester.tap(find.byKey(const ValueKey('open-eq-sheet')));
      await tester.pumpAndSettle();
      expect(fake.startCalls, 1);
      expect(_spectrumToggle(tester).value, isTrue);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsOneWidget,
      );
      expect(_spectrumPainter(tester).bars, hasLength(kSpectrumBarCount));

      // 直接卸载同样不 stop，采集保持 active。
      await _unmount(tester);
      expect(fake.stopCalls, 0);
      expect(fake.state.value.active, isTrue);
      expect(fake.calls, <String>['start']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('等待授权中卸载面板不调用 stop，迟到结果正常生效不抛异常', (tester) async {
      final fake = _FakeSpectrum();
      final gate = Completer<MusicSpectrumStartOutcome>();
      fake.startGate = gate;
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_directHost(fx, spectrum: fake));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-eq-spectrum-toggle')));
      await tester.pump();
      expect(_spectrumStatus(tester), '等待授权…');
      expect(fake.stopCalls, 0);

      await _unmount(tester);
      expect(fake.stopCalls, 0);
      gate.complete(MusicSpectrumStartOutcome.started);
      await tester.pump();
      // 未 stop，因此在途 start 正常置 active；面板已卸载不抛异常。
      expect(fake.state.value.active, isTrue);
      expect(fake.state.value.requesting, isFalse);
      expect(fake.calls, <String>['start']);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '独立挂载区块：后台 paused/hidden/detached 调用 stop，inactive 不停，dispose 不 stop',
      (tester) async {
        final fake = _FakeSpectrum();
        final fx = _FakeAudioFx()..loadResult = _availableState();
        await tester.binding.setSurfaceSize(const Size(390, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });
        await tester.pumpWidget(_directHost(fx, spectrum: fake));
        await tester.pumpAndSettle();
        final toggleFinder = find.byKey(
          const ValueKey('music-eq-spectrum-toggle'),
        );
        final canvasFinder = find.byKey(
          const ValueKey('music-eq-spectrum-canvas'),
        );

        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(fake.state.value.active, isTrue);
        expect(canvasFinder, findsOneWidget);
        expect(fake.startCalls, 1);
        expect(fake.stopCalls, 0);

        // inactive（尚未进入后台）不停止采集。
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(fake.stopCalls, 0);
        expect(fake.state.value.active, isTrue);
        expect(canvasFinder, findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();

        var expectedStops = 0;
        for (final lifecycle in const <AppLifecycleState>[
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.detached,
        ]) {
          if (!fake.state.value.active) {
            await tester.tap(toggleFinder);
            await tester.pumpAndSettle();
          }
          expect(fake.state.value.active, isTrue, reason: '$lifecycle');
          expect(canvasFinder, findsOneWidget, reason: '$lifecycle');
          tester.binding.handleAppLifecycleStateChanged(lifecycle);
          await tester.pump();
          expectedStops++;
          expect(fake.stopCalls, expectedStops, reason: '$lifecycle');
          expect(fake.state.value.active, isFalse, reason: '$lifecycle');
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          // 恢复前台后不自动重启。
          expect(fake.state.value.active, isFalse, reason: '$lifecycle');
          expect(canvasFinder, findsNothing, reason: '$lifecycle');
          expect(_spectrumToggle(tester).value, isFalse, reason: '$lifecycle');
          expect(
            _spectrumToggle(tester).onChanged,
            isNotNull,
            reason: '$lifecycle',
          );
        }

        // 再次开启后直接卸载：dispose 不 stop，采集保持 active。
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(fake.state.value.active, isTrue);
        expect(fake.stopCalls, expectedStops);
        await _unmount(tester);
        expect(fake.stopCalls, expectedStops);
        expect(fake.state.value.active, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'permissionDenied/unavailable 显示文案、开关 off 且无画布，重试时清除旧状态并在成功后恢复',
      (tester) async {
        final fake = _FakeSpectrum()
          ..outcome = MusicSpectrumStartOutcome.unavailable;
        final fx = _FakeAudioFx()..loadResult = _availableState();
        await _mountSheet(
          tester,
          fx,
          spectrum: fake,
          size: const Size(390, 900),
        );
        final palette = HomePalette.of(
          tester.element(find.byType(MusicEqualizerSheet)),
        );
        final toggleFinder = find.byKey(
          const ValueKey('music-eq-spectrum-toggle'),
        );
        final canvasFinder = find.byKey(
          const ValueKey('music-eq-spectrum-canvas'),
        );

        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(fake.startCalls, 1);
        expect(_spectrumStatus(tester), '当前设备不支持频谱显示');
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('music-eq-spectrum-status')),
              )
              .style
              ?.color,
          palette.muted,
        );
        var sw = _spectrumToggle(tester);
        expect(sw.value, isFalse);
        expect(sw.onChanged, isNotNull, reason: '可重试');
        expect(canvasFinder, findsNothing);

        // 重试遇到权限拒绝：新请求的 requesting 清除旧文案，随后显示 denied。
        fake.outcome = MusicSpectrumStartOutcome.permissionDenied;
        final gate = Completer<MusicSpectrumStartOutcome>();
        fake.startGate = gate;
        await tester.tap(toggleFinder);
        await tester.pump();
        expect(fake.startCalls, 2);
        expect(_spectrumStatus(tester), '等待授权…');
        expect(_spectrumToggle(tester).onChanged, isNull);
        gate.complete(MusicSpectrumStartOutcome.permissionDenied);
        await tester.pumpAndSettle();
        expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
        sw = _spectrumToggle(tester);
        expect(sw.value, isFalse);
        expect(sw.onChanged, isNotNull);
        expect(canvasFinder, findsNothing);

        // 再次重试成功：清除 denied 状态并显示画布。
        fake.startGate = null;
        fake.outcome = MusicSpectrumStartOutcome.started;
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(fake.startCalls, 3);
        expect(_spectrumStatus(tester), isNull);
        expect(canvasFinder, findsOneWidget);
        sw = _spectrumToggle(tester);
        expect(sw.value, isTrue);
        expect(sw.onChanged, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('替身未更新 state 时按 start 返回值兜底提示；start 抛异常不崩溃', (tester) async {
      final fake = _FakeSpectrum()
        ..markRequesting = false
        ..applyOutcome = false
        ..outcome = MusicSpectrumStartOutcome.permissionDenied;
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.state.value.active, isFalse);
      expect(fake.state.value.permissionDenied, isFalse);
      expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);

      fake.outcome = MusicSpectrumStartOutcome.unavailable;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(_spectrumStatus(tester), '当前设备不支持频谱显示');
      expect(_spectrumToggle(tester).value, isFalse);

      // state 停在 requesting 但 start 返回 denied（异常替身）：返回值覆盖 stale
      // requesting，仍可点击重试。
      fake.markRequesting = true;
      fake.outcome = MusicSpectrumStartOutcome.permissionDenied;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 3);
      expect(fake.state.value.requesting, isTrue);
      expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);

      fake.outcome = MusicSpectrumStartOutcome.unavailable;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 4);
      expect(_spectrumStatus(tester), '当前设备不支持频谱显示');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);

      // 复位替身残留的 requesting 状态（真实服务会自行复位）。
      fake.state.value = const MusicSpectrumState();
      await tester.pump();
      expect(_spectrumStatus(tester), isNull);

      fake.markRequesting = false;
      fake.startError = StateError('channel exploded');
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 5);
      expect(_spectrumStatus(tester), isNull);
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);
      expect(tester.takeException(), isNull);

      // busy 兜底不再进入终止性 requesting：开关回 off 可重试，无状态文案。
      fake.startError = null;
      fake.outcome = MusicSpectrumStartOutcome.busy;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 6);
      expect(_spectrumStatus(tester), isNull);
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull, reason: 'busy 可重试');
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsNothing,
      );

      // 重试成功不再卡死。
      fake
        ..markRequesting = true
        ..applyOutcome = true
        ..outcome = MusicSpectrumStartOutcome.started;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 7);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsOneWidget,
      );
      expect(_spectrumToggle(tester).value, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('busy（真实 START_BUSY 复位 idle）不卡死：开关 off 可重试并成功', (tester) async {
      final fake = _FakeSpectrum()..outcome = MusicSpectrumStartOutcome.busy;
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 1);
      expect(fake.state.value.active, isFalse);
      expect(fake.state.value.requesting, isFalse);
      expect(_spectrumStatus(tester), isNull);
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);
      expect(canvasFinder, findsNothing);

      fake.outcome = MusicSpectrumStartOutcome.started;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fake.startCalls, 2);
      expect(canvasFinder, findsOneWidget);
      expect(_spectrumToggle(tester).value, isTrue);
      expect(_spectrumStatus(tester), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('加载异常/不可用态不构建频谱区块；可用态转不可用时不停止频谱', (tester) async {
      // load 抛异常 → 不可用态：无频谱区块、不 start/stop。
      final errorFake = _FakeSpectrum();
      final errorFx = _FakeAudioFx()..loadError = StateError('probe failed');
      await _mountSheet(
        tester,
        errorFx,
        spectrum: errorFake,
        size: const Size(390, 900),
      );
      expect(
        find.byKey(const ValueKey('music-eq-unavailable')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-toggle')),
        findsNothing,
      );
      expect(find.text('频谱'), findsNothing);
      expect(find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'), findsNothing);
      expect(errorFake.startCalls, 0);
      expect(errorFake.stopCalls, 0);
      await _unmount(tester);

      // 不可用态 → 无频谱区块。
      final unavailableFake = _FakeSpectrum();
      final unavailableFx = _FakeAudioFx()
        ..loadResult = const EqualizerState(available: false);
      await _mountSheet(
        tester,
        unavailableFx,
        spectrum: unavailableFake,
        size: const Size(390, 900),
      );
      expect(find.text('频谱'), findsNothing);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-toggle')),
        findsNothing,
      );
      expect(unavailableFake.startCalls, 0);
      expect(unavailableFake.stopCalls, 0);
      await _unmount(tester);

      // 可用态激活频谱后转不可用：区块卸载但不 stop，采集保持 active。
      final fake = _FakeSpectrum();
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      await tester.tap(find.byKey(const ValueKey('music-eq-spectrum-toggle')));
      await tester.pumpAndSettle();
      expect(fake.state.value.active, isTrue);
      fx.state.value = const EqualizerState(available: false);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-eq-unavailable')),
        findsOneWidget,
      );
      expect(find.text('频谱'), findsNothing);
      expect(fake.stopCalls, 0);
      expect(fake.state.value.active, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('墨水屏整个频谱区块不构建、不采集', (tester) async {
      einkModeNotifier.value = true;
      final fake = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(
        tester,
        fx,
        eink: true,
        spectrum: fake,
        size: const Size(390, 900),
      );
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      expect(palette.eink, isTrue);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-toggle')),
        findsNothing,
      );
      expect(find.text('频谱'), findsNothing);
      expect(find.text('显示频谱'), findsNothing);
      expect(find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'), findsNothing);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-status')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsNothing,
      );
      expect(find.byIcon(LucideIcons.audio_lines), findsNothing);
      expect(
        find.byKey(const ValueKey('music-spectrum-form-neonBars')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-spectrum-color-neon')),
        findsNothing,
      );
      expect(find.text('形态'), findsNothing);
      expect(find.byType(Switch), findsOneWidget); // 仅启用均衡器
      expect(fake.startCalls, 0);
      expect(fake.stopCalls, 0);
      await _unmount(tester);
      expect(fake.stopCalls, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('频谱区块在 320dp/1280dp 与矮视口（640x300）不溢出且可滚动操作', (tester) async {
      for (final size in const <Size>[
        Size(320, 640),
        Size(1280, 800),
        Size(640, 300),
      ]) {
        final fake = _FakeSpectrum(
          initial: MusicSpectrumState(
            active: true,
            bars: List<double>.filled(kSpectrumBarCount, 0.5),
          ),
        );
        final fx = _FakeAudioFx()..loadResult = _availableState();
        await _mountSheet(tester, fx, spectrum: fake, size: size);
        final canvasFinder = find.byKey(
          const ValueKey('music-eq-spectrum-canvas'),
        );
        expect(
          find.byKey(const ValueKey('music-eq-spectrum-toggle')),
          findsOneWidget,
          reason: '$size',
        );
        expect(canvasFinder, findsOneWidget, reason: '$size');
        expect(
          _spectrumPainter(tester).bars,
          hasLength(kSpectrumBarCount),
          reason: '$size',
        );
        expect(tester.takeException(), isNull, reason: '$size');

        final sheetRect = tester.getRect(
          find.byKey(const ValueKey('music-eq-sheet')),
        );
        expect(sheetRect.width, lessThanOrEqualTo(640.5), reason: '$size');
        expect(sheetRect.left, greaterThanOrEqualTo(0), reason: '$size');
        expect(
          sheetRect.right,
          lessThanOrEqualTo(size.width + 0.5),
          reason: '$size',
        );
        expect(sheetRect.top, greaterThanOrEqualTo(0), reason: '$size');
        expect(
          sheetRect.bottom,
          lessThanOrEqualTo(size.height + 0.5),
          reason: '$size',
        );
        if (size.width > 640) {
          expect(
            sheetRect.left,
            closeTo((size.width - 640) / 2, 0.5),
            reason: '$size',
          );
        }
        final canvasSize = tester.getSize(canvasFinder);
        expect(canvasSize.height, 120, reason: '$size');
        expect(
          canvasSize.width,
          lessThanOrEqualTo(sheetRect.width),
          reason: '$size',
        );
        expect(canvasSize.width, greaterThan(0), reason: '$size');

        // 关闭开关：画布消失、停止采集。
        await tester.tap(
          find.byKey(const ValueKey('music-eq-spectrum-toggle')),
        );
        await tester.pumpAndSettle();
        expect(fake.stopCalls, 1, reason: '$size');
        expect(canvasFinder, findsNothing, reason: '$size');

        // 纵向滚动到底部重置按钮可点。
        final reset = find.byKey(const ValueKey('music-eq-reset'));
        await tester.ensureVisible(reset);
        await tester.pumpAndSettle();
        await tester.tap(reset);
        await tester.pumpAndSettle();
        expect(fx.resetCalls, 1, reason: '$size');
        expect(tester.takeException(), isNull, reason: '$size');
        await _unmount(tester);
      }
    });

    testWidgets('didUpdateWidget 更换 spectrum：换监听、不停止旧频谱并展示新频谱画布', (
      tester,
    ) async {
      final fakeA = _FakeSpectrum();
      final fakeB = _FakeSpectrum();
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(_directHost(fx, spectrum: fakeA));
      await tester.pumpAndSettle();
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fakeA.state.value.active, isTrue);
      expect(canvasFinder, findsOneWidget);

      await tester.pumpWidget(_directHost(fx, spectrum: fakeB));
      await tester.pumpAndSettle();
      // 只换监听：旧实例不 stop，保持 active。
      expect(fakeA.stopCalls, 0);
      expect(fakeA.state.value.active, isTrue);
      expect(canvasFinder, findsNothing);
      expect(_spectrumToggle(tester).value, isFalse);

      // 旧服务后续通知不再影响面板。
      fakeA.publishActive(List<double>.filled(kSpectrumBarCount, 0.9));
      await tester.pump();
      expect(canvasFinder, findsNothing);
      expect(_spectrumToggle(tester).value, isFalse);

      // 新服务状态生效。
      final bars = List<double>.generate(
        kSpectrumBarCount,
        (i) => i / kSpectrumBarCount,
      );
      fakeB.publishActive(bars);
      await tester.pump();
      expect(canvasFinder, findsOneWidget);
      expect(_spectrumPainter(tester).bars, bars);
      expect(_spectrumToggle(tester).value, isTrue);

      await _unmount(tester);
      expect(fakeA.stopCalls, 0);
      expect(fakeB.stopCalls, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点击标题文本区域可切换频谱开关；请求授权中点击不触发', (tester) async {
      final fake = _FakeSpectrum();
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      final titleFinder = find.text('频谱');
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-title-toggle')),
        findsOneWidget,
      );

      // 点标题文本中心（不是 Switch 本体）→ 与开关相同的开启逻辑。
      await tester.tapAt(tester.getCenter(titleFinder));
      await tester.pumpAndSettle();
      expect(fake.startCalls, 1);
      expect(canvasFinder, findsOneWidget);
      expect(_spectrumToggle(tester).value, isTrue);

      // 激活时再点标题 → 与开关相同的关闭逻辑。
      await tester.tapAt(tester.getCenter(titleFinder));
      await tester.pumpAndSettle();
      expect(fake.stopCalls, 1);
      expect(canvasFinder, findsNothing);
      expect(_spectrumToggle(tester).value, isFalse);

      // 请求授权中（start 在途）点标题不触发新的 start/stop。
      final gate = Completer<MusicSpectrumStartOutcome>();
      fake.startGate = gate;
      await tester.tapAt(tester.getCenter(titleFinder));
      await tester.pump();
      expect(fake.startCalls, 2);
      expect(fake.stopCalls, 1);
      expect(_spectrumStatus(tester), '等待授权…');
      expect(_spectrumToggle(tester).onChanged, isNull);
      await tester.tapAt(tester.getCenter(titleFinder));
      await tester.pump();
      expect(fake.startCalls, 2);
      expect(fake.stopCalls, 1);
      expect(_spectrumStatus(tester), '等待授权…');
      expect(canvasFinder, findsNothing);

      gate.complete(MusicSpectrumStartOutcome.started);
      await tester.pumpAndSettle();
      expect(canvasFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('英文 + 320dp + 1.5 字号权限说明完整显示不截断不溢出', (tester) async {
      const noteText =
          'Showing the spectrum needs microphone access. It only analyzes the music being played; nothing is recorded or saved.';
      final fake = _FakeSpectrum();
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(
        tester,
        fx,
        spectrum: fake,
        size: const Size(320, 640),
        textScale: 1.5,
        locale: const Locale('en', 'US'),
      );
      expect(find.text('Spectrum'), findsOneWidget);
      final noteFinder = find.text(noteText);
      expect(noteFinder, findsOneWidget);
      final note = tester.widget<Text>(noteFinder);
      expect(note.maxLines, isNull);
      expect(note.overflow, isNull);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: noteFinder, matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.height, greaterThan(0));
      expect(tester.takeException(), isNull);

      final sheetRect = tester.getRect(
        find.byKey(const ValueKey('music-eq-sheet')),
      );
      expect(sheetRect.left, greaterThanOrEqualTo(0));
      expect(sheetRect.right, lessThanOrEqualTo(320.5));
      expect(sheetRect.bottom, lessThanOrEqualTo(640.5));

      // 说明变长后仍可滚动到底部重置按钮。
      final reset = find.byKey(const ValueKey('music-eq-reset'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(fx.resetCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('换 spectrum 后在途 start 迟到完成不覆盖新频谱的本地提示与状态（旧频谱不 stop）', (
      tester,
    ) async {
      final fakeA = _FakeSpectrum();
      final gateA = Completer<MusicSpectrumStartOutcome>();
      fakeA.startGate = gateA;
      final fakeB = _FakeSpectrum()
        ..markRequesting = false
        ..applyOutcome = false
        ..outcome = MusicSpectrumStartOutcome.permissionDenied;
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(_directHost(fx, spectrum: fakeA));
      await tester.pumpAndSettle();
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );

      // A 的 start 在途。
      await tester.tap(toggleFinder);
      await tester.pump();
      expect(fakeA.startCalls, 1);
      expect(_spectrumStatus(tester), '等待授权…');

      // 在途时换到 B：A 不被 stop，区块重置为 B 的 idle 状态。
      await tester.pumpWidget(_directHost(fx, spectrum: fakeB));
      await tester.pumpAndSettle();
      expect(fakeA.stopCalls, 0);
      expect(_spectrumStatus(tester), isNull);
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);

      // B 产生本地兜底 denied 提示（B 不更新 state）。
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fakeB.startCalls, 1);
      expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);

      // A 的迟到结果完成：旧实例未被 stop 因而自身变为 active，但不得覆盖
      // B 的提示/状态，也不得卡住 B 的开关。
      gateA.complete(MusicSpectrumStartOutcome.started);
      await tester.pumpAndSettle();
      expect(fakeA.state.value.active, isTrue);
      expect(fakeB.state.value.active, isFalse);
      expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);
      expect(canvasFinder, findsNothing);

      // B 仍可重试成功（_starting 未被 A 的迟到回调干扰）。
      fakeB
        ..markRequesting = true
        ..applyOutcome = true
        ..outcome = MusicSpectrumStartOutcome.started;
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(fakeB.startCalls, 2);
      expect(canvasFinder, findsOneWidget);
      expect(_spectrumStatus(tester), isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('真实 MusicSpectrum + fake 通道：拒绝文案 → 授权帧画布 → 关闭面板不 stop', (
      tester,
    ) async {
      final channel = _RecordingSpectrumChannel()
        ..startResponse = const <String, dynamic>{
          'started': false,
          'granted': false,
          'reason': 'no_permission',
        };
      final events = _FakeSpectrumEvents();
      final spectrum = MusicSpectrum(channel: channel, events: events);
      final fx = _FakeAudioFx()..loadResult = _availableState();
      addTearDown(() async {
        spectrum.dispose();
        if (!events.controller.isClosed) await events.controller.close();
      });
      await _mountSheet(
        tester,
        fx,
        spectrum: spectrum,
        size: const Size(390, 900),
      );
      final toggleFinder = find.byKey(
        const ValueKey('music-eq-spectrum-toggle'),
      );
      final canvasFinder = find.byKey(
        const ValueKey('music-eq-spectrum-canvas'),
      );

      // 权限拒绝：service 置 permissionDenied，UI 显示拒绝文案，开关 off 可重试。
      await tester.tap(toggleFinder);
      await tester.pump();
      // 真实服务失败路径会 await 广播订阅 cancel()（Dart `_nullFuture` 在
      // root zone 调度，fake-async 下借 runAsync 让真实事件循环推进）。
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(channel.calls, <String>['start']);
      expect(spectrum.state.value.permissionDenied, isTrue);
      expect(spectrum.state.value.requesting, isFalse);
      expect(_spectrumStatus(tester), '未获得麦克风权限，无法显示频谱；可在系统设置中开启「录音」权限');
      expect(_spectrumToggle(tester).value, isFalse);
      expect(_spectrumToggle(tester).onChanged, isNotNull);
      expect(canvasFinder, findsNothing);

      // 授权成功：active + 32 零 bars → 画布出现；收帧后 painter bars 非全 0。
      channel.startResponse = const <String, dynamic>{
        'started': true,
        'granted': true,
      };
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(channel.calls, <String>['start', 'start']);
      expect(spectrum.state.value.active, isTrue);
      expect(spectrum.state.value.bars, hasLength(kSpectrumBarCount));
      expect(canvasFinder, findsOneWidget);
      expect(_spectrumStatus(tester), isNull);
      expect(_spectrumToggle(tester).value, isTrue);
      expect(events.controller.hasListener, isTrue);

      final silentPainter = _spectrumPainter(tester);
      expect(silentPainter.bars, hasLength(kSpectrumBarCount));
      expect(silentPainter.bars.every((value) => value == 0.0), isTrue);

      events.controller.add(<String, dynamic>{
        'type': 'frame',
        'fft': List<int>.filled(128, 255),
        'samplingRate': 44100,
      });
      await tester.pump();
      final framePainter = _spectrumPainter(tester);
      expect(framePainter.bars, hasLength(kSpectrumBarCount));
      expect(framePainter.bars.any((value) => value > 0.0), isTrue);
      expect(framePainter.bars, spectrum.state.value.bars);
      expect(spectrum.state.value.samplingRate, 44100);

      // 关闭面板：不再 stop 通道/复位服务，事件订阅保持（由曲库页生命周期负责）。
      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      expect(channel.calls, <String>['start', 'start']);
      expect(spectrum.state.value.active, isTrue);
      expect(events.controller.hasListener, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('激活后显示形态/配色选择器：点击更新 painter 并经 appearance 持久化；外部变更同步刷新', (
      tester,
    ) async {
      final fake = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.4),
        ),
      );
      final fx = _FakeAudioFx()..loadResult = _availableState();
      final library = _FakeAppearanceLibrary();
      final appearance = MusicAppearanceStore(library: library);
      await _mountSheet(
        tester,
        fx,
        spectrum: fake,
        appearance: appearance,
        size: const Size(390, 900),
      );
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      for (final form in SpectrumForm.values) {
        expect(
          find.byKey(ValueKey('music-spectrum-form-${form.name}')),
          findsOneWidget,
        );
      }
      for (final mode in SpectrumColorMode.values) {
        expect(
          find.byKey(ValueKey('music-spectrum-color-${mode.name}')),
          findsOneWidget,
        );
      }
      expect(find.text('形态'), findsOneWidget);
      expect(find.text('配色'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-form-neonBars')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-neon')),
            )
            .selected,
        isTrue,
      );
      final initialPainter = _spectrumPainter(tester);
      expect(initialPainter.form, SpectrumForm.neonBars);
      expect(
        initialPainter.colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );

      // 选择器位于画布下方。
      final canvasBottom = tester
          .getBottomLeft(find.byKey(const ValueKey('music-eq-spectrum-canvas')))
          .dy;
      final formChipTop = tester
          .getTopLeft(
            find.byKey(const ValueKey('music-spectrum-form-neonBars')),
          )
          .dy;
      expect(formChipTop, greaterThan(canvasBottom));

      // 点击形态：painter.form、chip selected、appearance 与存储同步更新。
      await tester.tap(
        find.byKey(const ValueKey('music-spectrum-form-dotMatrix')),
      );
      await tester.pump();
      final formPainter = _spectrumPainter(tester);
      expect(formPainter.form, SpectrumForm.dotMatrix);
      expect(formPainter.colors, initialPainter.colors);
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-form-dotMatrix')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-form-neonBars')),
            )
            .selected,
        isFalse,
      );
      expect(
        appearance.spectrumStyle.value,
        const MusicSpectrumStyle(form: SpectrumForm.dotMatrix),
      );
      expect(library.savedSpectrumConfigs, hasLength(1));
      expect(library.savedSpectrumConfigs.last, <String, dynamic>{
        'form': 'dotMatrix',
        'colorMode': 'neon',
      });
      expect(library.spectrumConfig, <String, dynamic>{
        'form': 'dotMatrix',
        'colorMode': 'neon',
      });

      // 点击配色：painter.colors 随模式变化，形态保持不变。
      await tester.tap(
        find.byKey(const ValueKey('music-spectrum-color-rainbow')),
      );
      await tester.pump();
      final rainbowPainter = _spectrumPainter(tester);
      expect(rainbowPainter.form, SpectrumForm.dotMatrix);
      expect(
        rainbowPainter.colors,
        resolveSpectrumColors(SpectrumColorMode.rainbow, palette),
      );
      expect(rainbowPainter.colors.toSet().length, greaterThan(1));
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-rainbow')),
            )
            .selected,
        isTrue,
      );
      expect(
        appearance.spectrumStyle.value,
        const MusicSpectrumStyle(
          form: SpectrumForm.dotMatrix,
          colorMode: SpectrumColorMode.rainbow,
        ),
      );
      expect(library.savedSpectrumConfigs, hasLength(2));
      expect(library.savedSpectrumConfigs.last, <String, dynamic>{
        'form': 'dotMatrix',
        'colorMode': 'rainbow',
      });

      // 外部 notifier 变化自动刷新画布与选择器。
      appearance.spectrumStyle.value = const MusicSpectrumStyle(
        form: SpectrumForm.flowWave,
        colorMode: SpectrumColorMode.theme,
      );
      await tester.pump();
      final externalPainter = _spectrumPainter(tester);
      expect(externalPainter.form, SpectrumForm.flowWave);
      expect(
        externalPainter.colors,
        resolveSpectrumColors(SpectrumColorMode.theme, palette),
      );
      expect(
        externalPainter.colors.every((c) => c == palette.accentFill),
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-form-flowWave')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-theme')),
            )
            .selected,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await _unmount(tester);
      appearance.dispose();
    });

    testWidgets('无 appearance 时用本地状态切换形态/配色且不落盘、不抛异常', (tester) async {
      final fake = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final fx = _FakeAudioFx()..loadResult = _availableState();
      await _mountSheet(tester, fx, spectrum: fake, size: const Size(390, 900));
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      expect(_spectrumPainter(tester).form, SpectrumForm.neonBars);
      await tester.ensureVisible(
        find.byKey(const ValueKey('music-spectrum-form-radialAurora')),
      );
      await tester.tap(
        find.byKey(const ValueKey('music-spectrum-form-radialAurora')),
      );
      await tester.pump();
      expect(_spectrumPainter(tester).form, SpectrumForm.radialAurora);
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('music-spectrum-color-aurora')),
      );
      await tester.tap(
        find.byKey(const ValueKey('music-spectrum-color-aurora')),
      );
      await tester.pump();
      final painter = _spectrumPainter(tester);
      expect(painter.form, SpectrumForm.radialAurora);
      expect(
        painter.colors,
        resolveSpectrumColors(SpectrumColorMode.aurora, palette),
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-aurora')),
            )
            .selected,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('cover 配色：有封面取色、封面缺失/切换后回退霓虹', (tester) async {
      clearSpectrumCoverPaletteCache();
      addTearDown(clearSpectrumCoverPaletteCache);
      final dir = Directory.systemTemp.createTempSync('eq-spectrum-cover-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}cover.png')
        ..writeAsBytesSync(base64Decode(_coverPngBase64));
      final expectedPalette = await tester.runAsync<List<Color>>(
        () => loadSpectrumCoverPalette(file.path),
      );
      expect(expectedPalette, isNotNull);
      expect(expectedPalette!, isNotEmpty);

      final coverTrack = _coverTrack('c1', coverPath: file.path);
      final player = _FakeCoverPlayer(coverTrack);
      final fake = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final fx = _FakeAudioFx()..loadResult = _availableState();
      final library = _FakeAppearanceLibrary();
      final appearance = MusicAppearanceStore(
        library: library,
        initialSpectrumStyle: const MusicSpectrumStyle(
          colorMode: SpectrumColorMode.cover,
        ),
      );
      await _mountSheet(
        tester,
        fx,
        spectrum: fake,
        appearance: appearance,
        player: player,
        size: const Size(390, 900),
      );
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-cover')),
            )
            .selected,
        isTrue,
      );
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(
          SpectrumColorMode.cover,
          palette,
          coverColors: expectedPalette,
        ),
      );
      expect(
        _spectrumPainter(tester).colors,
        isNot(equals(resolveSpectrumColors(SpectrumColorMode.neon, palette))),
      );

      // 封面缺失：提取结果为空 → 回退霓虹调色板。
      final missingPath = '${dir.path}${Platform.pathSeparator}missing.png';
      await tester.runAsync(() => loadSpectrumCoverPalette(missingPath));
      player.setCurrent(_coverTrack('c2', coverPath: missingPath));
      await tester.pumpAndSettle();
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(
          SpectrumColorMode.cover,
          palette,
          coverColors: const <Color>[],
        ),
      );
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );
      expect(tester.takeException(), isNull);
      await _unmount(tester);
      appearance.dispose();
    });

    testWidgets(
      '320dp 激活后横向滚动可点最右 cover chip；重复点已选 chip 不重复持久化；画布经 ClipRRect 裁剪',
      (tester) async {
        final fake = _FakeSpectrum(
          initial: MusicSpectrumState(
            active: true,
            bars: List<double>.filled(kSpectrumBarCount, 0.5),
          ),
        );
        final fx = _FakeAudioFx()..loadResult = _availableState();
        final library = _FakeAppearanceLibrary();
        final appearance = MusicAppearanceStore(library: library);
        await _mountSheet(
          tester,
          fx,
          spectrum: fake,
          appearance: appearance,
          size: const Size(320, 640),
        );
        final palette = HomePalette.of(
          tester.element(find.byType(MusicEqualizerSheet)),
        );
        final canvas = find.byKey(const ValueKey('music-eq-spectrum-canvas'));
        expect(canvas, findsOneWidget);
        final clipFinder = find.descendant(
          of: canvas,
          matching: find.byType(ClipRRect),
        );
        expect(clipFinder, findsOneWidget);
        expect(
          tester.widget<ClipRRect>(clipFinder).borderRadius,
          BorderRadius.circular(10),
        );
        final customPaintFinder = find.descendant(
          of: clipFinder,
          matching: find.byType(CustomPaint),
        );
        expect(customPaintFinder, findsOneWidget);

        // 点击已选中的默认形态 chip：不重复写入。
        await tester.ensureVisible(
          find.byKey(const ValueKey('music-spectrum-form-neonBars')),
        );
        await tester.tap(
          find.byKey(const ValueKey('music-spectrum-form-neonBars')),
        );
        await tester.pump();
        expect(library.savedSpectrumConfigs, isEmpty);

        // 320dp 下横向滚动到最右配色 chip（cover）并点击。
        final coverChip = find.byKey(
          const ValueKey('music-spectrum-color-cover'),
        );
        await tester.ensureVisible(coverChip);
        await tester.pumpAndSettle();
        await tester.tap(coverChip);
        await tester.pump();
        expect(
          appearance.spectrumStyle.value,
          const MusicSpectrumStyle(colorMode: SpectrumColorMode.cover),
        );
        expect(library.savedSpectrumConfigs, hasLength(1));
        expect(library.savedSpectrumConfigs.last, <String, dynamic>{
          'form': 'neonBars',
          'colorMode': 'cover',
        });
        expect(tester.widget<ChoiceChip>(coverChip).selected, isTrue);
        final painter = _spectrumPainter(tester);
        expect(painter.form, SpectrumForm.neonBars);
        expect(
          painter.colors,
          resolveSpectrumColors(
            SpectrumColorMode.cover,
            palette,
            coverColors: const <Color>[],
          ),
        );

        // 再次点击已选中的 cover chip：不重复写入。
        await tester.ensureVisible(coverChip);
        await tester.pumpAndSettle();
        await tester.tap(coverChip);
        await tester.pump();
        expect(library.savedSpectrumConfigs, hasLength(1));
        expect(tester.takeException(), isNull);
        await _unmount(tester);
        appearance.dispose();
      },
    );

    testWidgets('didUpdateWidget 替换 appearance：选择器与画布跟随新 notifier 并写入新库', (
      tester,
    ) async {
      final fake = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final fx = _FakeAudioFx()..loadResult = _availableState();
      final libraryA = _FakeAppearanceLibrary();
      final libraryB = _FakeAppearanceLibrary();
      final appearanceA = MusicAppearanceStore(
        library: libraryA,
        initialSpectrumStyle: const MusicSpectrumStyle(
          form: SpectrumForm.neonBars,
          colorMode: SpectrumColorMode.neon,
        ),
      );
      final appearanceB = MusicAppearanceStore(
        library: libraryB,
        initialSpectrumStyle: const MusicSpectrumStyle(
          form: SpectrumForm.flowWave,
          colorMode: SpectrumColorMode.aurora,
        ),
      );
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        _directHost(fx, spectrum: fake, appearance: appearanceA),
      );
      await tester.pumpAndSettle();
      final palette = HomePalette.of(
        tester.element(find.byType(MusicEqualizerSheet)),
      );
      expect(_spectrumPainter(tester).form, SpectrumForm.neonBars);
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );

      await tester.pumpWidget(
        _directHost(fx, spectrum: fake, appearance: appearanceB),
      );
      await tester.pumpAndSettle();
      expect(_spectrumPainter(tester).form, SpectrumForm.flowWave);
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(SpectrumColorMode.aurora, palette),
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-form-flowWave')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
              find.byKey(const ValueKey('music-spectrum-color-aurora')),
            )
            .selected,
        isTrue,
      );

      // 旧 appearance 变化不再影响画布；新 appearance 外部变化仍刷新。
      appearanceA.spectrumStyle.value = const MusicSpectrumStyle(
        form: SpectrumForm.classicMirror,
        colorMode: SpectrumColorMode.rainbow,
      );
      await tester.pump();
      expect(_spectrumPainter(tester).form, SpectrumForm.flowWave);
      appearanceB.spectrumStyle.value = const MusicSpectrumStyle(
        form: SpectrumForm.classicMirror,
        colorMode: SpectrumColorMode.theme,
      );
      await tester.pump();
      expect(_spectrumPainter(tester).form, SpectrumForm.classicMirror);
      expect(
        _spectrumPainter(tester).colors,
        resolveSpectrumColors(SpectrumColorMode.theme, palette),
      );

      // 选择器点击写入新库，不再写旧库。
      await tester.ensureVisible(
        find.byKey(const ValueKey('music-spectrum-color-neon')),
      );
      await tester.tap(find.byKey(const ValueKey('music-spectrum-color-neon')));
      await tester.pump();
      expect(libraryA.savedSpectrumConfigs, isEmpty);
      expect(libraryB.savedSpectrumConfigs, hasLength(1));
      expect(libraryB.savedSpectrumConfigs.last, <String, dynamic>{
        'form': 'classicMirror',
        'colorMode': 'neon',
      });
      expect(tester.takeException(), isNull);
      await _unmount(tester);
      appearanceA.dispose();
      appearanceB.dispose();
    });
  });
}
