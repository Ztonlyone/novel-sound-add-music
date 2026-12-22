import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_library_store.dart';
import '../services/music_lyrics.dart';
import '../services/music_lyrics_store.dart';
import '../services/music_picker.dart';
import '../services/music_player.dart';
import '../widgets/home/home_design.dart';

/// 本地音乐歌词面板：显示当前曲目的同步 / 纯文本歌词，支持导入 `.lrc` 文件。
///
/// 内容组件（不自带 `Scaffold`），由 [MusicLibraryPage] 的播放条入口以
/// `showModalBottomSheet` 弹出；也可直接嵌入/挂载在页面中。
class MusicLyricsSheet extends StatefulWidget {
  const MusicLyricsSheet({
    super.key,
    required this.player,
    required this.store,
    required this.lyricsStore,
    this.picker,
  });

  /// 播放器：监听位置 / 当前曲目变化，点击歌词行时调用 [MusicPlayer.seek]。
  final MusicPlayer player;

  /// 曲库：读取当前最新曲目与导入候选列表。
  final MusicLibraryStore store;

  /// 歌词加载 / 写入门面。
  final MusicLyricsStore lyricsStore;

  /// 歌词文件选择器；为空时回退到平台实现。
  final MusicPicker? picker;

  @override
  State<MusicLyricsSheet> createState() => _MusicLyricsSheetState();
}

