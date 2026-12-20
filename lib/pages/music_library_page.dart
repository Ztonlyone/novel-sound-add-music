import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/music_library_store.dart';
import '../services/music_player.dart';
import '../widgets/home/home_design.dart';

const _audioTypeGroup = XTypeGroup(
  label: '音频',
  extensions: [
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
  ],
  mimeTypes: ['audio/*'],
  uniformTypeIdentifiers: ['public.audio'],
);

class MusicLibraryPage extends StatefulWidget {
  const MusicLibraryPage({super.key});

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
        _loadError = '音乐库不可用：$error';
      });
    }
  }

  Future<void> _import() async {
    if (_importing) return;
    final List<XFile> files;
    try {
      files = await openFiles(
        acceptedTypeGroups: const [_audioTypeGroup],
        confirmButtonText: '导入',
      );
    } catch (_) {
      _showMessage('无法打开文件选择器');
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
            ? '没有新增音频'
            : '已导入 ${result.imported} 首'
                  '${result.skipped > 0 ? '，跳过 ${result.skipped} 个' : ''}',
      );
    } catch (error) {
      if (mounted) _showMessage('导入失败：$error');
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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除歌曲'),
        content: Text('从曲库移除「${track.title}」并删除已导入的文件？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: palette.accentFill),
            child: const Text('删除'),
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
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        title: const Text('本地音乐'),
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
              tooltip: '导入音频',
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
          Expanded(child: _buildBody(palette)),
          if (_player.current != null)
            _MusicPlayerBar(player: _player, palette: palette),
        ],
      ),
    );
  }

  Widget _buildBody(HomePalette palette) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) {
      return _MusicNotice(
        icon: LucideIcons.triangle_alert,
        message: _loadError!,
        actionLabel: '重试',
        onAction: _reload,
        palette: palette,
      );
    }
    if (_tracks.isEmpty) {
      return _MusicNotice(
        icon: LucideIcons.audio_lines,
        message: '曲库还是空的。导入本地音频文件后，就能在这里播放。',
        actionLabel: '导入音频',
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
                Icon(
                  active && _player.playing
                      ? LucideIcons.audio_lines
                      : LucideIcons.headphones,
                  size: 20,
                  color: active ? palette.accentFill : palette.muted,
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
                          fontWeight: active ? FontWeight.w600 : FontWeight.w400,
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
                  tooltip: '删除',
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
                          track.subtitle.isEmpty ? '本地音乐' : track.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('music-previous'),
                    tooltip: '上一首',
                    onPressed: player.hasPrevious ? player.previous : null,
                    icon: const Icon(LucideIcons.skip_back, size: 20),
                  ),
                  IconButton(
                    key: const ValueKey('music-play-toggle'),
                    tooltip: player.playing ? '暂停' : '播放',
                    onPressed: player.toggle,
                    icon: Icon(
                      player.playing ? LucideIcons.pause : LucideIcons.play,
                      size: 24,
                      color: palette.accentFill,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('music-next'),
                    tooltip: '下一首',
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
