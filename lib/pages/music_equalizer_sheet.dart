import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_audio_fx.dart';
import '../widgets/home/home_design.dart';

/// 本地音乐均衡器面板：开关、预设与各频段增益滑块。
///
/// 内容组件（不自带 `Scaffold`），由 [MusicLibraryPage] 的 AppBar 入口以
/// `showModalBottomSheet` 弹出；也可直接嵌入/挂载在页面中。
class MusicEqualizerSheet extends StatefulWidget {
  const MusicEqualizerSheet({super.key, required this.audioFx});

  /// 均衡器服务门面；面板只读 [state] 并转发用户操作。
  final MusicAudioFx audioFx;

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
