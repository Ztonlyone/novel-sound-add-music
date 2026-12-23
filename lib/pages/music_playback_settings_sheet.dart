import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_playback_settings.dart';
import '../services/music_sleep_timer.dart';
import '../services/music_player.dart';
import '../widgets/home/home_design.dart';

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

/// 播放设置底部面板：播放模式、歌曲渐入渐出、音量渐入渐出与应用内音量。
class MusicPlaybackSettingsSheet extends StatelessWidget {
  const MusicPlaybackSettingsSheet({super.key, required this.player});

  final MusicPlayer player;

  Widget _choiceChip({
    required HomePalette palette,
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Widget? avatar,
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
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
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

  void _apply(MusicPlaybackSettings next) {
    if (next == player.playbackSettings) return;
    unawaited(player.updatePlaybackSettings(next));
  }

  Widget _sectionTitle(String text, HomePalette palette) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.ink,
    ),
  );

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
                                    _sectionTitle(
                                      l10n.musicVolumeLabel,
                                      palette,
                                    ),
                                    const Spacer(),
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
