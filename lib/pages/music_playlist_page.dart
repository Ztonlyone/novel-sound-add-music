import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/music_library_store.dart';
import '../services/music_player.dart';
import '../services/music_search_sort.dart';
import '../widgets/home/home_design.dart';

/// 歌单 / 收藏详情：展示歌单内曲目，支持播放、排序、移除、添加与歌单管理。
class MusicPlaylistPage extends StatefulWidget {
  const MusicPlaylistPage({
    super.key,
    required this.playlistId,
    this.store,
    this.player,
    this.embeddedInShell = false,
  });

  final String playlistId;
  final MusicLibraryStore? store;
  final MusicPlayer? player;

  /// 由曲库页内嵌路由推送时传入；详情页始终保留返回箭头。
  final bool embeddedInShell;

  @override
  State<MusicPlaylistPage> createState() => _MusicPlaylistPageState();
}

class _MusicPlaylistPageState extends State<MusicPlaylistPage> {
  late MusicLibraryStore _store;
  late MusicPlayer _player;

  bool _loading = true;
  MusicPlaylist? _playlist;
  List<MusicTrack> _tracks = const <MusicTrack>[];
  Set<String> _missingIds = const <String>{};
  int _generation = 0;
  String? _lastCurrentId;
  bool _lastPlaying = false;
  late final TextEditingController _searchController;
  String _query = '';
  MusicSortMode _sortMode = MusicSortMode.playlistOrder;
  List<MusicTrack>? _visibleCache;

  bool get _isFavorites =>
      widget.playlistId == MusicLibraryStore.favoritesPlaylistId;

  /// 搜索是否有效（按规范化后的查询判断，纯空白/标点视为无搜索）。
  bool get _hasActiveSearch => normalizeMusicSearchText(_query).isNotEmpty;

  List<MusicTrack> get _visibleTracks =>
      _visibleCache ??= List<MusicTrack>.unmodifiable(
        sortMusicTracks(filterMusicTracks(_tracks, _query), _sortMode),
      );

  bool get _canReorder =>
      _sortMode == MusicSortMode.playlistOrder && !_hasActiveSearch;

