import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/desktop_platform.dart';
import '../services/music_library_store.dart';
import '../services/music_player.dart';
import '../widgets/home/home_design.dart';
import '../widgets/tablet_layout.dart';
import '../widgets/wenku/src/dock_layout.dart';

const List<String> _audioExtensions = <String>[
  'mp3',
  'flac',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'wav',
  'aiff',
  'aif',
  'ape',
  'wma',
  'mp4',
  'm4b',
];

class MusicLibraryPage extends StatefulWidget {
  const MusicLibraryPage({super.key, this.embeddedInShell = false});

  /// 作为根壳层底部导航 tab 内嵌时，为浮动 dock 预留底部间距并隐藏返回按钮。
  final bool embeddedInShell;

  @override
  State<MusicLibraryPage> createState() => _MusicLibraryPageState();
}

class _MusicLibraryPageState extends State<MusicLibraryPage> {
  final MusicLibraryStore _store = MusicLibraryStore.instance;
  final MusicPlayer _player = MusicPlayer.instance;

  List<MusicTrack> _tracks = const <MusicTrack>[];
  bool _loading = true;
  bool _importing = false;
  double _importProgress = 0;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    _player.addListener(_onPlayerChanged);
    unawaited(_player.restore());
    _reload();
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    _player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _reload() async {
    try {
      await _store.warmUp();
      if (!mounted) return;
      setState(() {
        _tracks = _store.tracks();
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = '$error';
      });
    }
  }

