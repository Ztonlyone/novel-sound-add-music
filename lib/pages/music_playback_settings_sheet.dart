import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_appearance.dart';
import '../services/music_desktop_lyrics.dart';
import '../services/music_playback_settings.dart';
import '../services/playback_format.dart';
import '../services/music_sleep_timer.dart';
import '../services/music_player.dart';
import '../widgets/home/home_design.dart';
import 'music_desktop_lyrics_style_sheet.dart';

/// 播放模式显示名称（列表播放 / 单曲循环 / 随机播放）。
String musicPlaybackModeLabel(AppLocalizations l10n, MusicPlaybackMode mode) {
  switch (mode) {
    case MusicPlaybackMode.list:
      return l10n.musicPlayModeList;
    case MusicPlaybackMode.repeatOne:
      return l10n.musicPlayModeRepeatOne;
    case MusicPlaybackMode.shuffle:
      return l10n.musicPlayModeShuffle;
  }
}

/// 播放模式图标：列表播放 / 单曲循环 / 随机播放。
IconData musicPlaybackModeIcon(MusicPlaybackMode mode) {
  switch (mode) {
    case MusicPlaybackMode.list:
      return LucideIcons.list_music;
    case MusicPlaybackMode.repeatOne:
      return LucideIcons.repeat_1;
    case MusicPlaybackMode.shuffle:
      return LucideIcons.shuffle;
  }
}

Widget _sectionTitle(
  String text,
  HomePalette palette, {
  bool singleLine = false,
}) => Text(
  text,
  maxLines: singleLine ? 1 : null,
  overflow: singleLine ? TextOverflow.ellipsis : null,
  style: TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w600,
    color: palette.ink,
  ),
);

Widget _choiceChip({
  required HomePalette palette,
  required Key key,
  required String label,
  required bool selected,
  required VoidCallback onTap,
  Widget? avatar,
  // 默认保持原有紧凑高度；false 时使用默认 48dp 触控高度（显示方式芯片）。
  bool compact = true,
}) {
  return ChoiceChip(
    key: key,
    avatar: avatar,
    label: Text(label),
    selected: selected,
    showCheckmark: false,
    onSelected: (_) => onTap(),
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
    visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
    materialTapTargetSize: compact
        ? MaterialTapTargetSize.shrinkWrap
        : MaterialTapTargetSize.padded,
  );
}

/// 「显示方式」区：两枚模式芯片、切换结果内联反馈与关闭态提示。
class _DesktopLyricsModeSection extends StatefulWidget {
  const _DesktopLyricsModeSection({
    required this.palette,
    required this.l10n,
    required this.desktopLyrics,
  });

  final HomePalette palette;
  final AppLocalizations l10n;
  final MusicDesktopLyrics desktopLyrics;

  @override
  State<_DesktopLyricsModeSection> createState() =>
      _DesktopLyricsModeSectionState();
}

class _DesktopLyricsModeSectionState extends State<_DesktopLyricsModeSection> {
  String? _feedback;

