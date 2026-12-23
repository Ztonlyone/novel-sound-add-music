import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_appearance.dart';
import '../services/music_audio_fx.dart';
import '../services/music_player.dart';
import '../services/music_spectrum.dart';
import '../services/music_spectrum_style.dart';
import '../widgets/home/home_design.dart';
import '../widgets/spectrum_visualizer.dart';

/// 本地音乐均衡器面板：开关、预设、频谱区块与各频段增益滑块。
///
/// 内容组件（不自带 `Scaffold`），由 [MusicLibraryPage] 的 AppBar 入口以
/// `showModalBottomSheet` 弹出；也可直接嵌入/挂载在页面中。
class MusicEqualizerSheet extends StatefulWidget {
  const MusicEqualizerSheet({
    super.key,
    required this.audioFx,
    this.spectrum,
    this.appearance,
    this.player,
  });

  /// 均衡器服务门面；面板只读 [state] 并转发用户操作。
  final MusicAudioFx audioFx;

  /// 频谱可视化服务；为空时回退到 [MusicSpectrum.instance]。
  final MusicSpectrum? spectrum;

  /// 外观门面：读写频谱形态/配色；为空时使用面板本地状态且不落盘。
  final MusicAppearanceStore? appearance;

  /// 播放器：用于按当前封面取色；为空时封面配色回退霓虹。
  final MusicPlayer? player;

  @override
  State<MusicEqualizerSheet> createState() => _MusicEqualizerSheetState();
}

class _MusicEqualizerSheetState extends State<MusicEqualizerSheet> {
  static const Duration _debounceDuration = Duration(milliseconds: 120);

  /// 墨水屏滑块的未激活轨道：中性灰（墨水屏允许黑/白/灰）。
  static const Color _einkInactiveTrackColor = Color(0xFFBDBDBD);

  /// 拖动中的本地预览值（mB），按频段索引，避免等待服务回写造成滑块卡顿。
  final Map<int, int> _preview = <int, int>{};

  /// 防抖窗口结束后尚待提交的值（mB），按频段索引。
  final Map<int, int> _pending = <int, int>{};

  /// 每个频段各自的防抖计时器：一个频段的拖动不会取消另一个频段。
  final Map<int, Timer> _debounceTimers = <int, Timer>{};

  /// 每个频段当前在途的提交值（mB）：用于回写识别与 onChangeEnd 去重。
  final Map<int, Set<int>> _inFlight = <int, Set<int>>{};

  /// 每个频段最近一次已提交/在途的值（mB）。
  final Map<int, int> _lastSubmittedMb = <int, int>{};

  /// UI 代际：预设/重置/开关切换/替换服务时递增；旧的在途回调据此失效。
  int _commitGeneration = 0;

  /// 本面板正在等待返回的服务写入数（在途 band 提交/预设/重置/开关）。
  int _activeWrites = 0;

  EqualizerConfig? _lastConfig;
  int _loadGeneration = 0;
  bool _loading = true;

  /// 无 [MusicAppearanceStore] 时的本地形态/配色状态（不落盘）。
  late final ValueNotifier<MusicSpectrumStyle> _localSpectrumStyle;

  @override
  void initState() {
    super.initState();
    _localSpectrumStyle = ValueNotifier<MusicSpectrumStyle>(
      const MusicSpectrumStyle(),
    );
    _lastConfig = widget.audioFx.state.value.config;
    widget.audioFx.state.addListener(_onState);
    unawaited(_load());
  }

  ValueListenable<MusicSpectrumStyle> get _spectrumStyleListenable =>
      widget.appearance?.spectrumStyle ?? _localSpectrumStyle;

  void _onSpectrumStyleChanged(MusicSpectrumStyle style) {
    final appearance = widget.appearance;
    if (appearance != null) {
      unawaited(appearance.setSpectrumStyle(style));
    } else {
      _localSpectrumStyle.value = style;
    }
  }