  List<MusicTrack> get _playableTracks => [
    for (final track in _visibleTracks)
      if (!_missingIds.contains(track.id)) track,
  ];

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? MusicLibraryStore.instance;
    _player = widget.player ?? MusicPlayer.instance;
    _searchController = TextEditingController();
    _resetPlayerTracking();
    _store.changes.addListener(_onStoreChanged);
    _player.addListener(_onPlayerChanged);
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant MusicPlaylistPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextStore = widget.store ?? MusicLibraryStore.instance;
    final nextPlayer = widget.player ?? MusicPlayer.instance;
    final storeChanged = !identical(_store, nextStore);
    final playerChanged = !identical(_player, nextPlayer);
    final playlistChanged = widget.playlistId != oldWidget.playlistId;
    if (!storeChanged && !playerChanged && !playlistChanged) return;
    if (storeChanged) {
      _store.changes.removeListener(_onStoreChanged);
      _store = nextStore;
      _store.changes.addListener(_onStoreChanged);
    }
    if (playerChanged) {
      _player.removeListener(_onPlayerChanged);
      _player = nextPlayer;
      _player.addListener(_onPlayerChanged);
      _resetPlayerTracking();
    }
    if (playlistChanged) {
      _loading = true;
      _playlist = null;
      _tracks = const <MusicTrack>[];
      _missingIds = const <String>{};
      _query = '';
      _sortMode = MusicSortMode.playlistOrder;
      _visibleCache = null;
      _searchController.clear();
    }
    unawaited(_reload());
  }

  @override
  void dispose() {
    _store.changes.removeListener(_onStoreChanged);
    _player.removeListener(_onPlayerChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    unawaited(_reload());
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    final currentId = _player.current?.id;
    final playing = _player.playing;
    if (currentId == _lastCurrentId && playing == _lastPlaying) return;
    _lastCurrentId = currentId;
    _lastPlaying = playing;
    setState(() {});
  }

  void _resetPlayerTracking() {
    _lastCurrentId = _player.current?.id;
    _lastPlaying = _player.playing;
  }

  bool _fileExists(String path) {
    if (path.isEmpty) return false;
    try {
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    MusicPlaylist? playlist;
    final visible = <MusicTrack>[];
    final missing = <String>{};
    var failed = false;
    try {
      await _store.warmUp();
      if (!mounted || generation != _generation) return;
      playlist = _store.playlistById(widget.playlistId);
      if (playlist != null) {
        final byId = <String, MusicTrack>{
          for (final track in _store.tracks()) track.id: track,
        };
        for (final id in playlist.trackIds) {
          final track = byId[id];
          if (track == null) continue;
          visible.add(track);
          if (!_fileExists(track.filePath)) missing.add(track.id);
        }
      }
    } catch (_) {
      failed = true;
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _playlist = failed ? null : playlist;
      _tracks = failed ? const <MusicTrack>[] : visible;
      _missingIds = failed ? const <String>{} : missing;
      _visibleCache = null;
    });
  }

  Future<void> _playTrack(String trackId) async {
    final playable = _playableTracks;
    final index = playable.indexWhere((track) => track.id == trackId);
    if (index < 0) return;
    final l10n = AppLocalizations.of(context);
    try {
      await _player.playQueue(playable, index);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  Future<void> _playAll() async {
    final playable = _playableTracks;
    if (playable.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    try {
      await _player.playQueue(playable, 0);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  void _clearSearch() {
    if (_query.isEmpty && _searchController.text.isEmpty) return;
    _searchController.clear();
    setState(() {
      _query = '';
      _visibleCache = null;
    });
  }

  void _onSearchChanged(String value) {
    final composing = _searchController.value.composing;
    // 中文输入法组词中不立即过滤，待上屏/取消组词后的 onChanged 再更新。
    if (composing.isValid && !composing.isCollapsed) return;
    if (value == _query) return;
    setState(() {
      _query = value;
      _visibleCache = null;
    });
  }

  Future<void> _openSortSheet() async {
    final l10n = AppLocalizations.of(context);
    final palette = HomePalette.of(context);
    final playlistId = widget.playlistId;
    // 收起键盘，避免排序面板被输入法遮住。
    FocusScope.of(context).unfocus();
    final selected = await showModalBottomSheet<MusicSortMode>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierLabel: l10n.musicPlaylistSortTitle,
      routeSettings: const RouteSettings(name: 'music-playlist-sort-sheet'),
      builder: (_) =>
          _PlaylistSortSheet(selected: _sortMode, palette: palette, l10n: l10n),
    );
    if (selected == null || !mounted || widget.playlistId != playlistId) return;
    if (selected == _sortMode) return;
    setState(() {
      _sortMode = selected;
      _visibleCache = null;
    });
  }

  Future<void> _removeTrack(String trackId) async {
    final playlist = _playlist;
    if (playlist == null) return;
    final l10n = AppLocalizations.of(context);
    try {
      await _store.removeTrackFromPlaylist(playlist.id, trackId);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  Future<void> _onReorder(int oldVisible, int newVisible) async {
    final playlist = _playlist;
    if (playlist == null || !_canReorder) return;
    final l10n = AppLocalizations.of(context);
    final visibleIds = [for (final track in _visibleTracks) track.id];
    var fullOld = oldVisible;
    var fullNew = newVisible;
    if (playlist.trackIds.length != visibleIds.length) {
      // 歌单含已删除/缺失的曲目记录（ghost id）时，列表只显示可见曲目；
      // 先把可见索引映射回完整 trackIds 索引，再交给 store 重排。
      if (visibleIds.isEmpty) return;
      var target = newVisible;
      if (target > oldVisible) target -= 1;
      target = target.clamp(0, visibleIds.length - 1);
      if (target == oldVisible) return;
      final reordered = List<String>.of(visibleIds);
      final moved = reordered.removeAt(oldVisible);
      reordered.insert(target, moved);
      fullOld = playlist.trackIds.indexOf(visibleIds[oldVisible]);
      if (target > oldVisible) {
        fullNew = playlist.trackIds.indexOf(reordered[target - 1]) + 1;
      } else if (target + 1 >= reordered.length) {
        fullNew = playlist.trackIds.length;
      } else {
        fullNew = playlist.trackIds.indexOf(reordered[target + 1]);
      }
    }
    try {
      await _store.reorderPlaylist(playlist.id, fullOld, fullNew);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  Future<void> _rename() async {
    final playlist = _playlist;
    if (playlist == null || _isFavorites) return;
    final l10n = AppLocalizations.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _PlaylistNameDialog(
        title: l10n.musicPlaylistRename,
        initialName: playlist.name,
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      await _store.renamePlaylist(playlist.id, name);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  Future<void> _confirmDelete() async {
    final playlist = _playlist;
    if (playlist == null || _isFavorites) return;
    final l10n = AppLocalizations.of(context);
    final palette = HomePalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.musicPlaylistDeleteTitle),
        content: Text(l10n.musicPlaylistDeleteBody(playlist.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            key: const ValueKey('music-playlist-delete-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: palette.accentFill),
            child: Text(l10n.actionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _store.deletePlaylist(playlist.id);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
      return;
    }
    if (!mounted) return;
    Navigator.of(context).maybePop();
  }

  Future<void> _openAddTracks() async {
    final playlist = _playlist;
    if (playlist == null) return;
    final l10n = AppLocalizations.of(context);
    final List<MusicTrack> all;
    try {
      all = _store.tracks();
    } catch (error) {
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
      return;
    }
    if (all.isEmpty) {
      _showMessage(l10n.musicLibraryEmptyNotice);
      return;
    }
    final selected = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) =>
          _AddTracksSheet(tracks: all, existingIds: playlist.trackIds.toSet()),
    );
    if (selected == null || selected.isEmpty) return;
    try {
      final before =
          _store.playlistById(widget.playlistId)?.length ??
          _playlist?.length ??
          0;
      final updated = await _store.addTracksToPlaylist(playlist.id, selected);
      if (!mounted) return;
      final added = updated.length - before;
      _showMessage(
        added > 0
            ? l10n.musicPlaylistAdded(added)
            : l10n.musicPlaylistAlreadyAdded,
      );
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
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
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final playlist = _playlist;
    final title = _isFavorites
        ? l10n.musicPlaylistFavorites
        : playlist?.name ?? l10n.musicTabPlaylists;
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: palette.ink,
        iconTheme: IconThemeData(color: palette.ink),
        automaticallyImplyLeading: true,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: palette.ink,
          ),
        ),
        actions: [
          if (playlist != null) ...[
            IconButton(
              key: const ValueKey('music-playlist-add'),
              tooltip: l10n.musicPlaylistAddTracks,
              onPressed: _openAddTracks,
              icon: Icon(LucideIcons.plus, color: palette.ink),
            ),
            if (_playableTracks.isNotEmpty)
              IconButton(
                key: const ValueKey('music-playlist-play-all'),
                tooltip: l10n.musicPlaylistPlayAll,
                onPressed: _playAll,
                icon: Icon(LucideIcons.play, color: palette.ink),
              ),
            if (!_isFavorites)
              PopupMenuButton<String>(
                key: const ValueKey('music-playlist-menu'),
                icon: Icon(LucideIcons.ellipsis, color: palette.ink),
                onSelected: (value) {
                  if (value == 'rename') {
                    unawaited(_rename());
                  } else if (value == 'delete') {
                    unawaited(_confirmDelete());
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem<String>(
                    value: 'rename',
                    child: Text(l10n.musicPlaylistRename),
                  ),
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Text(l10n.musicPlaylistDeleteTitle),
                  ),
                ],
              ),
          ],
        ],
      ),
      body: _buildBody(palette, l10n, bottomInset),
    );
  }

  Widget _buildBody(
    HomePalette palette,
    AppLocalizations l10n,
    double bottomInset,
  ) {
    if (_loading) {
      return const SafeArea(
        top: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final playlist = _playlist;
    if (playlist == null) {
      return SafeArea(
        top: false,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              l10n.musicPlaylistNotFound,
              key: const ValueKey('music-playlist-not-found'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.5, color: palette.muted),
            ),
          ),
        ),
      );
    }
    if (_tracks.isEmpty) {
      return SafeArea(
        top: false,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.list_music, size: 40, color: palette.muted),
                const SizedBox(height: 14),
                Text(
                  l10n.musicPlaylistEmptyNotice,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: palette.muted,
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  key: const ValueKey('music-playlist-empty-add'),
                  onPressed: _openAddTracks,
                  child: Text(l10n.musicPlaylistAddTracks),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final visible = _visibleTracks;
    final summary = _filterSummary(l10n, visible.length);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSearchSortBar(palette, l10n),
            if (summary != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  summary,
                  key: const ValueKey('music-playlist-filter-summary'),
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
            Expanded(
              child: visible.isEmpty
                  ? _buildNoSearchResults(palette, l10n, bottomInset)
                  : _buildTrackList(visible, palette, l10n, bottomInset),
            ),
          ],
        ),
      ),
    );
  }

  String? _filterSummary(AppLocalizations l10n, int count) {
    final parts = <String>[];
    if (_hasActiveSearch) {
      parts.add(l10n.musicPlaylistSearchCount(count));
    }
    if (_sortMode != MusicSortMode.playlistOrder) {
      parts.add(l10n.musicPlaylistSortCurrent(_sortModeLabel(l10n, _sortMode)));
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _buildSearchSortBar(HomePalette palette, AppLocalizations l10n) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: palette.line, width: 0.8),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: l10n.musicPlaylistSearchHint,
              child: TextField(
                key: const ValueKey('music-playlist-search-field'),
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onChanged: _onSearchChanged,
                style: TextStyle(fontSize: 14, color: palette.ink),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l10n.musicPlaylistSearchHint,
                  hintStyle: TextStyle(fontSize: 13.5, color: palette.muted),
                  prefixIcon: Icon(
                    LucideIcons.search,
                    size: 18,
                    color: palette.muted,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 38,
                    minHeight: 38,
                  ),
                  suffixIcon: !_hasActiveSearch
                      ? null
                      : IconButton(
                          key: const ValueKey('music-playlist-search-clear'),
                          tooltip: l10n.musicPlaylistSearchClear,
                          onPressed: _clearSearch,
                          icon: Icon(
                            LucideIcons.x,
                            size: 18,
                            color: palette.muted,
                          ),
                        ),
                  filled: true,
                  fillColor: palette.surface,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  border: border,
                  enabledBorder: border,
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: palette.accentFill,
                      width: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('music-playlist-sort'),
            tooltip: l10n.musicPlaylistSortCurrent(
              _sortModeLabel(l10n, _sortMode),
            ),
            onPressed: _openSortSheet,
            icon: Icon(
              LucideIcons.arrow_up_down,
              size: 20,
              color: _sortMode == MusicSortMode.playlistOrder
                  ? palette.muted
                  : palette.accentFill,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoSearchResults(
    HomePalette palette,
    AppLocalizations l10n,
    double bottomInset,
  ) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(32, 24, 32, 24 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.search, size: 40, color: palette.muted),
            const SizedBox(height: 14),
            Text(
              l10n.musicPlaylistSearchEmpty,
              key: const ValueKey('music-playlist-search-empty'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.5, color: palette.muted),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.musicPlaylistSearchEmptyHint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: palette.muted,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              key: const ValueKey('music-playlist-search-empty-clear'),
              onPressed: _clearSearch,
              child: Text(l10n.musicPlaylistSearchClear),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrackList(
    List<MusicTrack> visible,
    HomePalette palette,
    AppLocalizations l10n,
    double bottomInset,
  ) {
    final currentId = _player.current?.id;
    final padding = EdgeInsets.fromLTRB(0, 4, 0, 24 + bottomInset);
    Widget buildItem(BuildContext context, int index) {
      final track = visible[index];
      final missing = _missingIds.contains(track.id);
      final active = !missing && track.id == currentId;
      return KeyedSubtree(
        key: ValueKey('music-playlist-track-${track.id}'),
        child: _PlaylistTrackTile(
          track: track,
          index: index,
          last: index == visible.length - 1,
          missing: missing,
          active: active,
          playing: _player.playing,
          palette: palette,
          l10n: l10n,
          canReorder: _canReorder,
          onTap: missing ? null : () => _playTrack(track.id),
          onRemove: () => _removeTrack(track.id),
        ),
      );
    }

    if (_canReorder) {
      return ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: padding,
        itemCount: visible.length,
        // 契约冻结要求沿用 onReorder 语义（store.reorderPlaylist 按
        // ReorderableListView.onReorder 的未调整 newIndex 处理）。
        // ignore: deprecated_member_use
        onReorder: _onReorder,
        itemBuilder: buildItem,
      );
    }
    return ListView.builder(
      padding: padding,
      itemCount: visible.length,
      itemBuilder: buildItem,
    );
  }
}

class _PlaylistTrackTile extends StatelessWidget {
  const _PlaylistTrackTile({
    required this.track,
    required this.index,
    required this.last,
    required this.missing,
    required this.active,
    required this.playing,
    required this.palette,
    required this.l10n,
    required this.canReorder,
    required this.onTap,
    required this.onRemove,
  });

  final MusicTrack track;
  final int index;
  final bool last;
  final bool missing;
  final bool active;
  final bool playing;
  final HomePalette palette;
  final AppLocalizations l10n;
  final bool canReorder;
  final VoidCallback? onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final actionColor = missing ? palette.ink : palette.muted;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          selected: active,
          button: true,
          enabled: !missing,
          child: Opacity(
            opacity: missing ? 0.8 : 1.0,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
                child: Row(
                  children: [
                    _TrackLeading(
                      coverPath: track.coverPath,
                      active: active,
                      playing: playing,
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
                          if (missing)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                l10n.musicPlaylistTrackUnavailable,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: actionColor,
                                ),
                              ),
                            )
                          else if (track.subtitle.isNotEmpty)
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
                      MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.5,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            _formatMs(track.durationMs),
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      key: ValueKey('music-playlist-remove-${track.id}'),
                      tooltip: l10n.musicPlaylistRemoveTrack,
                      onPressed: onRemove,
                      icon: Icon(LucideIcons.x, size: 18, color: actionColor),
                    ),
                    if (canReorder)
                      ReorderableDragStartListener(
                        index: index,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                          child: Icon(
                            LucideIcons.grip_vertical,
                            size: 20,
                            color: actionColor,
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!last)
          Divider(
            height: 0.8,
            thickness: 0.8,
            indent: 16,
            endIndent: 16,
            color: palette.line,
          ),
      ],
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

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({required this.title, required this.initialName});

  final String title;
  final String initialName;

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
    _controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canConfirm = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('music-playlist-rename-field'),
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(hintText: l10n.musicPlaylistNameHint),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey('music-playlist-rename-confirm'),
          onPressed: canConfirm ? _submit : null,
          child: Text(l10n.actionConfirm),
        ),
      ],
    );
  }
}

class _AddTracksSheet extends StatefulWidget {
  const _AddTracksSheet({required this.tracks, required this.existingIds});

  final List<MusicTrack> tracks;
  final Set<String> existingIds;

  @override
  State<_AddTracksSheet> createState() => _AddTracksSheetState();
}

class _AddTracksSheetState extends State<_AddTracksSheet> {
  /// 勾选顺序（取消勾选即移除）；确认时按此顺序提交 id。
  final List<String> _selected = <String>[];

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final selectedIds = List<String>.of(_selected);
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
              key: const ValueKey('music-playlist-add-sheet'),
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
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 2),
                      child: Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: palette.muted.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                      child: Text(
                        l10n.musicPlaylistAddTracks,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    Divider(height: 0.8, thickness: 0.8, color: palette.line),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: widget.tracks.length,
                        itemBuilder: (context, index) {
                          final track = widget.tracks[index];
                          final already = widget.existingIds.contains(track.id);
                          final checked =
                              already || _selected.contains(track.id);
                          return CheckboxListTile(
                            key: ValueKey(
                              'music-playlist-add-track-${track.id}',
                            ),
                            value: checked,
                            onChanged: already
                                ? null
                                : (value) {
                                    setState(() {
                                      if (value == true) {
                                        if (!_selected.contains(track.id)) {
                                          _selected.add(track.id);
                                        }
                                      } else {
                                        _selected.remove(track.id);
                                      }
                                    });
                                  },
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                color: palette.ink,
                              ),
                            ),
                            subtitle: track.subtitle.isEmpty
                                ? null
                                : Text(
                                    track.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: palette.muted,
                                    ),
                                  ),
                            activeColor: palette.accentFill,
                            checkColor: palette.onAccent,
                            dense: true,
                          );
                        },
                      ),
                    ),
                    Divider(height: 0.8, thickness: 0.8, color: palette.line),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: FilledButton(
                        key: const ValueKey('music-playlist-add-confirm'),
                        onPressed: selectedIds.isEmpty
                            ? null
                            : () => Navigator.of(context).pop(selectedIds),
                        child: Text(l10n.actionConfirm),
                      ),
                    ),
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

