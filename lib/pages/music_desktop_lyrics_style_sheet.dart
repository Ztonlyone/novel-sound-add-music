import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_appearance.dart';
import '../widgets/home/home_design.dart';

/// 桌面歌词独立样式底部面板。
///
/// 修改即时写入 [MusicAppearanceStore.desktopLyricsStyle] 并尽力持久化，
/// 不影响全屏歌词样式 [MusicAppearanceStore.lyricsStyle]。
/// 支持字号、基础/高亮/渐变结束颜色、卡拉OK逐字填充开关、行数、位置与
/// 恢复默认；窄屏与大字号下内容可滚动、不溢出。
class MusicDesktopLyricsStyleSheet extends StatelessWidget {
  const MusicDesktopLyricsStyleSheet({super.key, required this.appearance});

  final MusicAppearanceStore appearance;

  void _apply(MusicDesktopLyricsStyle next) {
    if (appearance.desktopLyricsStyle.value == next) return;
    unawaited(appearance.setDesktopLyricsStyle(next));
  }

  Widget _sectionTitle(String text, HomePalette palette) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.ink,
    ),
  );

  Widget _hint(String text, HomePalette palette) => Text(
    text,
    style: TextStyle(fontSize: 12, height: 1.35, color: palette.muted),
  );

  Widget _chip({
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
    );
  }

  Widget _colorStrip({
    required HomePalette palette,
    required AppLocalizations l10n,
    required MusicLyricColor selected,
    required String keyPrefix,
    required ValueChanged<MusicLyricColor> onSelect,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final color in MusicLyricColor.values)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: _DesktopColorSwatch(
                swatchKey: ValueKey('$keyPrefix-${color.name}'),
                dotColor: _desktopSwatchColor(color, palette),
                label: _desktopColorLabel(l10n, color),
                selected: selected == color,
                palette: palette,
                onTap: () => onSelect(color),
              ),
            ),
        ],
      ),
    );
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
                  label: l10n.musicDesktopLyricsStyleTitle,
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.musicDesktopLyricsStyleTitle,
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
                key: const ValueKey('music-desktop-lyrics-style-close'),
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
              key: const ValueKey('music-desktop-lyrics-style-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: ValueListenableBuilder<MusicDesktopLyricsStyle>(
                  valueListenable: appearance.desktopLyricsStyle,
                  builder: (context, style, _) {
                    final fontSize = normalizeMusicDesktopLyricsFontSize(
                      style.fontSize,
                    );
                    final lineCount = normalizeMusicDesktopLyricsLineCount(
                      style.lineCount,
                    );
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
                                Row(
                                  children: [
                                    Expanded(
                                      child: _sectionTitle(
                                        l10n.musicDesktopLyricsFontSize,
                                        palette,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    ExcludeSemantics(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                        ),
                                        child: Text(
                                          l10n.musicDesktopLyricsFontSizeValue(
                                            fontSize.round().toString(),
                                          ),
                                          key: const ValueKey(
                                            'music-desktop-lyrics-font-size-value',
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
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 7,
                                    ),
                                    showValueIndicator:
                                        ShowValueIndicator.never,
                                    activeTrackColor: palette.accentFill,
                                    inactiveTrackColor: palette.eink
                                        ? const Color(0xFFBDBDBD)
                                        : palette.line,
                                    thumbColor: palette.accentFill,
                                    overlayColor: palette.accentFill.withValues(
                                      alpha: 0.16,
                                    ),
                                  ),
                                  child: Slider(
                                    key: const ValueKey(
                                      'music-desktop-lyrics-font-size-slider',
                                    ),
                                    label: l10n.musicDesktopLyricsFontSize,
                                    value: fontSize,
                                    min: kMusicDesktopLyricsFontSizeMin,
                                    max: kMusicDesktopLyricsFontSizeMax,
                                    divisions: 28,
                                    semanticFormatterCallback: (value) =>
                                        l10n.musicDesktopLyricsFontSizeValue(
                                          value.round().toString(),
                                        ),
                                    onChanged: (value) =>
                                        _apply(style.copyWith(fontSize: value)),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                _sectionTitle(
                                  l10n.musicNowPlayingStyleBaseColor,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                _colorStrip(
                                  palette: palette,
                                  l10n: l10n,
                                  selected: style.baseColor,
                                  keyPrefix: 'music-desktop-lyrics-base',
                                  onSelect: (color) =>
                                      _apply(style.copyWith(baseColor: color)),
                                ),
                                const SizedBox(height: 16),
                                _sectionTitle(
                                  l10n.musicNowPlayingStyleHighlightColor,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                _colorStrip(
                                  palette: palette,
                                  l10n: l10n,
                                  selected: style.highlightColor,
                                  keyPrefix: 'music-desktop-lyrics-highlight',
                                  onSelect: (color) => _apply(
                                    style.copyWith(highlightColor: color),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                _sectionTitle(
                                  l10n.musicDesktopLyricsGradientEndColor,
                                  palette,
                                ),
                                const SizedBox(height: 4),
                                _hint(
                                  l10n.musicDesktopLyricsGradientHint,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                _colorStrip(
                                  palette: palette,
                                  l10n: l10n,
                                  selected: style.gradientEndColor,
                                  keyPrefix:
                                      'music-desktop-lyrics-gradient-end',
                                  onSelect: (color) => _apply(
                                    style.copyWith(gradientEndColor: color),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                SwitchListTile(
                                  key: const ValueKey(
                                    'music-desktop-lyrics-karaoke-toggle',
                                  ),
                                  contentPadding: EdgeInsets.zero,
                                  value: style.karaokeGradient,
                                  // 与播放设置开关一致：墨水屏开=黑轨白滑块，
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
                                    style.copyWith(karaokeGradient: value),
                                  ),
                                  title: Text(
                                    l10n.musicDesktopLyricsKaraoke,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.ink,
                                    ),
                                  ),
                                  subtitle: Text(
                                    l10n.musicDesktopLyricsKaraokeHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.3,
                                      color: palette.muted,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                _sectionTitle(
                                  l10n.musicDesktopLyricsLineCount,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    for (
                                      var count =
                                          kMusicDesktopLyricsLineCountMin;
                                      count <= kMusicDesktopLyricsLineCountMax;
                                      count++
                                    )
                                      _chip(
                                        palette: palette,
                                        key: ValueKey(
                                          'music-desktop-lyrics-lines-$count',
                                        ),
                                        label: l10n
                                            .musicDesktopLyricsLineCountValue(
                                              count,
                                            ),
                                        selected: lineCount == count,
                                        onTap: () => _apply(
                                          style.copyWith(lineCount: count),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                                _sectionTitle(
                                  l10n.musicDesktopLyricsPosition,
                                  palette,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    for (final position
                                        in MusicDesktopLyricsPosition.values)
                                      _chip(
                                        palette: palette,
                                        key: ValueKey(
                                          'music-desktop-lyrics-position-${position.name}',
                                        ),
                                        label: _positionLabel(l10n, position),
                                        selected: style.position == position,
                                        onTap: () => _apply(
                                          style.copyWith(position: position),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                _hint(
                                  l10n.musicDesktopLyricsPositionHint,
                                  palette,
                                ),
                                const SizedBox(height: 12),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    key: const ValueKey(
                                      'music-desktop-lyrics-reset',
                                    ),
                                    onPressed: () =>
                                        _apply(const MusicDesktopLyricsStyle()),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: palette.ink,
                                      side: BorderSide(
                                        color: palette.eink
                                            ? Colors.black
                                            : palette.line,
                                      ),
                                    ),
                                    icon: const Icon(
                                      LucideIcons.rotate_ccw,
                                      size: 18,
                                    ),
                                    label: Text(l10n.musicDesktopLyricsReset),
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

String _positionLabel(
  AppLocalizations l10n,
  MusicDesktopLyricsPosition position,
) {
  switch (position) {
    case MusicDesktopLyricsPosition.top:
      return l10n.musicDesktopLyricsPositionTop;
    case MusicDesktopLyricsPosition.center:
      return l10n.musicDesktopLyricsPositionCenter;
    case MusicDesktopLyricsPosition.bottom:
      return l10n.musicDesktopLyricsPositionBottom;
  }
}

Color _desktopSwatchColor(MusicLyricColor color, HomePalette palette) {
  switch (color) {
    case MusicLyricColor.auto:
      return palette.accentFill;
    case MusicLyricColor.white:
      return const Color(0xFFFFFFFF);
    case MusicLyricColor.pink:
      return const Color(0xFFFF8FB1);
    case MusicLyricColor.red:
      return const Color(0xFFFF6B6B);
    case MusicLyricColor.orange:
      return const Color(0xFFFFB067);
    case MusicLyricColor.yellow:
      return const Color(0xFFFFE36E);
    case MusicLyricColor.green:
      return const Color(0xFF7DE2A0);
    case MusicLyricColor.cyan:
      return const Color(0xFF62E0E6);
    case MusicLyricColor.blue:
      return const Color(0xFF7FB5FF);
    case MusicLyricColor.purple:
      return const Color(0xFFB99CFF);
  }
}

String _desktopColorLabel(AppLocalizations l10n, MusicLyricColor color) {
  switch (color) {
    case MusicLyricColor.auto:
      return l10n.musicNowPlayingColorAuto;
    case MusicLyricColor.white:
      return l10n.musicNowPlayingColorWhite;
    case MusicLyricColor.pink:
      return l10n.musicNowPlayingColorPink;
    case MusicLyricColor.red:
      return l10n.musicNowPlayingColorRed;
    case MusicLyricColor.orange:
      return l10n.musicNowPlayingColorOrange;
    case MusicLyricColor.yellow:
      return l10n.musicNowPlayingColorYellow;
    case MusicLyricColor.green:
      return l10n.musicNowPlayingColorGreen;
    case MusicLyricColor.cyan:
      return l10n.musicNowPlayingColorCyan;
    case MusicLyricColor.blue:
      return l10n.musicNowPlayingColorBlue;
    case MusicLyricColor.purple:
      return l10n.musicNowPlayingColorPurple;
  }
}

class _DesktopColorSwatch extends StatelessWidget {
  const _DesktopColorSwatch({
    required this.swatchKey,
    required this.dotColor,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final Key swatchKey;
  final Color dotColor;
  final String label;
  final bool selected;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: swatchKey,
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          // 视觉圆点保持 34dp，额外留白把触控热区扩到至少 48×48dp。
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? palette.ink : palette.line,
                    width: selected ? 2.5 : 1,
                  ),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: const BoxDecoration(
                            color: Colors.black38,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            LucideIcons.check,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: selected ? palette.ink : palette.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
