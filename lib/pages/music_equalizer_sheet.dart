import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_audio_fx.dart';
import '../services/music_spectrum.dart';
import '../widgets/home/home_design.dart';

/// 本地音乐均衡器面板：开关、预设、频谱区块与各频段增益滑块。
///
/// 内容组件（不自带 `Scaffold`），由 [MusicLibraryPage] 的 AppBar 入口以
/// `showModalBottomSheet` 弹出；也可直接嵌入/挂载在页面中。
class MusicEqualizerSheet extends StatefulWidget {
  const MusicEqualizerSheet({super.key, required this.audioFx, this.spectrum});

  /// 均衡器服务门面；面板只读 [state] 并转发用户操作。
  final MusicAudioFx audioFx;

  /// 频谱可视化服务；为空时回退到 [MusicSpectrum.instance]。
  final MusicSpectrum? spectrum;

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

  @override
  void initState() {
    super.initState();
    _lastConfig = widget.audioFx.state.value.config;
    widget.audioFx.state.addListener(_onState);
    unawaited(_load());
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

/// 频谱柱状图画笔：32 条等宽圆角柱与底部 1px 基线。
///
/// 不访问 [BuildContext]；仅当 [bars] 或颜色变化时重绘。
class SpectrumBarsPainter extends CustomPainter {
  const SpectrumBarsPainter({
    required this.bars,
    required this.barColor,
    required this.baselineColor,
  });

  /// 每柱 0..1 的幅值；不足 [kSpectrumBarCount] 补 0，多余截断。
  final List<double> bars;

  /// 柱体颜色（非墨水屏为 `palette.accentFill`）。
  final Color barColor;

  /// 底部 1px 基线颜色（`palette.line`）。
  final Color baselineColor;

  static const double _barWidth = 4.0;
  static const double _gap = 2.0;
  static const double _minBarHeight = 2.0;
  static const double _barRadius = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final slot = size.width / kSpectrumBarCount;
    final width = math.min(_barWidth, math.max(1.0, slot - _gap));
    final radius = math.min(_barRadius, width / 2);
    final barPaint = Paint()..color = barColor;
    for (var i = 0; i < kSpectrumBarCount; i++) {
      final raw = i < bars.length ? bars[i] : 0.0;
      final level = raw.isFinite ? raw.clamp(0.0, 1.0).toDouble() : 0.0;
      final barHeight = math.max(_minBarHeight, size.height * level);
      final left = slot * i + (slot - width) / 2;
      final rect = Rect.fromLTWH(
        left,
        size.height - barHeight,
        width,
        barHeight,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        barPaint,
      );
    }
    final baselinePaint = Paint()
      ..color = baselineColor
      ..strokeWidth = 1.0;
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      baselinePaint,
    );
  }

  @override
  bool shouldRepaint(covariant SpectrumBarsPainter oldDelegate) {
    return oldDelegate.barColor != barColor ||
        oldDelegate.baselineColor != baselineColor ||
        !listEquals(oldDelegate.bars, bars);
  }
}

/// 频谱区块的本地兜底提示：服务未把 start 结果写回 `state` 时使用。
///
/// 只有终态性错误（拒绝/不可用）会覆盖/补充展示；`busy` 不进入终止性
/// `requesting`（真实 `START_BUSY` 已把 state 复位为 idle，须保持可重试）。
enum _SpectrumLocalNotice { none, permissionDenied, unavailable }

/// 面板内的频谱区块：标题+开关、权限说明、状态文案与实时柱状画布。
///
/// 仅在均衡器可用且非墨水屏时由 [MusicEqualizerSheet] 构建；卸载、切换
/// spectrum 或应用切后台时主动调用 [MusicSpectrum.stop] 停止采集。
class _SpectrumSection extends StatefulWidget {
  const _SpectrumSection({required this.spectrum, required this.palette});

  final MusicSpectrum spectrum;
  final HomePalette palette;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncFlags(widget.spectrum.state.value);
    widget.spectrum.state.addListener(_onSpectrumStateChanged);
  }

  @override
  void didUpdateWidget(covariant _SpectrumSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spectrum, widget.spectrum)) {
      oldWidget.spectrum.state.removeListener(_onSpectrumStateChanged);
      unawaited(oldWidget.spectrum.stop());
      _starting = false;
      _localNotice = _SpectrumLocalNotice.none;
      _syncFlags(widget.spectrum.state.value);
      widget.spectrum.state.addListener(_onSpectrumStateChanged);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.spectrum.state.removeListener(_onSpectrumStateChanged);
    // 关闭面板/区块即停止采集（隐私优先）。
    unawaited(widget.spectrum.stop());
    super.dispose();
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

  Widget _buildCanvas(HomePalette palette) {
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
        child: ValueListenableBuilder<MusicSpectrumState>(
          valueListenable: widget.spectrum.state,
          builder: (context, state, _) {
            return CustomPaint(
              painter: SpectrumBarsPainter(
                bars: state.bars,
                barColor: palette.accentFill,
                baselineColor: palette.line,
              ),
              child: const SizedBox.expand(),
            );
          },
        ),
      ),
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
        if (showCanvas) ...[const SizedBox(height: 8), _buildCanvas(palette)],
      ],
    );
  }
}
