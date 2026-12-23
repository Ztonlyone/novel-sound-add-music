import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../l10n/app_localizations.dart';
import '../services/desktop_platform.dart';
import '../services/music_appearance.dart';
import '../services/music_audio_fx.dart';
import '../services/music_desktop_lyrics.dart';
import '../services/music_library_store.dart';
import '../services/music_lyrics_store.dart';
import '../services/music_picker.dart';
import '../services/music_playback_settings.dart';
import '../services/music_player.dart';
import '../services/music_spectrum.dart';
import '../services/music_spectrum_style.dart';
import '../services/shell_dock_state.dart';
import '../widgets/home/home_design.dart';
import '../widgets/spectrum_visualizer.dart';
import '../widgets/tablet_layout.dart';
import 'music_equalizer_sheet.dart';
import 'music_now_playing_page.dart';
import 'music_playback_settings_sheet.dart';
import 'music_playlist_page.dart';

class MusicLibraryPage extends StatefulWidget {
  const MusicLibraryPage({
    super.key,
    this.embeddedInShell = false,
    this.picker,
    this.player,
    this.store,
    this.lyricsStore,
    this.audioFx,
    this.spectrum,
    this.appearance,
    this.imagePicker,
    this.desktopLyrics,
    this.dockHidden,
  });

  /// 作为根壳层底部导航 tab 内嵌时，为浮动 dock 预留底部间距并隐藏返回按钮。
  final bool embeddedInShell;

  /// 测试与嵌入方可注入的依赖；为空时分别回退到平台实现与单例。
  final MusicPicker? picker;
  final MusicPlayer? player;
  final MusicLibraryStore? store;
  final MusicLyricsStore? lyricsStore;
  final MusicAudioFx? audioFx;
  final MusicSpectrum? spectrum;
  final MusicAppearanceStore? appearance;
  final MusicImagePicker? imagePicker;
  final MusicDesktopLyrics? desktopLyrics;

  /// 根壳层浮动 dock 是否随滚动隐藏；为空时回退到全局 [shellDockHidden]。
  final ValueListenable<bool>? dockHidden;

  @override
  State<MusicLibraryPage> createState() => _MusicLibraryPageState();
}