  Future<void> _selectMode(MusicDesktopLyricsMode mode) async {
    MusicDesktopLyricsOutcome outcome;
    try {
      outcome = await widget.desktopLyrics.setDisplayMode(mode);
    } catch (_) {
      outcome = MusicDesktopLyricsOutcome.failed;
    }
    if (!mounted) return;
    final l10n = widget.l10n;
    final String? feedback;
    switch (outcome) {
      case MusicDesktopLyricsOutcome.failed:
        feedback = l10n.musicDesktopLyricsFailed;
      case MusicDesktopLyricsOutcome.permissionDenied:
        feedback = l10n.musicDesktopLyricsPermissionDenied;
      case MusicDesktopLyricsOutcome.permissionRequired:
        feedback = l10n.musicDesktopLyricsPermissionNeeded;
      case MusicDesktopLyricsOutcome.unsupported:
        feedback = l10n.musicDesktopLyricsUnsupported;
      case MusicDesktopLyricsOutcome.enabled:
      case MusicDesktopLyricsOutcome.disabled:
        feedback = null;
    }
    setState(() => _feedback = feedback);
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final l10n = widget.l10n;
    final desktopLyrics = widget.desktopLyrics;
    final feedback = _feedback;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionTitle(l10n.musicDesktopLyricsModeTitle, palette),
        const SizedBox(height: 4),
        Text(
          l10n.musicDesktopLyricsModeHint,
          key: const ValueKey('music-desktop-lyrics-mode-hint'),
          style: TextStyle(fontSize: 12, height: 1.35, color: palette.muted),
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder<MusicDesktopLyricsMode>(
          valueListenable: desktopLyrics.mode,
          builder: (context, mode, _) => Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _choiceChip(
                palette: palette,
                key: const ValueKey('music-desktop-lyrics-mode-panel'),
                label: l10n.musicDesktopLyricsModePanel,
                selected: mode == MusicDesktopLyricsMode.panel,
                compact: false,
                onTap: () =>
                    unawaited(_selectMode(MusicDesktopLyricsMode.panel)),
              ),
              _choiceChip(
                palette: palette,
                key: const ValueKey('music-desktop-lyrics-mode-capsule'),
                label: l10n.musicDesktopLyricsModeCapsule,
                selected: mode == MusicDesktopLyricsMode.capsule,
                compact: false,
                onTap: () =>
                    unawaited(_selectMode(MusicDesktopLyricsMode.capsule)),
              ),
            ],
          ),
        ),
        if (feedback != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              feedback,
              key: const ValueKey('music-desktop-lyrics-mode-feedback'),
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: palette.accentFill,
              ),
            ),
          ),
        ValueListenableBuilder<bool>(
          valueListenable: desktopLyrics.enabled,
          builder: (context, enabled, _) => enabled
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    l10n.musicDesktopLyricsModeDisabledHint,
                    key: const ValueKey(
                      'music-desktop-lyrics-mode-disabled-hint',
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: palette.muted,
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// 播放设置底部面板：播放模式、歌曲渐入渐出、音量渐入渐出与应用内音量。
///
/// 传入 [appearance] 时额外显示「桌面歌词」区，可打开独立的桌面歌词样式面板；
/// 为空时完全省略该区以兼容旧调用方。
///
/// 同时传入 [desktopLyrics] 时，在桌面歌词区最上方显示「显示方式」
/// （桌面悬浮歌词 / 顶部胶囊歌词）；为空时隐藏该块以兼容旧调用方。
class MusicPlaybackSettingsSheet extends StatelessWidget {
  const MusicPlaybackSettingsSheet({
    super.key,
    required this.player,
    this.appearance,
    this.desktopLyrics,
  });

  final MusicPlayer player;

  /// 外观门面；为空时不显示桌面歌词样式入口。
  final MusicAppearanceStore? appearance;

  /// 桌面歌词服务；为空时不显示「显示方式」切换块。
  final MusicDesktopLyrics? desktopLyrics;

  Future<void> _openDesktopLyricsStyleSheet(BuildContext context) {
    final appearance = this.appearance;
    if (appearance == null) return Future<void>.value();
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => MusicDesktopLyricsStyleSheet(appearance: appearance),
    );
  }

  Future<void> _pickCustomSleepTimer(
    BuildContext context,
    HomePalette palette,
  ) async {
    final l10n = AppLocalizations.of(context);
    final minutes = await showDialog<int>(
      context: context,
      builder: (_) => _SleepTimerMinutesDialog(palette: palette, l10n: l10n),
    );
    if (minutes == null || !context.mounted) return;
    player.setSleepTimerFor(Duration(minutes: minutes));
  }

  Future<void> _pickCustomPlaybackRate(
    BuildContext context,
    HomePalette palette,
  ) async {
    final l10n = AppLocalizations.of(context);
    final rate = await showDialog<double>(
      context: context,
      builder: (_) => _PlaybackRateDialog(
        palette: palette,
        l10n: l10n,
        initialRate: player.playbackSettings.playbackRate,
      ),
    );
    if (rate == null || !context.mounted) return;
    _apply(
      player.playbackSettings.copyWith(playbackRate: rate),
      retryRate: true,
    );
  }

  Widget _playbackRateSection(
    BuildContext context,
    HomePalette palette,
    AppLocalizations l10n,
    double rate,
  ) {
    final rateText = formatPlaybackRate(rate);
    final isCustom = !kMusicPlaybackRatePresets.contains(rate);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          container: true,
          excludeSemantics: true,
          label: l10n.musicPlaybackRateCurrent(rateText),
          child: Row(
            children: [
              Icon(LucideIcons.gauge, size: 18, color: palette.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.musicPlaybackRateTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$rateText×',
                key: const ValueKey('music-playback-rate-value'),
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final preset in kMusicPlaybackRatePresets)
              _choiceChip(
                palette: palette,
                key: ValueKey(
                  'music-playback-rate-${formatPlaybackRate(preset)}',
                ),
                label: '${formatPlaybackRate(preset)}×',
                selected: rate == preset,
                onTap: () => _apply(
                  player.playbackSettings.copyWith(playbackRate: preset),
                  retryRate: true,
                ),
              ),
            _choiceChip(
              palette: palette,
              key: const ValueKey('music-playback-rate-custom'),
              label: l10n.musicPlaybackRateCustom,
              selected: isCustom,
              avatar: Icon(
                LucideIcons.pencil,
                size: 16,
                color: isCustom ? palette.onAccent : palette.ink,
              ),
              onTap: () => unawaited(_pickCustomPlaybackRate(context, palette)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sleepTimerSection(
    BuildContext context,
    HomePalette palette,
    AppLocalizations l10n,
    MusicSleepTimerState timer,
  ) {
    final off = timer.mode == MusicSleepTimerMode.off;
    final endOfTrack = timer.mode == MusicSleepTimerMode.endOfTrack;
    final duration = timer.mode == MusicSleepTimerMode.duration;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            _choiceChip(
              palette: palette,
              key: const ValueKey('music-sleep-timer-off'),
              label: l10n.musicSleepTimerOff,
              selected: off,
              avatar: Icon(
                LucideIcons.x,
                size: 16,
                color: off ? palette.onAccent : palette.ink,
              ),
              onTap: () {
                if (!off) player.cancelSleepTimer();
              },
            ),
            _choiceChip(
              palette: palette,
              key: const ValueKey('music-sleep-timer-end'),
              label: l10n.musicSleepTimerEndOfTrack,
              selected: endOfTrack,
              avatar: Icon(
                LucideIcons.audio_lines,
                size: 16,
                color: endOfTrack ? palette.onAccent : palette.ink,
              ),
              onTap: () {
                if (!endOfTrack) player.setSleepTimerAfterCurrentTrack();
              },
            ),
            _choiceChip(
              palette: palette,
              key: const ValueKey('music-sleep-timer-custom'),
              label: l10n.musicSleepTimerCustom,
              selected: duration,
              avatar: Icon(
                LucideIcons.timer,
                size: 16,
                color: duration ? palette.onAccent : palette.ink,
              ),
              onTap: () => unawaited(_pickCustomSleepTimer(context, palette)),
            ),
          ],
        ),
        if (endOfTrack)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              l10n.musicSleepTimerEndNote,
              key: const ValueKey('music-sleep-timer-note'),
              style: TextStyle(fontSize: 12, height: 1.3, color: palette.muted),
            ),
          ),
        if (duration)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              l10n.musicSleepTimerRemaining(
                formatMusicSleepTimerRemaining(timer.remaining),
              ),
              key: const ValueKey('music-sleep-timer-countdown'),
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: palette.ink,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
  }

  void _apply(MusicPlaybackSettings next, {bool retryRate = false}) {
    if (next == player.playbackSettings && !retryRate) return;
    unawaited(player.updatePlaybackSettings(next));
  }

  Widget _buildHeader(
    BuildContext context,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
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
                  label: l10n.musicPlaybackSettingsTitle,
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.musicPlaybackSettingsTitle,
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
                key: const ValueKey('music-playback-settings-close'),
                tooltip: l10n.musicLyricsClose,
                onPressed: () => Navigator.maybePop(context),
                icon: Icon(LucideIcons.x, size: 20, color: palette.ink),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final appearanceStore = appearance;
    final desktopLyrics = this.desktopLyrics;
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
              key: const ValueKey('music-playback-settings-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: AnimatedBuilder(
                  animation: player,
                  builder: (context, _) {
                    final settings = player.playbackSettings;
                    final volumePercent = (settings.volume * 100).round();
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(context, palette, l10n),
                        Divider(
                          height: 0.8,
                          thickness: 0.8,
                          color: palette.line,
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _sectionTitle(
                                  l10n.musicPlaybackModeSection,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    for (final mode in MusicPlaybackMode.values)
                                      _choiceChip(
                                        palette: palette,
                                        key: ValueKey(
                                          'music-mode-${mode.name}',
                                        ),
                                        label: musicPlaybackModeLabel(
                                          l10n,
                                          mode,
                                        ),
                                        selected: settings.mode == mode,
                                        avatar: Icon(
                                          musicPlaybackModeIcon(mode),
                                          size: 16,
                                          color: settings.mode == mode
                                              ? palette.onAccent
                                              : palette.ink,
                                        ),
                                        onTap: () => _apply(
                                          settings.copyWith(mode: mode),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                _playbackRateSection(
                                  context,
                                  palette,
                                  l10n,
                                  settings.playbackRate,
                                ),
                                const SizedBox(height: 12),
                                SwitchListTile(
                                  key: const ValueKey('music-song-fade-toggle'),
                                  contentPadding: EdgeInsets.zero,
                                  value: settings.songFadeEnabled,
                                  // 与均衡器开关一致：墨水屏开=黑轨白滑块，
                                  // 关=白轨黑描边黑滑块；普通主题用强调色高对比。
                                  activeThumbColor: palette.onAccent,
                                  activeTrackColor: palette.accentFill,
                                  inactiveThumbColor: palette.eink
                                      ? palette.ink
                                      : palette.surface,
                                  inactiveTrackColor: palette.eink
                                      ? palette.surface
                                      : palette.line,
                                  trackOutlineColor:
                                      WidgetStatePropertyAll<Color>(
                                        palette.line,
                                      ),
                                  onChanged: (value) => _apply(
                                    settings.copyWith(songFadeEnabled: value),
                                  ),
                                  title: Text(
                                    l10n.musicSongFadeTitle,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.ink,
                                    ),
                                  ),
                                  subtitle: Text(
                                    l10n.musicSongFadeHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.3,
                                      color: palette.muted,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                SwitchListTile(
                                  key: const ValueKey(
                                    'music-volume-fade-toggle',
                                  ),
                                  contentPadding: EdgeInsets.zero,
                                  value: settings.volumeFadeEnabled,
                                  // 与均衡器开关一致：墨水屏开=黑轨白滑块，
                                  // 关=白轨黑描边黑滑块；普通主题用强调色高对比。
                                  activeThumbColor: palette.onAccent,
                                  activeTrackColor: palette.accentFill,
                                  inactiveThumbColor: palette.eink
                                      ? palette.ink
                                      : palette.surface,
                                  inactiveTrackColor: palette.eink
                                      ? palette.surface
                                      : palette.line,
                                  trackOutlineColor:
                                      WidgetStatePropertyAll<Color>(
                                        palette.line,
                                      ),
                                  onChanged: (value) => _apply(
                                    settings.copyWith(volumeFadeEnabled: value),
                                  ),
                                  title: Text(
                                    l10n.musicVolumeFadeTitle,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.ink,
                                    ),
                                  ),
                                  subtitle: Text(
                                    l10n.musicVolumeFadeHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.3,
                                      color: palette.muted,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Icon(
                                      settings.volume <= 0.001
                                          ? LucideIcons.volume_x
                                          : LucideIcons.volume_2,
                                      size: 18,
                                      color: palette.muted,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: _sectionTitle(
                                        l10n.musicVolumeLabel,
                                        palette,
                                        singleLine: true,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    ExcludeSemantics(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                        ),
                                        child: Text(
                                          '$volumePercent%',
                                          key: const ValueKey(
                                            'music-volume-value',
                                          ),
                                          maxLines: 1,
                                          softWrap: false,
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: palette.ink,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    trackHeight: 2,
                                    showValueIndicator:
                                        ShowValueIndicator.never,
                                  ),
                                  child: Slider(
                                    key: const ValueKey('music-volume-slider'),
                                    label: l10n.musicVolumeLabel,
                                    value: settings.volume,
                                    min: 0,
                                    max: 1,
                                    divisions: 20,
                                    activeColor: palette.accentFill,
                                    inactiveColor: palette.eink
                                        ? const Color(0xFFBDBDBD)
                                        : palette.line,
                                    thumbColor: palette.accentFill,
                                    overlayColor: WidgetStatePropertyAll<Color>(
                                      palette.accentFill.withValues(
                                        alpha: 0.16,
                                      ),
                                    ),
                                    semanticFormatterCallback: (value) =>
                                        '${(value * 100).round()}%',
                                    onChanged: (value) => _apply(
                                      settings.copyWith(volume: value),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                _sectionTitle(
                                  l10n.musicSleepTimerTitle,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                ValueListenableBuilder<MusicSleepTimerState>(
                                  valueListenable: player.sleepTimer,
                                  builder: (context, timer, _) =>
                                      _sleepTimerSection(
                                        context,
                                        palette,
                                        l10n,
                                        timer,
                                      ),
                                ),
                                if (appearanceStore != null) ...[
                                  const SizedBox(height: 16),
                                  if (desktopLyrics != null) ...[
                                    _DesktopLyricsModeSection(
                                      palette: palette,
                                      l10n: l10n,
                                      desktopLyrics: desktopLyrics,
                                    ),
                                    const SizedBox(height: 16),
                                  ],
                                  _sectionTitle(
                                    l10n.musicDesktopLyricsStyleTitle,
                                    palette,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    l10n.musicDesktopLyricsStyleHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: palette.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: OutlinedButton.icon(
                                      key: const ValueKey(
                                        'music-desktop-lyrics-settings-open',
                                      ),
                                      onPressed: () => unawaited(
                                        _openDesktopLyricsStyleSheet(context),
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: palette.ink,
                                        side: BorderSide(
                                          color: palette.eink
                                              ? Colors.black
                                              : palette.line,
                                        ),
                                      ),
                                      icon: const Icon(
                                        LucideIcons.captions,
                                        size: 18,
                                      ),
                                      label: Text(
                                        l10n.musicDesktopLyricsStyleOpen,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  ValueListenableBuilder<bool>(
                                    valueListenable: appearanceStore.vinylDisc,
                                    builder: (context, vinylEnabled, _) =>
                                        SwitchListTile(
                                          key: const ValueKey(
                                            'music-playback-settings-vinyl-toggle',
                                          ),
                                          contentPadding: EdgeInsets.zero,
                                          value: vinylEnabled,
                                          // 与其它开关一致：墨水屏开=黑轨白滑块，
                                          // 关=白轨黑描边黑滑块；普通主题用强调色。
                                          activeThumbColor: palette.onAccent,
                                          activeTrackColor: palette.accentFill,
                                          inactiveThumbColor: palette.eink
                                              ? palette.ink
                                              : palette.surface,
                                          inactiveTrackColor: palette.eink
                                              ? palette.surface
                                              : palette.line,
                                          trackOutlineColor:
                                              WidgetStatePropertyAll<Color>(
                                                palette.line,
                                              ),
                                          onChanged: (value) => unawaited(
                                            appearanceStore.setVinylDisc(value),
                                          ),
                                          title: Text(
                                            l10n.musicVinylDiscTitle,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: palette.ink,
                                            ),
                                          ),
                                          subtitle: Text(
                                            l10n.musicVinylDiscHint,
                                            style: TextStyle(
                                              fontSize: 12,
                                              height: 1.3,
                                              color: palette.muted,
                                            ),
                                          ),
                                        ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SleepTimerMinutesDialog extends StatefulWidget {
  const _SleepTimerMinutesDialog({required this.palette, required this.l10n});

  final HomePalette palette;
  final AppLocalizations l10n;

  @override
  State<_SleepTimerMinutesDialog> createState() =>
      _SleepTimerMinutesDialogState();
}

class _SleepTimerMinutesDialogState extends State<_SleepTimerMinutesDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_controller.text.trim());
    if (parsed == null ||
        parsed < kMusicSleepTimerMinMinutes ||
        parsed > kMusicSleepTimerMaxMinutes) {
      setState(() => _errorText = widget.l10n.musicSleepTimerInvalidRange);
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final palette = widget.palette;
    return AlertDialog(
      key: const ValueKey('music-sleep-timer-dialog'),
      backgroundColor: palette.surface,
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(l10n.musicSleepTimerDialogTitle),
      content: TextField(
        key: const ValueKey('music-sleep-timer-minutes-field'),
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        textInputAction: TextInputAction.done,
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: l10n.musicSleepTimerMinutesLabel,
          hintText: l10n.musicSleepTimerMinutesHint,
          errorText: _errorText,
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('music-sleep-timer-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey('music-sleep-timer-confirm'),
          onPressed: _submit,
          child: Text(l10n.actionConfirm),
        ),
      ],
    );
  }
}

class _PlaybackRateDialog extends StatefulWidget {
  const _PlaybackRateDialog({
    required this.palette,
    required this.l10n,
    required this.initialRate,
  });

  final HomePalette palette;
  final AppLocalizations l10n;
  final double initialRate;

  @override
  State<_PlaybackRateDialog> createState() => _PlaybackRateDialogState();
}

class _PlaybackRateDialogState extends State<_PlaybackRateDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final text = formatPlaybackRate(widget.initialRate);
    _controller = TextEditingController.fromValue(
      TextEditingValue(
        text: text,
        selection: TextSelection(baseOffset: 0, extentOffset: text.length),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    var text = _controller.text.trim();
    if (text.endsWith('.')) {
      text = text.substring(0, text.length - 1);
    }
    final parsed = double.tryParse(text);
    final validFormat = RegExp(r'^(\d+(\.\d{1,2})?|\.\d{1,2})$').hasMatch(text);
    if (!validFormat ||
        parsed == null ||
        !parsed.isFinite ||
        parsed < kMusicPlaybackRateMin ||
        parsed > kMusicPlaybackRateMax) {
      setState(() => _errorText = widget.l10n.musicPlaybackRateInvalidRange);
      return;
    }
    Navigator.of(context).pop(normalizeMusicPlaybackRate(parsed));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final palette = widget.palette;
    return AlertDialog(
      key: const ValueKey('music-playback-rate-dialog'),
      backgroundColor: palette.surface,
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(l10n.musicPlaybackRateDialogTitle),
      content: TextField(
        key: const ValueKey('music-playback-rate-field'),
        controller: _controller,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: <TextInputFormatter>[
          TextInputFormatter.withFunction((oldValue, newValue) {
            if (newValue.text.isEmpty ||
                RegExp(r'^\d*\.?\d*$').hasMatch(newValue.text)) {
              return newValue;
            }
            return oldValue;
          }),
        ],
        textInputAction: TextInputAction.done,
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: l10n.musicPlaybackRateLabel,
          helperText: l10n.musicPlaybackRateHint,
          helperMaxLines: 3,
          errorText: _errorText,
          errorMaxLines: 4,
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('music-playback-rate-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey('music-playback-rate-confirm'),
          onPressed: _submit,
          child: Text(l10n.actionConfirm),
        ),
      ],
    );
  }
}