  Future<void> _import() async {
    if (_importing) return;
    final l10n = AppLocalizations.of(context);
    final List<XFile> files;
    try {
      files = await openFiles(
        acceptedTypeGroups: [
          XTypeGroup(
            label: l10n.musicLibraryAudioTypeLabel,
            extensions: _audioExtensions,
            mimeTypes: const ['audio/*'],
            uniformTypeIdentifiers: const ['public.audio'],
          ),
        ],
        confirmButtonText: l10n.musicLibraryImportConfirm,
      );
    } catch (_) {
      if (!mounted) return;
      _showMessage(l10n.musicLibraryPickerFailed);
      return;
    }
    if (files.isEmpty || !mounted) return;
    setState(() {
      _importing = true;
      _importProgress = 0;
    });
    try {
      final result = await _store.importSources(
        [
          for (final file in files)
            MusicImportSource(path: file.path, name: file.name),
        ],
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() => _importProgress = total == 0 ? 0 : done / total);
        },
      );
      if (!mounted) return;
      _showMessage(
        result.imported == 0
            ? l10n.musicLibraryImportNone
            : '${l10n.musicLibraryImported(result.imported)}'
                  '${result.skipped > 0 ? l10n.musicLibraryImportSkipped(result.skipped) : ''}',
      );
    } catch (error) {
      if (mounted) _showMessage(l10n.musicLibraryImportFailed('$error'));
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = 0;
        });
      }
    }
  }

  Future<void> _play(MusicTrack track) async {
    final index = _tracks.indexWhere((item) => item.id == track.id);
    if (index < 0) return;
    await _player.playQueue(_tracks, index);
  }

  Future<void> _delete(MusicTrack track) async {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.musicLibraryDeleteTitle),
        content: Text(l10n.musicLibraryDeleteConfirmBody(track.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: palette.accentFill),
            child: Text(l10n.actionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _player.stopIfTrack(track.id);
    await _store.remove(track);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final embedded =
        widget.embeddedInShell &&
        !isWindowsDesktop &&
        !TabletLayout.activeOf(context);
    final bottomClearance = embedded
        ? DockLayout.scrollPaddingOf(context) - 24.0
        : 0.0;
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        automaticallyImplyLeading: !embedded,
        title: Text(l10n.settingsMusicTitle),
        actions: [
          if (_importing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 18),
              child: Center(
                child: SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            IconButton(
              key: const ValueKey('music-import'),
              tooltip: l10n.musicLibraryImportLabel,
              onPressed: _import,
              icon: const Icon(LucideIcons.plus),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_importing)
            LinearProgressIndicator(
              value: _importProgress == 0 ? null : _importProgress,
            ),
          Expanded(child: _buildBody(palette, l10n)),
          if (_player.current != null)
            _MusicPlayerBar(player: _player, palette: palette),
          if (bottomClearance > 0) SizedBox(height: bottomClearance),
        ],
      ),
    );
  }

  Widget _buildBody(HomePalette palette, AppLocalizations l10n) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) {
      return _MusicNotice(
        icon: LucideIcons.triangle_alert,
        message: l10n.musicLibraryUnavailable(_loadError!),
        actionLabel: l10n.musicLibraryRetry,
        onAction: _reload,
        palette: palette,
      );
    }
    if (_tracks.isEmpty) {
      return _MusicNotice(
        icon: LucideIcons.audio_lines,
        message: l10n.musicLibraryEmptyNotice,
        actionLabel: l10n.musicLibraryImportLabel,
        onAction: _import,
        palette: palette,
      );
    }
    final currentId = _player.current?.id;
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _tracks.length,
      separatorBuilder: (_, _) => Divider(
        height: 0.8,
        thickness: 0.8,
        indent: 16,
        endIndent: 16,
        color: palette.line,
      ),
      itemBuilder: (context, index) {
        final track = _tracks[index];
        final active = track.id == currentId;
        return InkWell(
          key: ValueKey('music-track-${track.id}'),
          onTap: () => _play(track),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                _TrackLeading(
                  coverPath: track.coverPath,
                  active: active,
                  playing: _player.playing,
                  palette: palette,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.3,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: active ? palette.accentFill : palette.ink,
                        ),
                      ),
                      if (track.subtitle.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            track.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (track.durationMs > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      _formatMs(track.durationMs),
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ),
                IconButton(
                  key: ValueKey('music-delete-${track.id}'),
                  tooltip: l10n.actionDelete,
                  onPressed: () => _delete(track),
                  icon: Icon(LucideIcons.trash, size: 18, color: palette.muted),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MusicPlayerBar extends StatelessWidget {
  const _MusicPlayerBar({required this.player, required this.palette});

  final MusicPlayer player;
  final HomePalette palette;

  @override
  Widget build(BuildContext context) {
    final track = player.current;
    if (track == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final duration = player.duration;
    final total = duration.inMilliseconds;
    final progress = total <= 0
        ? 0.0
        : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.line, width: 0.8)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (track.coverPath.isNotEmpty) ...[
                    _CoverThumb(
                      coverPath: track.coverPath,
                      size: 40,
                      cacheWidth: 88,
                      fallback: Icon(
                        LucideIcons.audio_lines,
                        size: 18,
                        color: palette.muted,
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                        Text(
                          track.subtitle.isEmpty
                              ? l10n.settingsMusicTitle
                              : track.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('music-previous'),
                    tooltip: l10n.musicLibraryPrevious,
                    onPressed: player.hasPrevious ? player.previous : null,
                    icon: const Icon(LucideIcons.skip_back, size: 20),
                  ),
                  IconButton(
                    key: const ValueKey('music-play-toggle'),
                    tooltip: player.playing
                        ? l10n.musicLibraryPause
                        : l10n.musicLibraryPlay,
                    onPressed: player.toggle,
                    icon: Icon(
                      player.playing ? LucideIcons.pause : LucideIcons.play,
                      size: 24,
                      color: palette.accentFill,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('music-next'),
                    tooltip: l10n.musicLibraryNext,
                    onPressed: player.hasNext ? player.next : null,
                    icon: const Icon(LucideIcons.skip_forward, size: 20),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                ),
                child: Slider(
                  value: progress,
                  onChanged: total <= 0
                      ? null
                      : (value) => player.seek(duration * value),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _formatMs(player.position.inMilliseconds),
                    style: TextStyle(fontSize: 11.5, color: palette.muted),
                  ),
                  Text(
                    _formatMs(total),
                    style: TextStyle(fontSize: 11.5, color: palette.muted),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackLeading extends StatelessWidget {
  const _TrackLeading({
    required this.coverPath,
    required this.active,
    required this.playing,
    required this.palette,
  });

  final String coverPath;
  final bool active;
  final bool playing;
  final HomePalette palette;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      active && playing ? LucideIcons.audio_lines : LucideIcons.headphones,
      size: 20,
      color: active ? palette.accentFill : palette.muted,
    );
    if (coverPath.isEmpty) return icon;
    return _CoverThumb(
      coverPath: coverPath,
      size: 44,
      cacheWidth: 96,
      fallback: icon,
    );
  }
}

/// 曲目封面缩略图；文件缺失或损坏时由 [errorBuilder] 回退到 [fallback]，
/// 不在构建期同步检查文件存在性。
class _CoverThumb extends StatelessWidget {
  const _CoverThumb({
    required this.coverPath,
    required this.size,
    required this.cacheWidth,
    required this.fallback,
  });

  final String coverPath;
  final double size;
  final int cacheWidth;
  final Widget fallback;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: SizedBox(
      width: size,
      height: size,
      child: Image.file(
        File(coverPath),
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Center(child: fallback),
      ),
    ),
  );
}

class _MusicNotice extends StatelessWidget {
  const _MusicNotice({
    required this.icon,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    required this.palette,
  });

  final IconData icon;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final HomePalette palette;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: palette.muted),
          const SizedBox(height: 14),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.5, color: palette.muted),
          ),
          const SizedBox(height: 18),
          FilledButton(onPressed: onAction, child: Text(actionLabel)),
        ],
      ),
    ),
  );
}

String _formatMs(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