  @override
  void didUpdateWidget(covariant MusicEqualizerSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.audioFx, widget.audioFx)) {
      oldWidget.audioFx.state.removeListener(_onState);
      widget.audioFx.state.addListener(_onState);
      _clearLocalEdits();
      _lastConfig = widget.audioFx.state.value.config;
      _loading = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _commitGeneration++;
    _cancelAllPendingTimers();
    _preview.clear();
    _inFlight.clear();
    _lastSubmittedMb.clear();
    widget.audioFx.state.removeListener(_onState);
    _localSpectrumStyle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      await widget.audioFx.load();
    } catch (_) {
      // 服务层约定不抛异常；替身或异常时按当前 state 渲染，不崩溃。
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  int _configLevel(EqualizerConfig config, int index) =>
      index >= 0 && index < config.levelsMb.length ? config.levelsMb[index] : 0;

  void _cancelAllPendingTimers() {
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
    _pending.clear();
  }

  /// 清空本地拖动/预览并作废旧的在途 UI 提交（旧回调完成后不再改 UI）。
  void _clearLocalEdits() {
    _commitGeneration++;
    _cancelAllPendingTimers();
    _preview.clear();
    _inFlight.clear();
    _lastSubmittedMb.clear();
  }

  void _onState() {
    if (!mounted) return;
    final config = widget.audioFx.state.value.config;
    if (!identical(config, _lastConfig)) {
      _lastConfig = config;
      _reconcilePreviewWithConfig(config);
    }
    setState(() {});
  }

  void _reconcilePreviewWithConfig(EqualizerConfig config) {
    if (_activeWrites == 0) {
      // 外部配置变化（非本面板发起的写入）：取消拖动并清空全部预览。
      _cancelAllPendingTimers();
      _inFlight.clear();
      _preview.clear();
      return;
    }
    // 本面板写入的回写：只清理已被配置确认（或已失效）的频段预览，
    // 不动其它频段仍在拖动/待提交的新预览。
    _preview.removeWhere((index, value) {
      final configLevel = _configLevel(config, index);
      final pending = _pending[index];
      final inFlight = _inFlight[index]?.contains(value) ?? false;
      if (value == configLevel) {
        if (pending == value && !inFlight) {
          _debounceTimers.remove(index)?.cancel();
          _pending.remove(index);
        }
        return true;
      }
      return pending != value && !inFlight;
    });
  }

  int _mbFor(EqualizerBand band, double db) =>
      (db * 100).round().clamp(band.minMb, band.maxMb).toInt();

  void _onBandChanged(EqualizerBand band, double db) {
    final index = band.index;
    final mb = _mbFor(band, db);
    _debounceTimers.remove(index)?.cancel();
    _pending[index] = mb;
    setState(() => _preview[index] = mb);
    _debounceTimers[index] = Timer(_debounceDuration, () {
      _debounceTimers.remove(index);
      if (!mounted) return;
      final value = _pending.remove(index);
      if (value == null) return;
      unawaited(_commitBandLevel(index, value));
    });
  }

  void _onBandChangeEnd(EqualizerBand band, double db) {
    final index = band.index;
    final mb = _mbFor(band, db);
    _debounceTimers.remove(index)?.cancel();
    _pending.remove(index);
    final config = widget.audioFx.state.value.config;
    final inFlight = _inFlight[index]?.contains(mb) ?? false;
    final confirmedByConfig = _configLevel(config, index) == mb;
    if (_lastSubmittedMb[index] == mb && (inFlight || confirmedByConfig)) {
      // 防抖已经提交过同一值：只收尾本地预览，不重复提交。
      if (mounted && confirmedByConfig && _preview[index] == mb) {
        setState(() => _preview.remove(index));
      }
      return;
    }
    if (mounted && _preview[index] != mb) {
      setState(() => _preview[index] = mb);
    }
    unawaited(_commitBandLevel(index, mb));
  }

  Future<void> _commitBandLevel(int bandIndex, int mb) async {
    final generation = _commitGeneration;
    _lastSubmittedMb[bandIndex] = mb;
    _inFlight.putIfAbsent(bandIndex, () => <int>{}).add(mb);
    _activeWrites++;
    var failed = false;
    try {
      await widget.audioFx.setBandLevel(bandIndex, mb);
    } catch (_) {
      failed = true;
    } finally {
      _activeWrites--;
      if (generation == _commitGeneration) {
        final inFlight = _inFlight[bandIndex];
        if (inFlight != null) {
          inFlight.remove(mb);
          if (inFlight.isEmpty) _inFlight.remove(bandIndex);
        }
      }
    }
    if (!mounted) return;
    if (failed) {
      if (generation == _commitGeneration &&
          _lastSubmittedMb[bandIndex] == mb) {
        _lastSubmittedMb.remove(bandIndex);
      }
      if (generation == _commitGeneration &&
          _preview[bandIndex] == mb &&
          _pending[bandIndex] == null) {
        setState(() => _preview.remove(bandIndex));
      }
      return;
    }
    if (generation != _commitGeneration) return;
    final pending = _pending[bandIndex];
    if (_preview[bandIndex] == mb && (pending == null || pending == mb)) {
      if (pending == mb) {
        _debounceTimers.remove(bandIndex)?.cancel();
        _pending.remove(bandIndex);
      }
      setState(() => _preview.remove(bandIndex));
    }
  }

  Future<void> _runWrite(Future<EqualizerState> Function() action) async {
    _activeWrites++;
    try {
      await action();
    } catch (_) {
      // 服务层已降级；替身抛异常时面板保持当前状态。
    } finally {
      _activeWrites--;
    }
  }

  bool _clearLocalEditsAndReport() {
    final hadPreview = _preview.isNotEmpty || _pending.isNotEmpty;
    _clearLocalEdits();
    return hadPreview;
  }

  Future<void> _applyPreset(String presetId) async {
    if (_clearLocalEditsAndReport() && mounted) {
      setState(() {});
    }
    await _runWrite(() => widget.audioFx.applyPreset(presetId));
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_clearLocalEditsAndReport() && mounted) {
      setState(() {});
    }
    await _runWrite(() => widget.audioFx.setEnabled(enabled));
  }

  Future<void> _reset() async {
    if (_clearLocalEditsAndReport() && mounted) {
      setState(() {});
    }
    await _runWrite(() => widget.audioFx.reset());
  }

  String _formatHz(double centerHz) => centerHz.round().toString();

  String _formatDb(int levelMb) {
    if (levelMb == 0) return '0';
    final fixed = (levelMb / 100.0).toStringAsFixed(1);
    final trimmed = fixed.endsWith('.0')
        ? fixed.substring(0, fixed.length - 2)
        : fixed;
    if (trimmed == '0' || trimmed == '-0') return '0';
    return trimmed.startsWith('-') ? trimmed : '+$trimmed';
  }

  String _presetLabel(AppLocalizations l10n, String id) {
    switch (id) {
      case 'flat':
        return l10n.musicEqualizerPresetFlat;
      case 'pop':
        return l10n.musicEqualizerPresetPop;
      case 'rock':
        return l10n.musicEqualizerPresetRock;
      case 'classical':
        return l10n.musicEqualizerPresetClassical;
      case 'vocal':
        return l10n.musicEqualizerPresetVocal;
      case 'bass':
        return l10n.musicEqualizerPresetBass;
      case 'custom':
        return l10n.musicEqualizerPresetCustom;
      default:
        return id;
    }
  }

  int _levelMbFor(EqualizerBand band, EqualizerConfig config) {
    final preview = _preview[band.index];
    if (preview != null) return preview;
    if (band.index >= 0 && band.index < config.levelsMb.length) {
      return config.levelsMb[band.index];
    }
    return 0;
  }

  Widget _buildHeader(HomePalette palette, AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: const ValueKey('music-eq-handle'),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: palette.line,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  header: true,
                  label: l10n.musicEqualizerTitle,
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.musicEqualizerTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('music-eq-close'),
                tooltip: l10n.musicEqualizerClose,
                onPressed: () => Navigator.maybePop(context),
                icon: Icon(LucideIcons.x, size: 20, color: palette.ink),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLoading(HomePalette palette, AppLocalizations l10n) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Center(
        child: Text(
          l10n.musicEqualizerLoading,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: palette.muted),
        ),
      ),
    );
  }

  Widget _buildUnavailable(HomePalette palette, AppLocalizations l10n) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 36),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LucideIcons.sliders_horizontal,
              size: 30,
              color: palette.muted,
            ),
            const SizedBox(height: 10),
            Text(
              l10n.musicEqualizerUnavailable,
              key: const ValueKey('music-eq-unavailable'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.4, color: palette.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEnableRow(
    HomePalette palette,
    AppLocalizations l10n,
    EqualizerConfig config,
  ) {
    return MergeSemantics(
      child: Row(
        children: [
          Expanded(
            child: Text(
              l10n.musicEqualizerEnable,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
                color: palette.ink,
              ),
            ),
          ),
          // 墨水屏：关 = 白轨黑描边黑滑块；开 = 黑轨白滑块（高对比反转）。
          Switch(
            key: const ValueKey('music-eq-enable'),
            value: config.enabled,
            onChanged: _setEnabled,
            activeThumbColor: palette.onAccent,
            activeTrackColor: palette.accentFill,
            inactiveThumbColor: palette.eink ? palette.ink : palette.surface,
            inactiveTrackColor: palette.eink ? palette.surface : palette.line,
            trackOutlineColor: WidgetStatePropertyAll<Color>(palette.line),
          ),
        ],
      ),
    );
  }

  Widget _buildPresets(
    HomePalette palette,
    AppLocalizations l10n,
    EqualizerConfig config,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < kEqualizerPresetOrder.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _buildPresetChip(
              palette,
              l10n,
              id: kEqualizerPresetOrder[i],
              selected: config.presetId == kEqualizerPresetOrder[i],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetChip(
    HomePalette palette,
    AppLocalizations l10n, {
    required String id,
    required bool selected,
  }) {
    return ChoiceChip(
      key: ValueKey('music-eq-preset-$id'),
      label: Text(_presetLabel(l10n, id)),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => _applyPreset(id),
      labelStyle: TextStyle(
        fontSize: 13.5,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected ? palette.onAccent : palette.ink,
      ),
      selectedColor: palette.accentFill,
      backgroundColor: palette.surface,
      disabledColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      side: BorderSide(
        color: selected ? palette.accentFill : palette.line,
        width: 0.8,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _buildBand(
    BuildContext context,
    EqualizerBand band,
    EqualizerConfig config,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    final levelMb = _levelMbFor(band, config);
    final minDb = (band.minMb / 100.0).clamp(-12.0, 12.0).toDouble();
    final maxDb = (band.maxMb / 100.0).clamp(-12.0, 12.0).toDouble();
    final safeMaxDb = maxDb > minDb ? maxDb : minDb + 1.0;
    final value = (levelMb / 100.0).clamp(minDb, safeMaxDb).toDouble();
    final divisions = ((safeMaxDb - minDb) * 2).round().clamp(2, 48);
    final hzLabel = l10n.musicEqualizerBandHz(_formatHz(band.centerHz));
    final activeColor = palette.accentFill;
    final inactiveColor = palette.eink ? _einkInactiveTrackColor : palette.line;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  hzLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: palette.ink,
                  ),
                ),
              ),
              Text(
                l10n.musicEqualizerDb(_formatDb(levelMb)),
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12.5,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                  color: palette.muted,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              key: ValueKey('music-eq-band-${band.index}'),
              value: value,
              min: minDb,
              max: safeMaxDb,
              divisions: divisions,
              label: hzLabel,
              semanticFormatterCallback: (v) =>
                  l10n.musicEqualizerDb(_formatDb((v * 100).round())),
              activeColor: activeColor,
              inactiveColor: inactiveColor,
              thumbColor: activeColor,
              overlayColor: WidgetStatePropertyAll<Color>(
                activeColor.withValues(alpha: 0.12),
              ),
              onChanged: (db) => _onBandChanged(band, db),
              onChangeEnd: (db) => _onBandChangeEnd(band, db),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControls(
    HomePalette palette,
    AppLocalizations l10n,
    EqualizerState state,
  ) {
    final config = state.config;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildEnableRow(palette, l10n, config),
          if (state.available && !palette.eink) ...[
            const SizedBox(height: 8),
            _SpectrumSection(
              spectrum: widget.spectrum ?? MusicSpectrum.instance,
              palette: palette,
              spectrumStyle: _spectrumStyleListenable,
              onSpectrumStyleChanged: _onSpectrumStyleChanged,
              player: widget.player,
            ),
          ],
          const SizedBox(height: 8),
          _buildPresets(palette, l10n, config),
          const SizedBox(height: 8),
          for (final band in state.bands)
            _buildBand(context, band, config, palette, l10n),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('music-eq-reset'),
              onPressed: _reset,
              icon: const Icon(LucideIcons.rotate_ccw, size: 18),
              label: Text(l10n.musicEqualizerReset),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    HomePalette palette,
    AppLocalizations l10n,
    EqualizerState state,
  ) {
    if (_loading) return _buildLoading(palette, l10n);
    if (!state.available) return _buildUnavailable(palette, l10n);
    return _buildControls(palette, l10n, state);
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final state = widget.audioFx.state.value;
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxHeight = constraints.hasBoundedHeight
              ? math.min(constraints.maxHeight * 0.85, 720.0)
              : 720.0;
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
            child: Material(
              key: const ValueKey('music-eq-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(palette, l10n),
                    Divider(height: 0.8, thickness: 0.8, color: palette.line),
                    Flexible(child: _buildBody(palette, l10n, state)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 频谱区块的本地兜底提示：服务未把 start 结果写回 `state` 时使用。
///
/// 只有终态性错误（拒绝/不可用）会覆盖/补充展示；`busy` 不进入终止性
/// `requesting`（真实 `START_BUSY` 已把 state 复位为 idle，须保持可重试）。
enum _SpectrumLocalNotice { none, permissionDenied, unavailable }

/// 面板内的频谱区块：标题+开关、权限说明、状态文案与实时柱状画布。
///
/// 仅在均衡器可用且非墨水屏时由 [MusicEqualizerSheet] 构建。关闭面板或
/// 切换 spectrum 不再由本区块调用 [MusicSpectrum.stop]（保持采集由曲库页
/// 生命周期与显式开关负责）；独立挂载时应用切后台仍由本区块停止采集。
class _SpectrumSection extends StatefulWidget {
  const _SpectrumSection({
    required this.spectrum,
    required this.palette,
    required this.spectrumStyle,
    required this.onSpectrumStyleChanged,
    this.player,
  });

  final MusicSpectrum spectrum;
  final HomePalette palette;
  final ValueListenable<MusicSpectrumStyle> spectrumStyle;
  final ValueChanged<MusicSpectrumStyle> onSpectrumStyleChanged;
  final MusicPlayer? player;

  @override
  State<_SpectrumSection> createState() => _SpectrumSectionState();
}

class _SpectrumSectionState extends State<_SpectrumSection>
    with WidgetsBindingObserver {
  bool _active = false;
  bool _requesting = false;
  bool _permissionDenied = false;
  bool _unavailable = false;

  /// 本地 `start()` 在途：服务状态尚未更新时也让开关禁用并显示等待文案。
  bool _starting = false;

  /// 服务返回 permissionDenied/unavailable/busy 但未更新 state 时的兜底。
  _SpectrumLocalNotice _localNotice = _SpectrumLocalNotice.none;

  /// 当前封面取色（为空表示无封面/加载失败，cover 模式回退霓虹）。
  String _coverPath = '';
  List<Color> _coverColors = const <Color>[];
  int _coverGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncFlags(widget.spectrum.state.value);
    widget.spectrum.state.addListener(_onSpectrumStateChanged);
    widget.player?.addListener(_onPlayerChanged);
    _syncCoverPath(notify: false);
  }

  @override
  void didUpdateWidget(covariant _SpectrumSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spectrum, widget.spectrum)) {
      oldWidget.spectrum.state.removeListener(_onSpectrumStateChanged);
      // 切换实例只换监听并重置本地提示；不停止旧实例，避免误停仍在播放的频谱。
      _starting = false;
      _localNotice = _SpectrumLocalNotice.none;
      _syncFlags(widget.spectrum.state.value);
      widget.spectrum.state.addListener(_onSpectrumStateChanged);
    }
    if (!identical(oldWidget.player, widget.player)) {
      oldWidget.player?.removeListener(_onPlayerChanged);
      widget.player?.addListener(_onPlayerChanged);
      _syncCoverPath();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coverGeneration++;
    widget.player?.removeListener(_onPlayerChanged);
    widget.spectrum.state.removeListener(_onSpectrumStateChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    _syncCoverPath();
  }

  /// 按当前曲目封面路径重新取色；generation/mounted 守卫丢弃过期结果。
  void _syncCoverPath({bool notify = true}) {
    final path = widget.player?.current?.coverPath ?? '';
    if (path == _coverPath) return;
    _coverPath = path;
    final generation = ++_coverGeneration;
    if (_coverColors.isNotEmpty) {
      if (notify) {
        setState(() => _coverColors = const <Color>[]);
      } else {
        _coverColors = const <Color>[];
      }
    }
    if (path.isEmpty) return;
    unawaited(_loadCoverColors(path, generation));
  }

  Future<void> _loadCoverColors(String path, int generation) async {
    List<Color> colors;
    try {
      colors = await loadSpectrumCoverPalette(path);
    } catch (_) {
      colors = const <Color>[];
    }
    if (!mounted || generation != _coverGeneration) return;
    setState(() => _coverColors = colors);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        unawaited(widget.spectrum.stop());
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
        break;
    }
  }

  void _syncFlags(MusicSpectrumState state) {
    _active = state.active;
    _requesting = state.requesting;
    _permissionDenied = state.permissionDenied;
    _unavailable = state.unavailable;
  }

  /// 仅在开关/状态位变化时重建区块；纯 bars 帧更新交给画布的 builder。
  void _onSpectrumStateChanged() {
    if (!mounted) return;
    final state = widget.spectrum.state.value;
    final changed =
        state.active != _active ||
        state.requesting != _requesting ||
        state.permissionDenied != _permissionDenied ||
        state.unavailable != _unavailable;
    if (!changed) return;
    setState(() {
      _syncFlags(state);
      if (!state.requesting) _starting = false;
      _localNotice = _SpectrumLocalNotice.none;
    });
  }

  /// 服务返回结果但未同步到 `state`（异常替身）时的本地兜底提示。
  _SpectrumLocalNotice _fallbackNotice(
    MusicSpectrumStartOutcome outcome,
    MusicSpectrumState latest,
  ) {
    switch (outcome) {
      case MusicSpectrumStartOutcome.permissionDenied:
        if (latest.permissionDenied || latest.active) {
          return _SpectrumLocalNotice.none;
        }
        return _SpectrumLocalNotice.permissionDenied;
      case MusicSpectrumStartOutcome.unavailable:
        if (latest.unavailable || latest.active) {
          return _SpectrumLocalNotice.none;
        }
        return _SpectrumLocalNotice.unavailable;
      case MusicSpectrumStartOutcome.busy:
        // 不置终止性 requesting：真实 START_BUSY 已把 state 复位为 idle，
        // 开关回 off 可重试；异常替身若仍停在 state.requesting 则按真实
        // state 展示，且 _starting 在本次 start 返回后清除。
        return _SpectrumLocalNotice.none;
      case MusicSpectrumStartOutcome.started:
      case MusicSpectrumStartOutcome.failed:
        return _SpectrumLocalNotice.none;
    }
  }

  Future<void> _toggleSpectrum(bool enabled) async {
    final spectrum = widget.spectrum;
    if (!enabled) {
      if (!mounted) return;
      setState(() => _localNotice = _SpectrumLocalNotice.none);
      try {
        await spectrum.stop();
      } catch (_) {
        // 服务约定不抛；替身异常时保持界面不崩溃。
      }
      // 在途期间换了 spectrum（或已卸载）：不再写入任何本地 UI 状态。
      if (!mounted || !identical(spectrum, widget.spectrum)) return;
      return;
    }
    // 本地兜底（denied/unavailable）可覆盖仍滞留在 state 的 requesting，
    // 此时允许重试；真实的请求中状态由开关禁用拦截。
    final overridden =
        _localNotice == _SpectrumLocalNotice.permissionDenied ||
        _localNotice == _SpectrumLocalNotice.unavailable;
    if (_starting || (_requesting && !overridden)) return;
    setState(() {
      _starting = true;
      _localNotice = _SpectrumLocalNotice.none;
    });
    MusicSpectrumStartOutcome outcome;
    try {
      outcome = await spectrum.start();
    } catch (_) {
      outcome = MusicSpectrumStartOutcome.failed;
    }
    // 在途期间换了 spectrum（或已卸载）：迟到结果不得写 UI / 新频谱状态。
    if (!mounted || !identical(spectrum, widget.spectrum)) return;
    final latest = spectrum.state.value;
    setState(() {
      _starting = false;
      _syncFlags(latest);
      _localNotice = _fallbackNotice(outcome, latest);
    });
  }

  Widget _buildCanvas(HomePalette palette, MusicSpectrumStyle style) {
    return RepaintBoundary(
      child: Container(
        key: const ValueKey('music-eq-spectrum-canvas'),
        height: 120,
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.line, width: 0.8),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: ValueListenableBuilder<MusicSpectrumState>(
            valueListenable: widget.spectrum.state,
            builder: (context, state, _) {
              return CustomPaint(
                painter: SpectrumVisualizerPainter(
                  form: style.form,
                  bars: state.bars,
                  colors: resolveSpectrumColors(
                    style.colorMode,
                    palette,
                    coverColors: _coverColors,
                  ),
                  baselineColor: palette.line,
                ),
                child: const SizedBox.expand(),
              );
            },
          ),
        ),
      ),
    );
  }

  String _formLabel(AppLocalizations l10n, SpectrumForm form) {
    switch (form) {
      case SpectrumForm.neonBars:
        return l10n.musicSpectrumFormNeonBars;
      case SpectrumForm.classicMirror:
        return l10n.musicSpectrumFormClassicMirror;
      case SpectrumForm.dotMatrix:
        return l10n.musicSpectrumFormDotMatrix;
      case SpectrumForm.flowWave:
        return l10n.musicSpectrumFormFlowWave;
      case SpectrumForm.radialAurora:
        return l10n.musicSpectrumFormRadialAurora;
    }
  }

  String _colorModeLabel(AppLocalizations l10n, SpectrumColorMode mode) {
    switch (mode) {
      case SpectrumColorMode.theme:
        return l10n.musicSpectrumColorTheme;
      case SpectrumColorMode.neon:
        return l10n.musicSpectrumColorNeon;
      case SpectrumColorMode.rainbow:
        return l10n.musicSpectrumColorRainbow;
      case SpectrumColorMode.aurora:
        return l10n.musicSpectrumColorAurora;
      case SpectrumColorMode.cover:
        return l10n.musicSpectrumColorCover;
    }
  }

  Widget _buildChoiceChip({
    required HomePalette palette,
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ChoiceChip(
      key: key,
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) {
        if (selected) return;
        onTap();
      },
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected ? palette.onAccent : palette.ink,
      ),
      selectedColor: palette.accentFill,
      backgroundColor: palette.surface,
      disabledColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      side: BorderSide(
        color: selected ? palette.accentFill : palette.line,
        width: 0.8,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _buildStyleRow({
    required HomePalette palette,
    required String label,
    required List<Widget> chips,
  }) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: palette.muted,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < chips.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  chips[i],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStyleSelectors(
    HomePalette palette,
    AppLocalizations l10n,
    MusicSpectrumStyle style,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildStyleRow(
          palette: palette,
          label: l10n.musicSpectrumFormLabel,
          chips: [
            for (final form in SpectrumForm.values)
              _buildChoiceChip(
                palette: palette,
                key: ValueKey('music-spectrum-form-${form.name}'),
                label: _formLabel(l10n, form),
                selected: style.form == form,
                onTap: () =>
                    widget.onSpectrumStyleChanged(style.copyWith(form: form)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        _buildStyleRow(
          palette: palette,
          label: l10n.musicSpectrumColorLabel,
          chips: [
            for (final mode in SpectrumColorMode.values)
              _buildChoiceChip(
                palette: palette,
                key: ValueKey('music-spectrum-color-${mode.name}'),
                label: _colorModeLabel(l10n, mode),
                selected: style.colorMode == mode,
                onTap: () => widget.onSpectrumStyleChanged(
                  style.copyWith(colorMode: mode),
                ),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final l10n = AppLocalizations.of(context);
    final notice = _localNotice;
    final showDenied =
        notice == _SpectrumLocalNotice.permissionDenied ||
        (notice == _SpectrumLocalNotice.none &&
            !_requesting &&
            !_starting &&
            _permissionDenied);
    final showUnavailable =
        !showDenied &&
        (notice == _SpectrumLocalNotice.unavailable ||
            (notice == _SpectrumLocalNotice.none &&
                !_requesting &&
                !_starting &&
                _unavailable));
    // 仅真实 state.requesting 或 start 在途（_starting）禁用开关并展示等待；
    // 本地兜底不会进入终止性 requesting。
    final showRequesting =
        !showDenied && !showUnavailable && (_requesting || _starting);
    final statusText = showRequesting
        ? l10n.musicSpectrumRequesting
        : showDenied
        ? l10n.musicSpectrumPermissionDenied
        : showUnavailable
        ? l10n.musicSpectrumUnavailable
        : null;
    final showCanvas =
        _active && !showRequesting && !showDenied && !showUnavailable;
    final switchOn = _active || showRequesting;
    final canToggle = !showRequesting;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        MergeSemantics(
          child: Row(
            children: [
              // 标题/图标区域也可切换开关（与 Switch 同一逻辑；请求中/禁用不触发）。
              Expanded(
                child: GestureDetector(
                  key: const ValueKey('music-eq-spectrum-title-toggle'),
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: canToggle
                      ? () => unawaited(_toggleSpectrum(!switchOn))
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: Icon(
                            LucideIcons.audio_lines,
                            size: 18,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Semantics(
                            label: l10n.musicSpectrumEnable,
                            excludeSemantics: true,
                            child: Text(
                              l10n.musicSpectrumTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: palette.ink,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Switch(
                key: const ValueKey('music-eq-spectrum-toggle'),
                value: switchOn,
                onChanged: canToggle
                    ? (value) => unawaited(_toggleSpectrum(value))
                    : null,
                activeThumbColor: palette.onAccent,
                activeTrackColor: palette.accentFill,
                inactiveThumbColor: palette.eink
                    ? palette.ink
                    : palette.surface,
                inactiveTrackColor: palette.eink
                    ? palette.surface
                    : palette.line,
                trackOutlineColor: WidgetStatePropertyAll<Color>(palette.line),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.musicSpectrumPermissionNote,
          softWrap: true,
          style: TextStyle(fontSize: 12, height: 1.35, color: palette.muted),
        ),
        if (statusText != null) ...[
          const SizedBox(height: 4),
          Text(
            statusText,
            key: const ValueKey('music-eq-spectrum-status'),
            style: TextStyle(fontSize: 12, height: 1.35, color: palette.muted),
          ),
        ],
        if (showCanvas) ...[
          const SizedBox(height: 8),
          ValueListenableBuilder<MusicSpectrumStyle>(
            valueListenable: widget.spectrumStyle,
            builder: (context, style, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildCanvas(palette, style),
                const SizedBox(height: 8),
                _buildStyleSelectors(palette, l10n, style),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