class _MusicLyricsSheetState extends State<MusicLyricsSheet> {
  late MusicPicker _picker;
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  LrcDocument? _document;
  bool _loading = true;
  bool _importing = false;
  String? _feedbackMessage;
  Timer? _feedbackTimer;
  int _activeLine = -1;
  int? _lastScrolledIndex;
  String? _loadedTrackId;
  String _loadedLyricsPath = '';
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _picker = widget.picker ?? MusicPicker.forPlatform();
    widget.player.addListener(_onPlayerChanged);
    widget.lyricsStore.changes.addListener(_onLyricsStoreChanged);
    unawaited(_loadLyrics());
  }

  @override
  void didUpdateWidget(covariant MusicLyricsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.picker, widget.picker)) {
      _picker = widget.picker ?? MusicPicker.forPlatform();
    }
    if (!identical(oldWidget.player, widget.player)) {
      oldWidget.player.removeListener(_onPlayerChanged);
      widget.player.addListener(_onPlayerChanged);
    }
    if (!identical(oldWidget.lyricsStore, widget.lyricsStore)) {
      oldWidget.lyricsStore.changes.removeListener(_onLyricsStoreChanged);
      widget.lyricsStore.changes.addListener(_onLyricsStoreChanged);
    }
    if (!identical(oldWidget.player, widget.player) ||
        !identical(oldWidget.store, widget.store) ||
        !identical(oldWidget.lyricsStore, widget.lyricsStore) ||
        widget.player.current?.id != _loadedTrackId) {
      unawaited(_loadLyrics());
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    widget.player.removeListener(_onPlayerChanged);
    widget.lyricsStore.changes.removeListener(_onLyricsStoreChanged);
    _scrollController.dispose();
    super.dispose();
  }

  MusicTrack? _latestCurrentTrack() {
    final current = widget.player.current;
    if (current == null) return null;
    return widget.store.trackById(current.id) ?? current;
  }

  Future<void> _loadLyrics() async {
    final generation = ++_loadGeneration;
    final current = widget.player.current;
    final track = _latestCurrentTrack();
    _loadedTrackId = current?.id;
    _loadedLyricsPath = track?.lyricsPath ?? '';
    _lineKeys.clear();
    _lastScrolledIndex = null;
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    final hadFeedback = _feedbackMessage != null;
    _feedbackMessage = null;
    final wasLoading = _loading;
    _loading = true;
    _document = null;
    _activeLine = -1;
    if ((!wasLoading || hadFeedback) && mounted) {
      setState(() {});
    }
    LrcDocument? document;
    if (track != null) {
      try {
        document = await widget.lyricsStore.load(track);
      } catch (_) {
        document = null;
      }
    }
    if (!mounted || generation != _loadGeneration) return;
    final activeIndex = document == null
        ? -1
        : document.lineIndexAt(widget.player.position);
    setState(() {
      _document = document;
      _loading = false;
      _activeLine = activeIndex;
    });
    _scheduleScroll(index: activeIndex, force: true, reset: true);
  }

  void _onLyricsStoreChanged() {
    if (!mounted) return;
    final track = _latestCurrentTrack();
    if (track == null) return;
    if (track.lyricsPath != _loadedLyricsPath) {
      unawaited(_loadLyrics());
    }
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    final currentId = widget.player.current?.id;
    if (currentId != _loadedTrackId) {
      unawaited(_loadLyrics());
      // 即使上一次加载仍在进行，也要刷新标题与加载态以反映新曲目。
      if (mounted) setState(() {});
      return;
    }
    final document = _document;
    final index = document == null
        ? -1
        : document.lineIndexAt(widget.player.position);
    if (index != _activeLine) {
      setState(() => _activeLine = index);
      _scheduleScroll(index: index);
    }
  }

  bool _reduceMotion(BuildContext context) =>
      HomePalette.of(context).eink || MediaQuery.disableAnimationsOf(context);

  void _scheduleScroll({
    required int index,
    bool force = false,
    bool reset = false,
  }) {
    if (!mounted) return;
    if (!force && index == _lastScrolledIndex) return;
    _lastScrolledIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (reset && _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      if (index < 0) return;
      final lineContext = _lineKeys[index]?.currentContext;
      if (lineContext == null) return;
      Scrollable.ensureVisible(
        lineContext,
        alignment: 0.5,
        duration: _reduceMotion(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Key _lineAnchorKey(int index) =>
      _lineKeys.putIfAbsent(index, () => GlobalKey());

  void _seekTo(LrcLine line) {
    if (line.isBlank) return;
    if (line.timestamp < Duration.zero) return;
    unawaited(widget.player.seek(line.timestamp));
  }

  /// 面板内联反馈：modal bottom sheet 会遮挡底层 ScaffoldMessenger 的
  /// SnackBar，因此在面板子树内显示一条可见反馈，约 4 秒后自动清除。
  void _showMessage(String message) {
    if (!mounted) return;
    _feedbackTimer?.cancel();
    setState(() => _feedbackMessage = message);
    _feedbackTimer = Timer(const Duration(seconds: 4), () {
      _feedbackTimer = null;
      if (!mounted || _feedbackMessage != message) return;
      setState(() => _feedbackMessage = null);
    });
  }

  String _errorText(Object error) {
    if (error is PlatformException) {
      final message = (error.message ?? '').trim();
      return message.isNotEmpty ? message : error.code;
    }
    return '$error';
  }

  Future<MusicTrack?> _pickTrack(
    List<MusicTrack> options,
    AppLocalizations l10n,
  ) {
    final palette = HomePalette.of(context);
    return showDialog<MusicTrack>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: palette.surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Text(l10n.musicLyricsPickTrack),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: options.length,
              itemBuilder: (context, index) {
                final track = options[index];
                final subtitle = track.subtitle;
                return ListTile(
                  key: ValueKey('music-lyrics-pick-${track.id}'),
                  title: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: subtitle.isEmpty
                      ? null
                      : Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  onTap: () => Navigator.pop(dialogContext, track),
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.actionCancel),
          ),
        ],
      ),
    );
  }

  Future<void> _importLyrics() async {
    if (_importing) return;
    final l10n = AppLocalizations.of(context);
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    setState(() {
      _importing = true;
      _feedbackMessage = null;
    });
    try {
      MusicLyricsPick? pick;
      try {
        pick = await _picker.pickLyrics(chooserTitle: l10n.musicLyricsImport);
      } on PlatformException catch (error) {
        if (!mounted) return;
        final message = error.code == 'LYRICS_TOO_LARGE'
            ? l10n.musicLyricsTooLarge
            : _errorText(error);
        _showMessage(l10n.musicLyricsImportFailed(message));
        return;
      } on MissingPluginException {
        if (!mounted) return;
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLibraryPickerFailed),
        );
        return;
      } catch (error) {
        if (!mounted) return;
        _showMessage(l10n.musicLyricsImportFailed(_errorText(error)));
        return;
      }
      if (!mounted || pick == null) return;

      final document = LrcParser.parseBytes(pick.bytes);
      if (document.isEmpty) {
        _showMessage(l10n.musicLyricsImportFailed(l10n.musicLyricsEmpty));
        return;
      }
      final decodedText = LrcParser.decodeBytes(pick.bytes);
      if (utf8.encode(decodedText).length > LrcParser.maxFileBytes) {
        _showMessage(l10n.musicLyricsImportFailed(l10n.musicLyricsTooLarge));
        return;
      }

      final tracks = widget.store.tracks();
      if (tracks.isEmpty) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsLibraryEmpty),
        );
        return;
      }

      MusicTrack? target;
      final candidates = matchLyricsTracks(pick.name, tracks);
      if (candidates.length == 1) {
        target = candidates.first;
      } else {
        final options = candidates.isEmpty ? tracks : candidates;
        target = await _pickTrack(options, l10n);
        if (!mounted || target == null) return;
      }
      if (widget.store.trackById(target.id) == null) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsTrackMissing),
        );
        return;
      }

      MusicTrack? updated;
      try {
        updated = await widget.lyricsStore.attachBytes(target, pick.bytes);
      } catch (error) {
        if (!mounted) return;
        final message =
            error is PlatformException && error.code == 'LYRICS_TOO_LARGE'
            ? l10n.musicLyricsTooLarge
            : _errorText(error);
        _showMessage(l10n.musicLyricsImportFailed(message));
        return;
      }
      if (!mounted) return;
      if (updated == null) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsTrackMissing),
        );
        return;
      }
      if (target.id == widget.player.current?.id) {
        await _loadLyrics();
      }
      if (!mounted) return;
      _showMessage(l10n.musicLyricsImported);
    } finally {
      if (mounted) {
        setState(() => _importing = false);
      } else {
        _importing = false;
      }
    }
  }

  Widget _buildHeader(
    HomePalette palette,
    AppLocalizations l10n,
    MusicTrack? track,
  ) {
    final subtitle = track?.subtitle ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: const ValueKey('music-lyrics-handle'),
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
                  label: l10n.musicLyricsTitle,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ExcludeSemantics(
                        child: Text(
                          l10n.musicLyricsTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: palette.muted,
                          ),
                        ),
                      ),
                      if (track != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: palette.ink,
                            ),
                          ),
                        ),
                      if (subtitle.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('music-lyrics-close'),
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

  Widget _buildFeedback(HomePalette palette, String message) {
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('music-lyrics-feedback'),
        width: double.infinity,
        color: palette.soft,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Text(
          message,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, height: 1.35, color: palette.ink),
        ),
      ),
    );
  }

  Widget _buildLoading(HomePalette palette, AppLocalizations l10n) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Center(
        child: Text(
          l10n.musicLyricsLoading,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: palette.muted),
        ),
      ),
    );
  }

  Widget _buildEmpty(HomePalette palette, AppLocalizations l10n) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 36),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.audio_lines, size: 30, color: palette.muted),
            const SizedBox(height: 10),
            Text(
              l10n.musicLyricsEmpty,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.4, color: palette.muted),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              key: const ValueKey('music-lyrics-import'),
              onPressed: _importing ? null : _importLyrics,
              icon: const Icon(LucideIcons.upload, size: 18),
              label: Text(l10n.musicLyricsImport),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLine(
    int index,
    LrcLine line, {
    required bool synced,
    required bool active,
    required HomePalette palette,
  }) {
    final lineKey = ValueKey('music-lyrics-line-$index');
    if (line.isBlank) {
      return KeyedSubtree(
        key: _lineAnchorKey(index),
        child: Padding(
          key: lineKey,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            '',
            style: TextStyle(fontSize: 12, height: 1.2, color: palette.muted),
          ),
        ),
      );
    }
    if (!synced) {
      return Padding(
        key: lineKey,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Text(
          line.text,
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w400,
            color: palette.ink,
            height: 1.4,
          ),
        ),
      );
    }
    return KeyedSubtree(
      key: _lineAnchorKey(index),
      child: Semantics(
        container: true,
        selected: active,
        button: true,
        label: line.text,
        excludeSemantics: true,
        onTap: () => _seekTo(line),
        child: InkWell(
          key: lineKey,
          borderRadius: BorderRadius.circular(8),
          onTap: () => _seekTo(line),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Text(
              line.text,
              style: TextStyle(
                fontSize: active ? 18 : 14.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? palette.ink : palette.muted,
                height: 1.4,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(HomePalette palette, AppLocalizations l10n) {
    if (_loading) return _buildLoading(palette, l10n);
    final document = _document;
    if (document == null || document.isEmpty) {
      return _buildEmpty(palette, l10n);
    }
    final synced = document.synced;
    final activeIndex = synced ? _activeLine : -1;
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < document.lines.length; i++)
            _buildLine(
              i,
              document.lines[i],
              synced: synced,
              active: i == activeIndex,
              palette: palette,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final track = widget.player.current;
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
              key: const ValueKey('music-lyrics-sheet'),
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
                    _buildHeader(palette, l10n, track),
                    if (_feedbackMessage != null)
                      _buildFeedback(palette, _feedbackMessage!),
                    Divider(height: 0.8, thickness: 0.8, color: palette.line),
                    Flexible(child: _buildBody(palette, l10n)),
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