class _MusicLibraryPageState extends State<MusicLibraryPage>
    with WidgetsBindingObserver {
  late final MusicLibraryStore _store;
  late final MusicPlayer _player;
  late final MusicPicker _picker;
  late final MusicLyricsStore _lyricsStore;
  late final MusicAudioFx _audioFx;
  late final MusicSpectrum _spectrum;
  late final MusicAppearanceStore _appearance;
  late final MusicImagePicker _imagePicker;
  late final MusicDesktopLyrics _desktopLyrics;
  late final bool _ownsLyricsStore;
  late final bool _ownsAppearance;
  late final bool _ownsDesktopLyrics;
  late final bool _usesSharedResources;

  ValueListenable<bool> get _dockHidden => widget.dockHidden ?? shellDockHidden;

  static const String _songsSection = 'songs';
  static const String _playlistsSection = 'playlists';
  static const String _recentSection = 'recent';

  List<MusicTrack> _tracks = const <MusicTrack>[];
  List<MusicTrack> _recentTracks = const <MusicTrack>[];
  bool _hasRecentRecord = false;
  List<MusicPlaylist> _playlists = const <MusicPlaylist>[];
  Set<String> _favoriteIds = const <String>{};
  String _section = _songsSection;
  bool _loading = true;
  bool _importing = false;
  MusicImportProgress _copyProgress = const MusicImportProgress();
  MusicImportProgress? _storeProgress;
  StreamSubscription<MusicImportProgress>? _progressSubscription;
  String? _loadError;

  /// 当前曲目封面取色（cover 配色）；空表示无封面/失败，回退霓虹。
  String _coverPath = '';
  List<Color> _coverColors = const <Color>[];
  int _coverGeneration = 0;

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? MusicLibraryStore.instance;
    _player = widget.player ?? MusicPlayer.instance;
    _picker = widget.picker ?? MusicPicker.forPlatform();
    final useShared =
        widget.lyricsStore == null &&
        widget.appearance == null &&
        widget.desktopLyrics == null &&
        identical(_player, MusicPlayer.instance) &&
        identical(_store, MusicLibraryStore.instance);
    _usesSharedResources = useShared;
    if (useShared) {
      _lyricsStore = MusicLyricsStore.instance;
      _ownsLyricsStore = false;
    } else {
      _ownsLyricsStore = widget.lyricsStore == null;
      _lyricsStore = widget.lyricsStore ?? MusicLyricsStore(library: _store);
    }
    _audioFx = widget.audioFx ?? MusicAudioFx.instance;
    _spectrum = widget.spectrum ?? MusicSpectrum.instance;
    if (useShared) {
      _appearance = MusicAppearanceStore.instance;
      _ownsAppearance = false;
    } else {
      _ownsAppearance = widget.appearance == null;
      _appearance = widget.appearance ?? MusicAppearanceStore(library: _store);
    }
    if (_ownsAppearance || useShared) unawaited(_appearance.load());
    if (useShared) {
      _desktopLyrics = MusicDesktopLyricsController.instance;
      _ownsDesktopLyrics = false;
    } else {
      _ownsDesktopLyrics = widget.desktopLyrics == null;
      _desktopLyrics =
          widget.desktopLyrics ??
          MusicDesktopLyricsController(
            player: _player,
            lyricsStore: _lyricsStore,
            library: _store,
            appearance: _appearance,
          );
    }
    _imagePicker = widget.imagePicker ?? MusicImagePicker.forPlatform();
    WidgetsBinding.instance.addObserver(this);
    _store.changes.addListener(_reload);
    _player.addListener(_onPlayerChanged);
    _syncSpectrumCover();
    unawaited(_desktopLyrics.attach());
    unawaited(_player.restore());
    _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coverGeneration++;
    _cancelProgressSubscription();
    _store.changes.removeListener(_reload);
    _player.removeListener(_onPlayerChanged);
    if (_ownsDesktopLyrics) _desktopLyrics.dispose();
    if (_ownsLyricsStore) _lyricsStore.dispose();
    if (_ownsAppearance) _appearance.dispose();
    // 从 Settings 等入口 pushed 的页面与根壳层页共享 MusicSpectrum.instance：
    // 仅 embedded 根页或注入的独立频谱实例在卸载时停止，避免误停根页采集。
    if (widget.embeddedInShell ||
        !identical(_spectrum, MusicSpectrum.instance)) {
      unawaited(_stopSpectrum());
    }
    super.dispose();
  }

  Future<void> _stopSpectrum() async {
    try {
      await _spectrum.stop();
    } catch (_) {
      // 替身/平台异常不阻断生命周期收尾。
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        unawaited(_stopSpectrum());
      case AppLifecycleState.resumed:
      case AppLifecycleState.inactive:
        break;
    }
  }

  void _cancelProgressSubscription() {
    final subscription = _progressSubscription;
    _progressSubscription = null;
    if (subscription == null) return;
    unawaited(subscription.cancel().catchError((Object _) {}));
  }

  void _listenToPickerProgress() {
    _cancelProgressSubscription();
    _progressSubscription = _picker.progress.listen(
      _onPickerProgress,
      onError: (Object _) {},
    );
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    _syncSpectrumCover();
    setState(() {});
  }

  /// 按当前曲目封面路径重新提取配色；路径不变直接跳过，过期结果丢弃。
  void _syncSpectrumCover() {
    final path = _player.current?.coverPath ?? '';
    if (path == _coverPath) return;
    _coverPath = path;
    final generation = ++_coverGeneration;
    _coverColors = const <Color>[];
    if (path.isEmpty) return;
    unawaited(_loadSpectrumCover(path, generation));
  }

  Future<void> _loadSpectrumCover(String path, int generation) async {
    List<Color> colors;
    try {
      colors = await loadSpectrumCoverPalette(path);
    } catch (_) {
      colors = const <Color>[];
    }
    if (!mounted || generation != _coverGeneration) return;
    setState(() => _coverColors = colors);
  }

  Future<void> _reload() async {
    try {
      await _store.warmUp();
      if (!mounted) return;
      // 冷启动时 box 可能尚未就绪：warmUp 成功后重试一次外观加载（幂等）。
      if (_ownsAppearance || _usesSharedResources) {
        unawaited(_appearance.load());
      }
      final playlists = _store.playlists();
      final favorites = _store.playlistById(
        MusicLibraryStore.favoritesPlaylistId,
      );
      final tracks = _store.tracks();
      final trackById = <String, MusicTrack>{
        for (final track in tracks) track.id: track,
      };
      final recentIds = _store.recentPlayedIds();
      final recentTracks = <MusicTrack>[
        for (final id in recentIds)
          if (trackById[id] != null) trackById[id]!,
      ];
      setState(() {
        _tracks = tracks;
        _recentTracks = recentTracks;
        _hasRecentRecord = recentIds.isNotEmpty;
        _playlists = playlists;
        _favoriteIds = <String>{...?favorites?.trackIds};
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

  double? get _progressFraction =>
      mergeImportProgress(copy: _copyProgress, store: _storeProgress).fraction;

  void _onPickerProgress(MusicImportProgress progress) {
    if (!mounted || !_importing || _storeProgress != null) return;
    setState(() => _copyProgress = progress);
  }

  Future<void> _import() async {
    if (_importing) return;
    final l10n = AppLocalizations.of(context);
    MusicPickOutcome? outcome;
    setState(() {
      _importing = true;
      _copyProgress = const MusicImportProgress(
        stage: MusicImportStage.picking,
      );
      _storeProgress = null;
    });
    _listenToPickerProgress();
    try {
      try {
        outcome = await _picker.pickAudio(
          chooserTitle: l10n.musicLibraryImportConfirm,
        );
      } on PlatformException catch (error) {
        if (!mounted) return;
        final code = error.code.toUpperCase();
        final message =
            const <String>{
              'PICKER_BUSY',
              'NO_ACTIVITY',
              'PICKER_UNAVAILABLE',
            }.contains(code)
            ? l10n.musicLibraryPickerFailed
            : l10n.musicLibraryImportFailed(
                (error.message ?? '').trim().isNotEmpty
                    ? error.message!
                    : error.code,
              );
        _showMessage(message);
        return;
      } on MissingPluginException {
        if (mounted) _showMessage(l10n.musicLibraryPickerFailed);
        return;
      } catch (_) {
        if (mounted) _showMessage(l10n.musicLibraryPickerFailed);
        return;
      }
      if (!mounted) return;
      final files = outcome.files;
      final rejected = outcome.rejected;
      if (files.isEmpty && rejected.isEmpty) {
        // 用户取消或空结果：保持原有行为，不弹提示。
        return;
      }
      MusicImportResult? result;
      var failedToImport = false;
      if (files.isNotEmpty) {
        final beforeIds = <String>{
          for (final track in _store.tracks()) track.id,
        };
        setState(() {
          _storeProgress = MusicImportProgress(
            total: files.length,
            stage: MusicImportStage.importing,
          );
        });
        try {
          result = await _store.importSources(
            [
              for (final file in files)
                MusicImportSource(path: file.stagedPath, name: file.name),
            ],
            onProgress: (done, total) {
              if (!mounted) return;
              setState(() {
                _storeProgress = MusicImportProgress(
                  done: done,
                  total: total,
                  stage: done >= total && total > 0
                      ? MusicImportStage.done
                      : MusicImportStage.importing,
                );
              });
            },
            onFileProgress: (_, copiedBytes, totalBytes) {
              if (!mounted) return;
              setState(() {
                final previous = _storeProgress;
                _storeProgress = MusicImportProgress(
                  copiedBytes: copiedBytes,
                  totalBytes: totalBytes,
                  done: previous?.done ?? 0,
                  total: previous?.total ?? 0,
                  stage: MusicImportStage.importing,
                );
              });
            },
          );
        } catch (error) {
          failedToImport = true;
          if (mounted) _showMessage(l10n.musicLibraryImportFailed('$error'));
        }
        if (result != null && result.imported > 0) {
          await _attachSidecarLyrics(beforeIds, files);
        }
      }
      if (!mounted || failedToImport) return;
      final imported = result?.imported ?? 0;
      final skipped = result?.skipped ?? 0;
      final failures = result?.failures ?? const <MusicImportFailure>[];
      final message = _importSummary(
        l10n,
        imported: imported,
        skipped: skipped,
        rejected: rejected,
        failures: failures,
        cancelled: outcome.cancelled,
      );
      if (message != null) _showMessage(message);
    } finally {
      final staged = outcome?.files ?? const <MusicPickedFile>[];
      try {
        await _picker.discardStaged(staged);
      } catch (_) {
        // 暂存清理尽力而为，不能影响页面状态复位。
      }
      _cancelProgressSubscription();
      _copyProgress = const MusicImportProgress();
      _storeProgress = null;
      if (mounted) {
        setState(() => _importing = false);
      } else {
        _importing = false;
      }
    }
  }

  String? _importSummary(
    AppLocalizations l10n, {
    required int imported,
    required int skipped,
    required List<MusicRejectedFile> rejected,
    required List<MusicImportFailure> failures,
    required bool cancelled,
  }) {
    final segments = <String>[];
    if (imported > 0) {
      final skippedPart = skipped > 0
          ? l10n.musicLibraryImportSkipped(skipped)
          : '';
      segments.add('${l10n.musicLibraryImported(imported)}$skippedPart');
    } else if (skipped > 0 && rejected.isEmpty && failures.isEmpty) {
      segments.add(l10n.musicLibraryImportNone);
    }
    final unsupportedNames = <String>{
      for (final item in rejected)
        if (item.reason == 'unsupported' && item.name.trim().isNotEmpty)
          item.name,
      for (final failure in failures)
        if (failure.reason == 'unsupported' && failure.name.trim().isNotEmpty)
          failure.name,
    };
    if (unsupportedNames.isNotEmpty) {
      if (unsupportedNames.length > 1) {
        segments.add(
          l10n.musicLibraryImportUnsupported(unsupportedNames.length),
        );
      }
      final names = unsupportedNames.toList(growable: false);
      final shown = names.take(3).join(', ');
      segments.add(
        l10n.musicLibraryImportUnsupportedList(
          names.length > 3 ? '$shown …' : shown,
        ),
      );
    }
    for (final item in rejected) {
      if (item.reason == 'too_large' && item.name.trim().isNotEmpty) {
        segments.add(l10n.musicLibraryImportTooLarge(item.name));
      }
    }
    for (final failure in failures) {
      if (failure.reason == 'too_large' && failure.name.trim().isNotEmpty) {
        segments.add(l10n.musicLibraryImportTooLarge(failure.name));
      }
    }
    final hasStorage =
        rejected.any((item) => item.reason == 'storage') ||
        failures.any((item) => item.reason == 'storage');
    if (hasStorage) segments.add(l10n.musicLibraryImportStorageFull);
    final readFailed = <String>{
      for (final item in rejected)
        if (item.reason == 'read_failed' && item.name.trim().isNotEmpty)
          item.name,
      for (final failure in failures)
        if (failure.reason != 'unsupported' &&
            failure.reason != 'storage' &&
            failure.reason != 'too_large' &&
            failure.name.trim().isNotEmpty)
          failure.name,
    };
    for (final name in readFailed) {
      segments.add(l10n.musicLibraryImportReadFailed(name));
    }
    if (cancelled && imported > 0) {
      segments.add(l10n.musicLibraryImportCancelled(imported));
    }
    if (segments.isEmpty && skipped > 0) {
      segments.add(l10n.musicLibraryImportNone);
    }
    if (segments.isEmpty) return null;
    return segments.join('\n');
  }

  Future<void> _cancelImport() async {
    try {
      await _picker.cancelCurrent();
    } catch (_) {
      // 取消失败由 pickAudio 的最终结果反馈，按钮点击不抛异常。
    }
  }

  Future<void> _play(MusicTrack track) async {
    final index = _tracks.indexWhere((item) => item.id == track.id);
    if (index < 0) return;
    await _player.playQueue(_tracks, index);
  }

  Future<void> _playRecent(List<MusicTrack> recent, int index) async {
    if (index < 0 || index >= recent.length) return;
    await _player.playQueue(recent, index);
  }

  Future<void> _clearRecent() async {
    final l10n = AppLocalizations.of(context);
    var cleared = false;
    try {
      cleared = await _store.clearRecentPlayed();
    } catch (_) {
      cleared = false;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    _showMessage(
      cleared ? l10n.musicRecentCleared : l10n.musicRecentClearFailed,
    );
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

  Future<void> _toggleFavorite(MusicTrack track) async {
    final l10n = AppLocalizations.of(context);
    try {
      await _store.toggleFavorite(track.id);
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  Future<void> _openAddToPlaylist(MusicTrack track) async {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (sheetContext) => _AddToPlaylistSheet(
        track: track,
        store: _store,
        palette: palette,
        l10n: l10n,
        onSelect: (playlistId) =>
            unawaited(_addTrackToPlaylist(playlistId, track)),
        onCreate: () => unawaited(_createPlaylist(initialTrack: track)),
      ),
    );
  }

  Future<void> _addTrackToPlaylist(String playlistId, MusicTrack track) async {
    final l10n = AppLocalizations.of(context);
    try {
      final latest = _store.playlistById(playlistId);
      if (latest == null) {
        if (!mounted) return;
        _showMessage(l10n.musicPlaylistCreateFailed('歌单不存在'));
        return;
      }
      final before = latest.trackIds.length;
      final updated = await _store.addTracksToPlaylist(playlistId, [track.id]);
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

  Future<void> _createPlaylist({MusicTrack? initialTrack}) async {
    final l10n = AppLocalizations.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _CreatePlaylistDialog(l10n: l10n),
    );
    if (name == null || !mounted) return;
    try {
      final created = await _store.createPlaylist(name);
      if (initialTrack != null) {
        final updated = await _store.addTracksToPlaylist(created.id, [
          initialTrack.id,
        ]);
        if (!mounted) return;
        _showMessage(l10n.musicPlaylistAdded(updated.length));
      }
    } catch (error) {
      if (!mounted) return;
      _showMessage(l10n.musicPlaylistCreateFailed('$error'));
    }
  }

  void _openPlaylist(MusicPlaylist playlist) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MusicPlaylistPage(
          playlistId: playlist.id,
          store: _store,
          player: _player,
          embeddedInShell: widget.embeddedInShell,
        ),
      ),
    );
  }

  /// 桌面 / iOS 导入音频后，自动匹配源文件同目录同名的 `.lrc` 外挂歌词。
  ///
  /// 只处理本次新增且尚无歌词的曲目；失败或空文件忽略，不阻断导入。
  /// Android 的 `stagedPath` 位于应用缓存暂存目录，无同目录 `.lrc`，不会触发。
  Future<void> _attachSidecarLyrics(
    Set<String> beforeIds,
    List<MusicPickedFile> pickedFiles,
  ) async {
    final byName = <String, MusicPickedFile>{};
    for (final file in pickedFiles) {
      if (file.stagedPath.trim().isEmpty || file.name.isEmpty) continue;
      byName.putIfAbsent(file.name, () => file);
    }
    if (byName.isEmpty) return;
    final List<MusicTrack> tracks;
    try {
      tracks = _store.tracks();
    } catch (_) {
      return;
    }
    for (final track in tracks) {
      if (beforeIds.contains(track.id) || track.lyricsPath.isNotEmpty) continue;
      final staged = byName[track.sourceName];
      if (staged == null) continue;
      final sidecarPath = p.setExtension(staged.stagedPath, '.lrc');
      try {
        if (!await File(sidecarPath).exists()) continue;
        await _lyricsStore.importSidecar(track, sidecarPath);
      } catch (_) {
        // 同名 .lrc 只是便捷匹配，失败不影响音频导入结果。
      }
    }
  }

  Future<void> _openNowPlaying() {
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 240),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (context, animation, secondaryAnimation) =>
            MusicNowPlayingPage(
              player: _player,
              store: _store,
              lyricsStore: _lyricsStore,
              picker: _picker,
              spectrum: _spectrum,
              appearance: _appearance,
              imagePicker: _imagePicker,
              desktopLyrics: _desktopLyrics,
            ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (HomePalette.of(context).eink ||
              MediaQuery.disableAnimationsOf(context)) {
            return child;
          }
          final opacity = animation.drive(CurveTween(curve: Curves.easeOut));
          final offset = animation.drive(
            Tween<Offset>(
              begin: const Offset(0, 0.04),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          );
          return FadeTransition(
            opacity: opacity,
            child: SlideTransition(position: offset, child: child),
          );
        },
      ),
    );
  }

  Future<void> _openEqualizer() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => MusicEqualizerSheet(
        audioFx: _audioFx,
        spectrum: _spectrum,
        appearance: _appearance,
        player: _player,
      ),
    );
  }

  Future<void> _openPlaybackSettings() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => MusicPlaybackSettingsSheet(player: _player),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final embedded =
        widget.embeddedInShell &&
        !isWindowsDesktop &&
        !TabletLayout.activeOf(context);
    final dockFootprint = embedded ? MediaQuery.paddingOf(context).bottom : 0.0;
    // removePadding(removeBottom) 会把 viewPadding.bottom 减去 padding.bottom，
    // 因此在包 removePadding 之前先取真实系统安全区（如手势条高度）；
    // 同时兜底读取 FlutterView 原始 viewPadding，避免祖先 MediaQuery 被消费后为 0。
    final dockHiddenInset = embedded ? _systemBottomInsetOf(context) : 0.0;
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        automaticallyImplyLeading: !embedded,
        title: Text(
          l10n.settingsMusicTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey('music-eq-open'),
            tooltip: l10n.musicEqualizerTitle,
            onPressed: _openEqualizer,
            icon: const Icon(LucideIcons.sliders_horizontal),
          ),
          IconButton(
            key: const ValueKey('music-playback-settings'),
            tooltip: l10n.musicPlaybackSettingsTitle,
            onPressed: _openPlaybackSettings,
            icon: const Icon(LucideIcons.settings_2),
          ),
          if (_importing && _storeProgress == null)
            IconButton(
              key: const ValueKey('music-import-cancel'),
              tooltip: l10n.musicLibraryImportCancel,
              onPressed: _cancelImport,
              icon: const Icon(LucideIcons.x),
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
      body: MediaQuery.removePadding(
        context: context,
        removeTop: false,
        removeBottom: embedded,
        child: Column(
          children: [
            if (_importing) LinearProgressIndicator(value: _progressFraction),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 2.0,
              child: _buildSectionBar(palette, l10n),
            ),
            Expanded(child: _buildBody(palette, l10n)),
            if (_player.current != null)
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.5,
                child: _MusicPlayerBar(
                  player: _player,
                  palette: palette,
                  spectrum: _spectrum,
                  spectrumStyle: _appearance.spectrumStyle,
                  coverColors: _coverColors,
                  onOpenNowPlaying: _openNowPlaying,
                ),
              ),
            if (embedded)
              ValueListenableBuilder<bool>(
                valueListenable: _dockHidden,
                builder: (context, hidden, _) {
                  final reduceMotion =
                      palette.eink || MediaQuery.disableAnimationsOf(context);
                  return AnimatedContainer(
                    key: const ValueKey('music-dock-clearance'),
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    height: hidden ? dockHiddenInset : dockFootprint + 8.0,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionBar(HomePalette palette, AppLocalizations l10n) {
    Widget sectionChip({
      required String keyName,
      required String label,
      required String section,
    }) {
      final selected = _section == section;
      return ChoiceChip(
        key: ValueKey(keyName),
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        onSelected: (_) {
          if (_section == section) return;
          setState(() => _section = section);
        },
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
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          sectionChip(
            keyName: 'music-section-songs',
            label: l10n.musicTabSongs,
            section: _songsSection,
          ),
          sectionChip(
            keyName: 'music-section-playlists',
            label: l10n.musicTabPlaylists,
            section: _playlistsSection,
          ),
          sectionChip(
            keyName: 'music-section-recent',
            label: l10n.musicTabRecent,
            section: _recentSection,
          ),
        ],
      ),
    );
  }

  Widget _buildRecent(HomePalette palette, AppLocalizations l10n) {
    if (_tracks.isEmpty) {
      return _MusicNotice(
        icon: LucideIcons.audio_lines,
        message: l10n.musicLibraryEmptyNotice,
        actionLabel: l10n.musicLibraryImportLabel,
        onAction: _import,
        palette: palette,
      );
    }
    final recent = _recentTracks;
    if (recent.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.clock_3, size: 40, color: palette.muted),
              const SizedBox(height: 14),
              Text(
                l10n.musicRecentEmpty,
                key: const ValueKey('music-recent-empty'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  color: palette.muted,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.musicRecentEmptyHint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: palette.muted,
                ),
              ),
              if (_hasRecentRecord) ...[
                const SizedBox(height: 8),
                TextButton(
                  key: const ValueKey('music-recent-clear'),
                  onPressed: _clearRecent,
                  child: Text(l10n.musicRecentClear),
                ),
              ],
            ],
          ),
        ),
      );
    }
    final currentId = _player.current?.id;
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 2),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Text(
                l10n.musicTabRecent,
                key: const ValueKey('music-recent-title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.muted,
                ),
              ),
              TextButton(
                key: const ValueKey('music-recent-clear'),
                onPressed: _clearRecent,
                child: Text(
                  l10n.musicRecentClear,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        for (var i = 0; i < recent.length; i++) ...[
          if (i > 0)
            Divider(
              height: 0.8,
              thickness: 0.8,
              indent: 16,
              endIndent: 16,
              color: palette.line,
            ),
          _buildRecentRow(recent, i, currentId, palette, l10n),
        ],
      ],
    );
  }

  Widget _buildRecentRow(
    List<MusicTrack> recent,
    int index,
    String? currentId,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    final track = recent[index];
    final active = track.id == currentId;
    return Semantics(
      selected: active,
      button: true,
      child: InkWell(
        key: ValueKey('music-recent-track-${track.id}'),
        onTap: () => _playRecent(recent, index),
        onLongPress: () => _openAddToPlaylist(track),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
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
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.5,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      _formatMs(track.durationMs),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlaylists(HomePalette palette, AppLocalizations l10n) {
    const favoritesId = MusicLibraryStore.favoritesPlaylistId;
    final hasUserPlaylists = _playlists.any(
      (playlist) => playlist.id != favoritesId && !playlist.builtIn,
    );
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 24),
      children: [
        ListTile(
          key: const ValueKey('music-playlist-create'),
          leading: Icon(LucideIcons.plus, size: 20, color: palette.accentFill),
          title: Text(
            l10n.musicPlaylistCreate,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: palette.accentFill,
            ),
          ),
          onTap: () => unawaited(_createPlaylist()),
        ),
        for (final playlist in _playlists) ...[
          _buildPlaylistTile(playlist, palette, l10n),
          if (playlist.id == favoritesId && !hasUserPlaylists)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
              child: Text(
                l10n.musicPlaylistEmptyHint,
                key: const ValueKey('music-playlist-empty-hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: palette.muted,
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildPlaylistTile(
    MusicPlaylist playlist,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    final isFavorites = playlist.id == MusicLibraryStore.favoritesPlaylistId;
    return ListTile(
      key: ValueKey('music-playlist-${playlist.id}'),
      leading: Icon(
        isFavorites ? Icons.favorite : LucideIcons.list_music,
        size: 20,
        color: isFavorites ? palette.accentFill : palette.muted,
      ),
      title: Text(
        isFavorites ? l10n.musicPlaylistFavorites : playlist.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: palette.ink,
        ),
      ),
      subtitle: Text(
        l10n.musicPlaylistTrackCount(playlist.length),
        style: TextStyle(fontSize: 12.5, color: palette.muted),
      ),
      trailing: Icon(LucideIcons.chevron_right, size: 18, color: palette.muted),
      onTap: () => _openPlaylist(playlist),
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
    if (_section == _playlistsSection) {
      return _buildPlaylists(palette, l10n);
    }
    if (_section == _recentSection) {
      return _buildRecent(palette, l10n);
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
        final isFavorite = _favoriteIds.contains(track.id);
        return Semantics(
          selected: active,
          button: true,
          // 不设 label：子树的 Text 已提供标题/副标题/时长，重复设置会让
          // TalkBack 把标题念两遍。
          child: InkWell(
            key: ValueKey('music-track-${track.id}'),
            onTap: () => _play(track),
            onLongPress: () => _openAddToPlaylist(track),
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
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.5,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          _formatMs(track.durationMs),
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                      ),
                    ),
                  IconButton(
                    key: ValueKey('music-favorite-${track.id}'),
                    tooltip: isFavorite
                        ? l10n.musicLibraryFavoriteOff
                        : l10n.musicLibraryFavoriteOn,
                    onPressed: () => _toggleFavorite(track),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 40,
                    ),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      isFavorite ? Icons.favorite : Icons.favorite_border,
                      size: 20,
                      color: isFavorite ? palette.accentFill : palette.muted,
                    ),
                  ),
                  IconButton(
                    key: ValueKey('music-delete-${track.id}'),
                    tooltip: l10n.actionDelete,
                    onPressed: () => _delete(track),
                    icon: Icon(
                      LucideIcons.trash,
                      size: 18,
                      color: palette.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 长按歌曲后弹出的「加入歌单」面板：实时读取 store 的收藏与用户歌单，
/// 末尾提供新建入口。
class _AddToPlaylistSheet extends StatelessWidget {
  const _AddToPlaylistSheet({
    required this.track,
    required this.store,
    required this.palette,
    required this.l10n,
    required this.onSelect,
    required this.onCreate,
  });

  final MusicTrack track;
  final MusicLibraryStore store;
  final HomePalette palette;
  final AppLocalizations l10n;
  final ValueChanged<String> onSelect;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxHeight = constraints.hasBoundedHeight
              ? math.min(constraints.maxHeight * 0.8, 560.0)
              : 560.0;
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
            child: Material(
              key: const ValueKey('music-add-to-playlist-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: ValueListenableBuilder<int>(
                  valueListenable: store.changes,
                  builder: (context, _, _) {
                    final playlists = store.playlists();
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: Container(
                                  width: 40,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: palette.line,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                l10n.musicPlaylistAddTo,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: palette.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 0.8,
                          thickness: 0.8,
                          color: palette.line,
                        ),
                        Flexible(
                          child: ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.only(top: 4, bottom: 8),
                            children: [
                              for (final playlist in playlists)
                                _buildPlaylistTile(context, playlist),
                              Divider(
                                height: 1,
                                thickness: 0.8,
                                indent: 16,
                                endIndent: 16,
                                color: palette.line,
                              ),
                              ListTile(
                                key: const ValueKey(
                                  'music-add-to-playlist-create',
                                ),
                                leading: Icon(
                                  LucideIcons.plus,
                                  size: 20,
                                  color: palette.accentFill,
                                ),
                                title: Text(
                                  l10n.musicPlaylistCreate,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: palette.accentFill,
                                  ),
                                ),
                                onTap: () {
                                  Navigator.of(context).pop();
                                  onCreate();
                                },
                              ),
                            ],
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

  Widget _buildPlaylistTile(BuildContext context, MusicPlaylist playlist) {
    final isFavorites = playlist.id == MusicLibraryStore.favoritesPlaylistId;
    final contains = playlist.trackIds.contains(track.id);
    return ListTile(
      key: ValueKey('music-add-to-playlist-${playlist.id}'),
      leading: Icon(
        isFavorites ? Icons.favorite : LucideIcons.list_music,
        size: 20,
        color: isFavorites ? palette.accentFill : palette.muted,
      ),
      title: Text(
        isFavorites ? l10n.musicPlaylistFavorites : playlist.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 15, color: palette.ink),
      ),
      subtitle: Text(
        l10n.musicPlaylistTrackCount(playlist.length),
        style: TextStyle(fontSize: 12.5, color: palette.muted),
      ),
      trailing: contains
          ? Icon(LucideIcons.check, size: 20, color: palette.accentFill)
          : null,
      onTap: () {
        Navigator.of(context).pop();
        onSelect(playlist.id);
      },
    );
  }
}

/// 新建歌单对话框：输入 trim 后为空时禁用确认按钮，返回 trim 后的名称。
class _CreatePlaylistDialog extends StatefulWidget {
  const _CreatePlaylistDialog({required this.l10n});

  final AppLocalizations l10n;

  @override
  State<_CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<_CreatePlaylistDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) return;
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final canSubmit = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      key: const ValueKey('music-playlist-create-dialog'),
      title: Text(l10n.musicPlaylistCreate),
      content: TextField(
        key: const ValueKey('music-playlist-name-field'),
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        textInputAction: TextInputAction.done,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(hintText: l10n.musicPlaylistNameHint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          key: const ValueKey('music-playlist-create-confirm'),
          onPressed: canSubmit ? _submit : null,
          child: Text(l10n.actionConfirm),
        ),
      ],
    );
  }
}

class _MusicPlayerBar extends StatelessWidget {
  const _MusicPlayerBar({
    required this.player,
    required this.palette,
    required this.spectrum,
    required this.spectrumStyle,
    required this.coverColors,
    required this.onOpenNowPlaying,
  });

  final MusicPlayer player;
  final HomePalette palette;
  final MusicSpectrum spectrum;
  final ValueListenable<MusicSpectrumStyle> spectrumStyle;
  final List<Color> coverColors;
  final VoidCallback onOpenNowPlaying;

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
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRect(
              child: RepaintBoundary(
                child: ValueListenableBuilder<MusicSpectrumStyle>(
                  valueListenable: spectrumStyle,
                  builder: (context, style, _) {
                    return ValueListenableBuilder<MusicSpectrumState>(
                      valueListenable: spectrum.state,
                      builder: (context, spectrumState, _) {
                        if (palette.eink ||
                            !spectrumState.active ||
                            spectrumState.bars.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IgnorePointer(
                          key: const ValueKey('music-player-spectrum'),
                          child: CustomPaint(
                            painter: SpectrumVisualizerPainter(
                              form: style.form,
                              bars: spectrumState.bars,
                              colors: resolveSpectrumColors(
                                style.colorMode,
                                palette,
                                coverColors: coverColors,
                              ),
                              opacity: 0.20,
                            ),
                            child: const SizedBox.expand(),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Tooltip(
                          message: l10n.musicNowPlayingOpen,
                          child: Semantics(
                            button: true,
                            label: l10n.musicNowPlayingOpen,
                            child: InkWell(
                              key: const ValueKey('music-open-now-playing'),
                              onTap: onOpenNowPlaying,
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                  vertical: 4,
                                ),
                                child: Row(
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
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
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
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: palette.muted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('music-play-mode'),
                        tooltip: l10n.musicPlayModeCurrent(
                          musicPlaybackModeLabel(
                            l10n,
                            player.playbackSettings.mode,
                          ),
                        ),
                        onPressed: () => unawaited(
                          player.updatePlaybackSettings(
                            player.playbackSettings.copyWith(
                              mode: player.playbackSettings.mode.next,
                            ),
                          ),
                        ),
                        icon: Icon(
                          musicPlaybackModeIcon(player.playbackSettings.mode),
                          size: 20,
                          color:
                              player.playbackSettings.mode ==
                                  MusicPlaybackMode.list
                              ? palette.muted
                              : palette.accentFill,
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
                  MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.5,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _formatMs(player.position.inMilliseconds),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: palette.muted,
                          ),
                        ),
                        Text(
                          _formatMs(total),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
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

double _systemBottomInsetOf(BuildContext context) {
  var inset = MediaQuery.viewPaddingOf(context).bottom;
  try {
    final view = View.of(context);
    final raw = view.viewPadding.bottom / view.devicePixelRatio;
    if (raw > inset) inset = raw;
  } catch (_) {
    // 测试或非标准 View 环境下保持 MediaQuery 值。
  }
  return inset;
}

String _formatMs(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
