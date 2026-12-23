import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_playback_settings.dart';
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
                                      ChoiceChip(
                                        key: ValueKey(
                                          'music-mode-${mode.name}',
                                        ),
                                        avatar: Icon(
                                          musicPlaybackModeIcon(mode),
                                          size: 16,
                                          color: settings.mode == mode
                                              ? palette.onAccent
                                              : palette.ink,
                                        ),
                                        label: Text(
                                          musicPlaybackModeLabel(l10n, mode),
                                        ),
                                        selected: settings.mode == mode,
                                        showCheckmark: false,
                                        onSelected: (_) => _apply(
                                          settings.copyWith(mode: mode),
                                        ),
                                        labelStyle: TextStyle(
                                          fontSize: 13,
                                          fontWeight: settings.mode == mode
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: settings.mode == mode
                                              ? palette.onAccent
                                              : palette.ink,
                                        ),
                                        selectedColor: palette.accentFill,
                                        backgroundColor: palette.surface,
                                        disabledColor: palette.surface,
                                        surfaceTintColor: Colors.transparent,
                                        shadowColor: Colors.transparent,
                                        side: BorderSide(
                                          color: settings.mode == mode
                                              ? palette.accentFill
                                              : palette.line,
                                          width: 0.8,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            18,
                                          ),
                                        ),
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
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