class _PlaylistSortSheet extends StatelessWidget {
  const _PlaylistSortSheet({
    required this.selected,
    required this.palette,
    required this.l10n,
  });

  final MusicSortMode selected;
  final HomePalette palette;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: Align(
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
                key: const ValueKey('music-playlist-sort-sheet'),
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
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 2),
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: palette.muted.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                        child: Semantics(
                          header: true,
                          child: Text(
                            l10n.musicPlaylistSortTitle,
                            key: const ValueKey('music-playlist-sort-title'),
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
                      Divider(height: 0.8, thickness: 0.8, color: palette.line),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final mode in MusicSortMode.values)
                                ListTile(
                                  key: ValueKey(
                                    'music-playlist-sort-${mode.name}',
                                  ),
                                  dense: true,
                                  selected: mode == selected,
                                  leading: Icon(
                                    _sortModeIcon(mode),
                                    size: 20,
                                    color: mode == selected
                                        ? palette.accentFill
                                        : palette.muted,
                                  ),
                                  title: Text(
                                    _sortModeLabel(l10n, mode),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: mode == selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: palette.ink,
                                    ),
                                  ),
                                  trailing: mode == selected
                                      ? Icon(
                                          Icons.check,
                                          size: 20,
                                          color: palette.accentFill,
                                        )
                                      : null,
                                  onTap: () => Navigator.of(context).pop(mode),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

String _sortModeLabel(AppLocalizations l10n, MusicSortMode mode) {
  switch (mode) {
    case MusicSortMode.playlistOrder:
      return l10n.musicPlaylistSortPlaylistOrder;
    case MusicSortMode.titleInitial:
      return l10n.musicPlaylistSortTitleInitial;
    case MusicSortMode.artist:
      return l10n.musicPlaylistSortArtist;
    case MusicSortMode.album:
      return l10n.musicPlaylistSortAlbum;
    case MusicSortMode.durationShort:
      return l10n.musicPlaylistSortDurationShort;
    case MusicSortMode.durationLong:
      return l10n.musicPlaylistSortDurationLong;
    case MusicSortMode.recentlyAdded:
      return l10n.musicPlaylistSortRecentlyAdded;
  }
}

IconData _sortModeIcon(MusicSortMode mode) {
  switch (mode) {
    case MusicSortMode.playlistOrder:
      return LucideIcons.list_music;
    case MusicSortMode.titleInitial:
      return LucideIcons.arrow_down_a_z;
    case MusicSortMode.artist:
      return LucideIcons.mic_vocal;
    case MusicSortMode.album:
      return LucideIcons.disc;
    case MusicSortMode.durationShort:
      return LucideIcons.arrow_down_narrow_wide;
    case MusicSortMode.durationLong:
      return LucideIcons.arrow_up_narrow_wide;
    case MusicSortMode.recentlyAdded:
      return LucideIcons.calendar_plus;
  }
}

String _formatMs(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
