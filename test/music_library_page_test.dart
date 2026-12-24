import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_equalizer_sheet.dart';
import 'package:fqapp/pages/music_library_page.dart';
import 'package:fqapp/pages/music_now_playing_page.dart';
import 'package:fqapp/pages/music_playlist_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_appearance.dart';
import 'package:fqapp/services/music_audio_fx.dart';
import 'package:fqapp/services/music_desktop_lyrics.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics.dart';
import 'package:fqapp/services/music_lyrics_store.dart';
import 'package:fqapp/services/music_picker.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/music_spectrum.dart';
import 'package:fqapp/services/music_spectrum_style.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/shell_dock_state.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/spectrum_visualizer.dart';

import 'support/temp_dir.dart';

const _emptyMessage = '曲库还是空的。导入本地音频文件后，就能在这里播放。';

const _nativeChannel = 'fqapp/native_player';
const _eventsChannel = 'fqapp/native_player/events';
int _playerIdCounter = 5000;

/// Minimal native-player mock for the §5.4 semantics/highlight test.
class _NativeHost {
  _NativeHost(this._events);

  final StreamController<dynamic> _events;

  Future<dynamic> invoke(String channel, String method, dynamic args) async {
    if (channel != _nativeChannel) return null;
    switch (method) {
      case 'create':
        final playerId = _playerIdCounter++;
        scheduleMicrotask(() {
          if (!_events.isClosed) {
            _events.add({
              'playerId': playerId,
              'type': 'created',
              'value': playerId,
            });
          }
        });
        return <String, dynamic>{'playerId': playerId};
      case 'play':
        final id = (args as Map)['id'] as int;
        if (!_events.isClosed) {
          _events.add({'playerId': id, 'type': 'playing', 'value': true});
        }
        return null;
      case 'pause':
        final id = (args as Map)['id'] as int;
        if (!_events.isClosed) {
          _events.add({'playerId': id, 'type': 'playing', 'value': false});
        }
        return null;
      default:
        return null;
    }
  }
}

Widget _app(
  Widget home, {
  bool disableAnimations = true,
  double textScale = 1.0,
  Locale? locale,
}) {
  Widget wrapBuilder(BuildContext context, Widget? child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: disableAnimations,
      textScaler: TextScaler.linear(textScale),
    ),
    child: child!,
  );
  final theme = AppTheme.createTheme(
    Brightness.light,
    style: AppThemeStyle.classic,
  );
  if (locale != null) {
    return MaterialApp(
      theme: theme,
      themeAnimationDuration: Duration.zero,
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      builder: wrapBuilder,
      home: home,
    );
  }
  return MaterialApp(
    theme: theme,
    themeAnimationDuration: Duration.zero,
    builder: wrapBuilder,
    home: home,
  );
}

/// In-memory store double; never touches Hive or the real music directory.
class _FakeStore extends MusicLibraryStore {
  _FakeStore({
    List<MusicTrack> tracks = const <MusicTrack>[],
    List<String> recentIds = const <String>[],
  }) : _tracks = List<MusicTrack>.of(tracks),
       _recentIds = List<String>.of(recentIds) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _playlists.add(
      MusicPlaylist(
        id: MusicLibraryStore.favoritesPlaylistId,
        name: '',
        trackIds: const <String>[],
        createdAt: now,
        updatedAt: now,
        builtIn: true,
      ),
    );
  }

  final List<MusicTrack> _tracks;
  final List<String> _recentIds;
  final List<MusicPlaylist> _playlists = <MusicPlaylist>[];
  int _playlistSeq = 0;
  final List<List<MusicImportSource>> batches = <List<MusicImportSource>>[];
  MusicImportResult nextResult = const MusicImportResult(
    imported: 1,
    skipped: 0,
  );
  Object? importError;
  Completer<void>? importGate;
  void Function(int done, int total)? lastOnProgress;
  void Function(String name, int copiedBytes, int totalBytes)?
  lastOnFileProgress;
  int removeCalls = 0;

  final List<String> createPlaylistCalls = <String>[];
  final List<({String id, List<String> trackIds})> addTracksCalls =
      <({String id, List<String> trackIds})>[];
  final List<String> toggleFavoriteCalls = <String>[];
  Object? createPlaylistError;
  Object? addTracksError;
  Object? toggleFavoriteError;

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  Map<String, dynamic>? spectrumConfig;
  final List<Map<String, dynamic>> savedSpectrumConfigs =
      <Map<String, dynamic>>[];

  @override
  Map<String, dynamic>? spectrumStyleConfig() =>
      spectrumConfig == null ? null : Map<String, dynamic>.of(spectrumConfig!);

  @override
  Future<void> saveSpectrumStyleConfig(Map<String, dynamic> config) async {
    final copy = Map<String, dynamic>.of(config);
    savedSpectrumConfigs.add(copy);
    spectrumConfig = copy;
  }

  @override
  List<MusicTrack> tracks() {
    final rows = List<MusicTrack>.of(_tracks);
    rows.sort((a, b) {
      final byAdded = a.addedAt.compareTo(b.addedAt);
      return byAdded != 0 ? byAdded : a.title.compareTo(b.title);
    });
    return List<MusicTrack>.unmodifiable(rows);
  }

  @override
  MusicTrack? trackById(String id) {
    for (final track in _tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  MusicPlaylist? _findPlaylist(String id) {
    for (final playlist in _playlists) {
      if (playlist.id == id) return playlist;
    }
    return null;
  }

  @override
  List<MusicPlaylist> playlists() {
    final rows = List<MusicPlaylist>.of(_playlists);
    rows.sort((a, b) {
      final aFav = a.id == MusicLibraryStore.favoritesPlaylistId;
      final bFav = b.id == MusicLibraryStore.favoritesPlaylistId;
      if (aFav != bFav) return aFav ? -1 : 1;
      final byCreated = a.createdAt.compareTo(b.createdAt);
      return byCreated != 0 ? byCreated : a.id.compareTo(b.id);
    });
    return List<MusicPlaylist>.unmodifiable(rows);
  }

  @override
  MusicPlaylist? playlistById(String id) {
    final existing = _findPlaylist(id);
    if (existing != null) return existing;
    if (id != MusicLibraryStore.favoritesPlaylistId) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    return MusicPlaylist(
      id: MusicLibraryStore.favoritesPlaylistId,
      name: '',
      trackIds: const <String>[],
      createdAt: now,
      updatedAt: now,
      builtIn: true,
    );
  }

  @override
  bool isFavorite(String trackId) =>
      _findPlaylist(
        MusicLibraryStore.favoritesPlaylistId,
      )?.trackIds.contains(trackId) ??
      false;

  @override
  Future<MusicPlaylist> createPlaylist(String name) async {
    createPlaylistCalls.add(name);
    final error = createPlaylistError;
    if (error != null) throw error;
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.characters.length > 40) {
      throw ArgumentError.value(name, 'name', '歌单名称须为 1–40 个字符');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'pl_${now}_${_playlistSeq++}';
    final playlist = MusicPlaylist(
      id: id,
      name: trimmed,
      trackIds: const <String>[],
      createdAt: now,
      updatedAt: now,
    );
    _playlists.add(playlist);
    changes.value++;
    return playlist;
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    if (id == MusicLibraryStore.favoritesPlaylistId) {
      throw ArgumentError.value(id, 'id', '内置收藏不可重命名');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.characters.length > 40) {
      throw ArgumentError.value(name, 'name', '歌单名称须为 1–40 个字符');
    }
    final index = _playlists.indexWhere((playlist) => playlist.id == id);
    if (index < 0) throw StateError('歌单不存在');
    final playlist = _playlists[index];
    _playlists[index] = MusicPlaylist(
      id: playlist.id,
      name: trimmed,
      trackIds: List<String>.of(playlist.trackIds),
      createdAt: playlist.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: playlist.builtIn,
    );
    changes.value++;
  }

  @override
  Future<void> deletePlaylist(String id) async {
    if (id == MusicLibraryStore.favoritesPlaylistId) {
      throw ArgumentError.value(id, 'id', '内置收藏不可删除');
    }
    final index = _playlists.indexWhere((playlist) => playlist.id == id);
    if (index < 0) return;
    _playlists.removeAt(index);
    changes.value++;
  }

  @override
  Future<MusicPlaylist> addTracksToPlaylist(
    String id,
    Iterable<String> trackIds,
  ) async {
    addTracksCalls.add((id: id, trackIds: List<String>.of(trackIds)));
    final error = addTracksError;
    if (error != null) throw error;
    final index = _playlists.indexWhere((playlist) => playlist.id == id);
    if (index < 0) throw StateError('歌单不存在');
    final playlist = _playlists[index];
    final existing = playlist.trackIds.toSet();
    final additions = <String>[];
    for (final raw in trackIds) {
      if (raw.isEmpty || existing.contains(raw)) continue;
      if (trackById(raw) == null) continue;
      existing.add(raw);
      additions.add(raw);
    }
    if (additions.isEmpty) return playlist;
    final updated = MusicPlaylist(
      id: playlist.id,
      name: playlist.name,
      trackIds: <String>[...playlist.trackIds, ...additions],
      createdAt: playlist.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: playlist.builtIn,
    );
    _playlists[index] = updated;
    changes.value++;
    return updated;
  }

  @override
  Future<MusicPlaylist> removeTrackFromPlaylist(
    String id,
    String trackId,
  ) async {
    final index = _playlists.indexWhere((playlist) => playlist.id == id);
    if (index < 0) throw StateError('歌单不存在');
    final playlist = _playlists[index];
    if (!playlist.trackIds.contains(trackId)) return playlist;
    final updated = MusicPlaylist(
      id: playlist.id,
      name: playlist.name,
      trackIds: <String>[
        for (final item in playlist.trackIds)
          if (item != trackId) item,
      ],
      createdAt: playlist.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: playlist.builtIn,
    );
    _playlists[index] = updated;
    changes.value++;
    return updated;
  }

  @override
  Future<MusicPlaylist> reorderPlaylist(
    String id,
    int oldIndex,
    int newIndex,
  ) async {
    final index = _playlists.indexWhere((playlist) => playlist.id == id);
    if (index < 0) throw StateError('歌单不存在');
    final playlist = _playlists[index];
    final length = playlist.trackIds.length;
    if (length < 2) return playlist;
    final oldI = oldIndex.clamp(0, length - 1);
    var newI = newIndex.clamp(0, length);
    if (newI > oldI) newI -= 1;
    newI = newI.clamp(0, length - 1);
    final list = List<String>.of(playlist.trackIds);
    final item = list.removeAt(oldI);
    list.insert(newI, item);
    if (listEquals(list, playlist.trackIds)) return playlist;
    final updated = MusicPlaylist(
      id: playlist.id,
      name: playlist.name,
      trackIds: list,
      createdAt: playlist.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: playlist.builtIn,
    );
    _playlists[index] = updated;
    changes.value++;
    return updated;
  }

  @override
  Future<bool> toggleFavorite(String trackId) async {
    toggleFavoriteCalls.add(trackId);
    final error = toggleFavoriteError;
    if (error != null) throw error;
    if (trackById(trackId) == null) return false;
    var index = _playlists.indexWhere(
      (playlist) => playlist.id == MusicLibraryStore.favoritesPlaylistId,
    );
    if (index < 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      _playlists.insert(
        0,
        MusicPlaylist(
          id: MusicLibraryStore.favoritesPlaylistId,
          name: '',
          trackIds: const <String>[],
          createdAt: now,
          updatedAt: now,
          builtIn: true,
        ),
      );
      index = 0;
    }
    final favorites = _playlists[index];
    final now = DateTime.now().millisecondsSinceEpoch;
    final bool nowFavorite;
    final List<String> nextIds;
    if (favorites.trackIds.contains(trackId)) {
      nextIds = <String>[
        for (final item in favorites.trackIds)
          if (item != trackId) item,
      ];
      nowFavorite = false;
    } else {
      nextIds = <String>[...favorites.trackIds, trackId];
      nowFavorite = true;
    }
    _playlists[index] = MusicPlaylist(
      id: favorites.id,
      name: '',
      trackIds: nextIds,
      createdAt: favorites.createdAt,
      updatedAt: now,
      builtIn: true,
    );
    changes.value++;
    return nowFavorite;
  }

  @override
  Future<MusicImportResult> importSources(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
    void Function(String name, int copiedBytes, int totalBytes)? onFileProgress,
  }) async {
    batches.add(List<MusicImportSource>.of(sources));
    lastOnProgress = onProgress;
    lastOnFileProgress = onFileProgress;
    final gate = importGate;
    if (gate != null) await gate.future;
    final error = importError;
    if (error != null) throw error;
    return nextResult;
  }

  @override
  Future<void> remove(MusicTrack track) async {
    removeCalls++;
    _tracks.removeWhere((item) => item.id == track.id);
    _recentIds.removeWhere((id) => id == track.id);
    for (var i = 0; i < _playlists.length; i++) {
      final playlist = _playlists[i];
      if (!playlist.trackIds.contains(track.id)) continue;
      _playlists[i] = MusicPlaylist(
        id: playlist.id,
        name: playlist.name,
        trackIds: <String>[
          for (final item in playlist.trackIds)
            if (item != track.id) item,
        ],
        createdAt: playlist.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        builtIn: playlist.builtIn,
      );
    }
    changes.value++;
  }

  Map<String, dynamic>? _lyricsStyleConfig;
  Map<String, dynamic>? _playerBackgroundConfig;
  final List<({List<int> bytes, String extension})> savedBackgroundImages =
      <({List<int> bytes, String extension})>[];
  String? nextBackgroundPath;

  @override
  Map<String, dynamic>? lyricsStyleConfig() => _lyricsStyleConfig == null
      ? null
      : Map<String, dynamic>.of(_lyricsStyleConfig!);

  @override
  Future<void> saveLyricsStyleConfig(Map<String, dynamic> config) async {
    _lyricsStyleConfig = Map<String, dynamic>.of(config);
  }

  @override
  Map<String, dynamic>? playerBackgroundConfig() =>
      _playerBackgroundConfig == null
      ? null
      : Map<String, dynamic>.of(_playerBackgroundConfig!);

  @override
  Future<void> savePlayerBackgroundConfig(Map<String, dynamic> config) async {
    _playerBackgroundConfig = Map<String, dynamic>.of(config);
  }

  @override
  Future<String?> saveBackgroundImage(List<int> bytes, String extension) async {
    savedBackgroundImages.add((
      bytes: List<int>.of(bytes),
      extension: extension,
    ));
    return nextBackgroundPath;
  }

  Map<String, dynamic>? _playbackStyleConfig;

  @override
  Map<String, dynamic>? playbackStyleConfig() => _playbackStyleConfig == null
      ? null
      : Map<String, dynamic>.of(_playbackStyleConfig!);

  @override
  Future<void> savePlaybackStyleConfig(Map<String, dynamic> config) async {
    _playbackStyleConfig = Map<String, dynamic>.of(config);
  }

  @override
  List<String> recentPlayedIds() => List<String>.unmodifiable(_recentIds);

  @override
  Future<void> recordRecentPlayed(String trackId) async {
    final id = trackId.trim();
    if (id.isEmpty) return;
    if (_recentIds.isNotEmpty && _recentIds.first == id) return;
    _recentIds.remove(id);
    _recentIds.insert(0, id);
    if (_recentIds.length > MusicLibraryStore.recentPlayedLimit) {
      _recentIds.removeRange(
        MusicLibraryStore.recentPlayedLimit,
        _recentIds.length,
      );
    }
    changes.value++;
  }

  bool failClearRecent = false;

  @override
  Future<bool> clearRecentPlayed() async {
    if (failClearRecent) return false;
    if (_recentIds.isNotEmpty) {
      _recentIds.clear();
      changes.value++;
    }
    return true;
  }
}

/// In-memory [MusicImagePicker] double for the full-screen page's custom
/// background flow; never touches platform channels.
class _FakeImagePicker implements MusicImagePicker {
  MusicImagePick? pick;
  Object? error;
  int pickCalls = 0;
  final List<String?> chooserTitles = <String?>[];

  @override
  Future<MusicImagePick?> pickImage({String? chooserTitle}) async {
    pickCalls++;
    chooserTitles.add(chooserTitle);
    final error = this.error;
    if (error != null) throw error;
    return pick;
  }
}

/// Controllable picker double; records every contract call.
/// No-op desktop lyrics double so page tests never touch real channels.
class _FakeDesktopLyrics implements MusicDesktopLyrics {
  _FakeDesktopLyrics({
    bool initialEnabled = false,
    MusicDesktopLyricsMode initialMode = MusicDesktopLyricsMode.panel,
  }) : enabled = ValueNotifier<bool>(initialEnabled),
       mode = ValueNotifier<MusicDesktopLyricsMode>(initialMode);

  @override
  final ValueNotifier<bool> enabled;

  @override
  final ValueNotifier<MusicDesktopLyricsMode> mode;

  int attachCalls = 0;
  int toggleCalls = 0;
  int enableAfterPermissionCalls = 0;
  int disableCalls = 0;
  int disposeCalls = 0;
  final List<MusicDesktopLyricsMode> setDisplayModeCalls =
      <MusicDesktopLyricsMode>[];
  MusicDesktopLyricsOutcome toggleOutcome = MusicDesktopLyricsOutcome.enabled;
  MusicDesktopLyricsOutcome? setDisplayModeOutcome;
  Object? setDisplayModeError;
  bool _disposed = false;

  void setEnabled(bool value) => enabled.value = value;

  void setMode(MusicDesktopLyricsMode value) => mode.value = value;

  @override
  Future<void> attach() async {
    attachCalls++;
  }

  @override
  Future<MusicDesktopLyricsOutcome> toggle() async {
    toggleCalls++;
    final outcome = toggleOutcome;
    if (outcome == MusicDesktopLyricsOutcome.enabled) {
      enabled.value = true;
    } else if (outcome == MusicDesktopLyricsOutcome.disabled) {
      enabled.value = false;
    }
    return outcome;
  }

  @override
  Future<MusicDesktopLyricsOutcome> setDisplayMode(
    MusicDesktopLyricsMode mode,
  ) async {
    setDisplayModeCalls.add(mode);
    final error = setDisplayModeError;
    if (error != null) throw error;
    if (_disposed) return MusicDesktopLyricsOutcome.failed;
    this.mode.value = mode;
    final outcome =
        setDisplayModeOutcome ??
        (enabled.value
            ? MusicDesktopLyricsOutcome.enabled
            : MusicDesktopLyricsOutcome.disabled);
    if (outcome == MusicDesktopLyricsOutcome.enabled) {
      enabled.value = true;
    } else if (outcome == MusicDesktopLyricsOutcome.failed ||
        outcome == MusicDesktopLyricsOutcome.permissionDenied ||
        outcome == MusicDesktopLyricsOutcome.disabled) {
      enabled.value = false;
    }
    return outcome;
  }

  @override
  Future<MusicDesktopLyricsOutcome> enableAfterPermission() async {
    enableAfterPermissionCalls++;
    enabled.value = true;
    return MusicDesktopLyricsOutcome.enabled;
  }

  @override
  Future<void> disable() async {
    disableCalls++;
    enabled.value = false;
  }

  @override
  void dispose() {
    disposeCalls++;
    if (_disposed) return;
    _disposed = true;
    enabled.dispose();
    mode.dispose();
  }
}

class _FakePicker implements MusicPicker {
  MusicPickOutcome outcome = const MusicPickOutcome(cancelled: true);
  Object? pickError;
  Completer<MusicPickOutcome>? pendingPick;
  StreamController<MusicImportProgress>? _progress;
  int pickCalls = 0;
  final List<String?> chooserTitles = <String?>[];
  int cancelCalls = 0;
  final List<List<MusicPickedFile>> discarded = <List<MusicPickedFile>>[];

  StreamController<MusicImportProgress> _controller() =>
      _progress ??= StreamController<MusicImportProgress>.broadcast();

  void emit(MusicImportProgress progress) => _controller().add(progress);

  Future<void> close() async {
    await _progress?.close();
  }

  @override
  Stream<MusicImportProgress> get progress => _controller().stream;

  @override
  Future<MusicPickOutcome> pickAudio({String? chooserTitle}) async {
    pickCalls++;
    chooserTitles.add(chooserTitle);
    final pending = pendingPick;
    if (pending != null) return pending.future;
    final error = pickError;
    if (error != null) throw error;
    return outcome;
  }

  @override
  Future<void> cancelCurrent() async {
    cancelCalls++;
  }

  @override
  Future<void> discardStaged(Iterable<MusicPickedFile> files) async {
    discarded.add(List<MusicPickedFile>.of(files));
  }

  MusicLyricsPick? lyricsPick;
  Object? lyricsPickError;
  Completer<MusicLyricsPick?>? pendingLyricsPick;
  int lyricsPickCalls = 0;
  final List<String?> lyricsChooserTitles = <String?>[];

  @override
  Future<MusicLyricsPick?> pickLyrics({String? chooserTitle}) async {
    lyricsPickCalls++;
    lyricsChooserTitles.add(chooserTitle);
    final pending = pendingLyricsPick;
    if (pending != null) return pending.future;
    final error = lyricsPickError;
    if (error != null) throw error;
    return lyricsPick;
  }
}

/// In-memory [MusicLyricsStore] double; never touches Hive or real files.
class _FakeLyricsStore implements MusicLyricsStore {
  _FakeLyricsStore({Map<String, LrcDocument>? documents})
    : _documents = <String, LrcDocument>{...?documents};

  final Map<String, LrcDocument> _documents;

  @override
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final List<String> loadCalls = <String>[];
  final List<({String trackId, List<int> bytes})> attached =
      <({String trackId, List<int> bytes})>[];

  @override
  Future<LrcDocument?> load(MusicTrack track) async {
    loadCalls.add(track.id);
    return _documents[track.id];
  }

  @override
  Future<MusicTrack?> attachBytes(MusicTrack track, List<int> bytes) async {
    attached.add((trackId: track.id, bytes: List<int>.of(bytes)));
    final document = LrcParser.parseBytes(bytes);
    if (document.isEmpty) return null;
    _documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> attachText(MusicTrack track, String text) async {
    final document = LrcParser.parse(text);
    if (document.isEmpty) return null;
    _documents[track.id] = document;
    changes.value++;
    return track;
  }

  @override
  Future<MusicTrack?> importSidecar(MusicTrack track, String lrcPath) async =>
      null;

  @override
  void invalidate(String trackId) {
    _documents.remove(trackId);
    changes.value++;
  }

  @override
  void dispose() {
    changes.dispose();
  }
}

/// In-memory [MusicAudioFx] double; never touches real channels or Hive.
class _FakeAudioFx implements MusicAudioFx {
  _FakeAudioFx({
    EqualizerState initial = const EqualizerState(available: false),
  }) : state = ValueNotifier<EqualizerState>(initial);

  @override
  final ValueNotifier<EqualizerState> state;

  EqualizerState loadResult = const EqualizerState(available: false);
  Object? loadError;
  Completer<void>? loadGate;
  int loadCalls = 0;

  final List<String> applyPresetCalls = <String>[];
  final List<({int index, int levelMb})> setBandLevelCalls =
      <({int index, int levelMb})>[];
  final List<bool> setEnabledCalls = <bool>[];
  int resetCalls = 0;
  int attachSessionCalls = 0;
  int detachCalls = 0;
  bool disposed = false;

  @override
  Future<EqualizerState> load() async {
    loadCalls++;
    final gate = loadGate;
    if (gate != null) await gate.future;
    final error = loadError;
    if (error != null) throw error;
    state.value = loadResult;
    return state.value;
  }

  /// 按频段位置对齐的当前增益：长度匹配用原列表，否则按预设补齐。
  List<int> _currentLevels(EqualizerState current) {
    if (current.bands.isEmpty) return const <int>[];
    if (current.config.levelsMb.length == current.bands.length) {
      return List<int>.of(current.config.levelsMb);
    }
    if (current.config.presetId == 'custom') {
      return List<int>.filled(current.bands.length, 0);
    }
    final fill = current.config.presetId == 'flat' ? 0 : 300;
    return List<int>.filled(current.bands.length, fill);
  }

  void _publish(EqualizerState next) {
    state.value = next;
    // 真实服务会持久化并让后续 load 返回当前配置；fake 同步镜像该语义。
    loadResult = next;
  }

  @override
  Future<EqualizerState> applyPreset(String presetId) async {
    applyPresetCalls.add(presetId);
    final current = state.value;
    final List<int> levels;
    if (presetId == 'flat') {
      levels = List<int>.filled(current.bands.length, 0);
    } else if (presetId == 'custom') {
      levels = _currentLevels(current);
    } else {
      levels = List<int>.filled(current.bands.length, 300);
    }
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: true,
          presetId: presetId,
          levelsMb: levels,
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> setBandLevel(int bandIndex, int levelMb) async {
    setBandLevelCalls.add((index: bandIndex, levelMb: levelMb));
    final current = state.value;
    if (bandIndex < 0 || bandIndex >= current.bands.length) return current;
    final band = current.bands[bandIndex];
    final clamped = levelMb.clamp(band.minMb, band.maxMb).toInt();
    final levels = _currentLevels(current);
    levels[bandIndex] = clamped;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: current.config.enabled,
          presetId: 'custom',
          levelsMb: levels,
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> setEnabled(bool enabled) async {
    setEnabledCalls.add(enabled);
    final current = state.value;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: enabled,
          presetId: current.config.presetId,
          levelsMb: _currentLevels(current),
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<EqualizerState> reset() async {
    resetCalls++;
    final current = state.value;
    _publish(
      current.copyWith(
        config: EqualizerConfig(
          enabled: false,
          presetId: 'flat',
          levelsMb: List<int>.filled(current.bands.length, 0),
        ),
      ),
    );
    return state.value;
  }

  @override
  Future<void> attachSession() async {
    attachSessionCalls++;
  }

  @override
  Future<void> detach() async {
    detachCalls++;
  }

  @override
  void dispose() {
    disposed = true;
    state.dispose();
  }
}

/// In-memory [MusicSpectrum] double; records start/stop and never touches
/// real channels.
class _FakeSpectrum implements MusicSpectrum {
  _FakeSpectrum({MusicSpectrumState initial = const MusicSpectrumState()})
    : state = ValueNotifier<MusicSpectrumState>(initial);

  @override
  final ValueNotifier<MusicSpectrumState> state;

  final List<String> calls = <String>[];
  int startCalls = 0;
  int stopCalls = 0;
  int _generation = 0;

  MusicSpectrumStartOutcome outcome = MusicSpectrumStartOutcome.started;
  Completer<MusicSpectrumStartOutcome>? startGate;

  @override
  Future<MusicSpectrumStartOutcome> start() async {
    startCalls++;
    calls.add('start');
    if (state.value.active) return MusicSpectrumStartOutcome.started;
    final gen = ++_generation;
    state.value = const MusicSpectrumState(requesting: true);
    final gate = startGate;
    final result = gate != null ? await gate.future : outcome;
    if (gen != _generation) return MusicSpectrumStartOutcome.failed;
    switch (result) {
      case MusicSpectrumStartOutcome.started:
        state.value = MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.0),
          samplingRate: 44100,
        );
      case MusicSpectrumStartOutcome.permissionDenied:
        state.value = const MusicSpectrumState(permissionDenied: true);
      case MusicSpectrumStartOutcome.unavailable:
        state.value = const MusicSpectrumState(unavailable: true);
      case MusicSpectrumStartOutcome.busy:
        state.value = const MusicSpectrumState();
      case MusicSpectrumStartOutcome.failed:
        state.value = const MusicSpectrumState();
    }
    return result;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    calls.add('stop');
    _generation++;
    state.value = const MusicSpectrumState();
  }

  @override
  void dispose() {}
}

/// In-memory [MusicPlayer] double with a current track; avoids Hive playback
/// state writes so tests stay isolated from the shared box's write queue.
class _FakePlayer extends ChangeNotifier implements MusicPlayer {
  @override
  final ValueNotifier<MusicSleepTimerState> sleepTimer =
      ValueNotifier<MusicSleepTimerState>(const MusicSleepTimerState.off());

  @override
  void setSleepTimerAfterCurrentTrack() {
    sleepTimer.value = const MusicSleepTimerState.endOfTrack();
  }

  @override
  void setSleepTimerFor(Duration duration) {
    sleepTimer.value = MusicSleepTimerState.duration(remaining: duration);
  }

  @override
  void cancelSleepTimer() {
    sleepTimer.value = const MusicSleepTimerState.off();
  }

  MusicPlaybackSettings _playbackSettings = const MusicPlaybackSettings();
  final List<MusicPlaybackSettings> playbackSettingsUpdates =
      <MusicPlaybackSettings>[];

  @override
  MusicPlaybackSettings get playbackSettings => _playbackSettings;

  @override
  Future<void> updatePlaybackSettings(MusicPlaybackSettings settings) async {
    if (settings == _playbackSettings) return;
    playbackSettingsUpdates.add(settings);
    _playbackSettings = settings;
    notifyListeners();
  }

  _FakePlayer(List<MusicTrack> tracks, {int index = 0})
    : _queue = List<MusicTrack>.of(tracks),
      _index = tracks.isEmpty ? -1 : index.clamp(0, tracks.length - 1);

  final List<MusicTrack> _queue;
  int _index;
  Duration _position = Duration.zero;
  bool _playing = false;

  @override
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  void _syncPositionTick() {
    if (positionTick.value != _position) {
      positionTick.value = _position;
    }
  }

  @override
  MusicTrack? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;

  @override
  List<MusicTrack> get queue => List<MusicTrack>.unmodifiable(_queue);

  @override
  bool get playing => _playing;

  @override
  bool get hasPrevious => _index > 0;

  @override
  bool get hasNext => _index >= 0 && _index + 1 < _queue.length;

  @override
  Duration get position => _position;

  @override
  Duration get duration {
    final track = current;
    if (track == null || track.durationMs <= 0) return Duration.zero;
    return Duration(milliseconds: track.durationMs);
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    _queue
      ..clear()
      ..addAll(tracks);
    _index = tracks.isEmpty ? -1 : index.clamp(0, tracks.length - 1);
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> toggle() async {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> previous() async {
    if (!hasPrevious) return;
    _index--;
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> next() async {
    if (!hasNext) return;
    _index++;
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position < Duration.zero ? Duration.zero : position;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _position = Duration.zero;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> stopIfTrack(String id) async {
    _queue.removeWhere((track) => track.id == id);
    if (_index >= _queue.length) _index = _queue.length - 1;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDir;
  late _FakePicker picker;
  late _FakeStore store;

  setUpAll(() async {
    hiveDir = await Directory.systemTemp.createTemp('fqapp-music-page-');
    Hive.init(hiveDir.path);
    // Open the singleton's box outside the widget test's fake-async zone:
    // MusicPlayer.restore() reads the singleton store's playback state.
    await MusicLibraryStore.instance.warmUp();
  });

  tearDownAll(() async {
    try {
      await Hive.close().timeout(
        const Duration(seconds: 2),
        onTimeout: () => <void>[],
      );
    } catch (_) {}
    await deleteTempDir(hiveDir);
  });

  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    shellDockHidden.value = false;
    picker = _FakePicker();
    store = _FakeStore();
  });

  tearDown(() async {
    shellDockHidden.value = false;
    await picker.close();
  });

  Map<String, dynamic> trackMap({
    required String id,
    required String title,
    required String filePath,
    String artist = '',
    String album = '',
    String? sourceName,
    int? sizeBytes,
    int addedAt = 0,
    int durationMs = 0,
  }) => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'filePath': filePath,
    'sourceName': sourceName ?? p.basename(filePath),
    'sizeBytes': sizeBytes ?? File(filePath).lengthSync(),
    'addedAt': addedAt,
    'durationMs': durationMs,
  };

  MusicTrack trackFromMap(Map<String, dynamic> map) => MusicTrack.fromMap(map)!;

  File audioFile(String name, {List<int> bytes = const [1, 2, 3, 4]}) {
    final dir = Directory(p.join(hiveDir.path, 'media'))
      ..createSync(recursive: true);
    final file = File(p.join(dir.path, name));
    file.writeAsBytesSync(bytes, flush: true);
    return file;
  }

  MusicPickedFile picked(String name, {String token = 'tok'}) =>
      MusicPickedFile(
        token: token,
        name: name,
        stagedPath: p.join(hiveDir.path, 'stage', name),
        sizeBytes: 4,
      );

  Future<void> mountPage(
    WidgetTester tester, {
    MusicPlayer? player,
    MusicLibraryStore? customStore,
    _FakePicker? customPicker,
    MusicLyricsStore? lyricsStore,
    MusicAudioFx? audioFx,
    MusicSpectrum? spectrum,
    MusicAppearanceStore? appearance,
    MusicImagePicker? imagePicker,
    MusicDesktopLyrics? desktopLyrics,
    ValueListenable<bool>? dockHidden,
    bool embeddedInShell = false,
    EdgeInsets? mediaPadding,
    EdgeInsets? mediaViewPadding,
    EdgeInsets? mediaViewInsets,
    bool consumeViewInsets = false,
    double textScale = 1.0,
    Locale? locale,
  }) async {
    final page = MusicLibraryPage(
      embeddedInShell: embeddedInShell,
      picker: customPicker ?? picker,
      store: customStore ?? store,
      player: player ?? MusicPlayer.forTesting(),
      lyricsStore: lyricsStore,
      audioFx: audioFx,
      spectrum: spectrum,
      appearance: appearance,
      imagePicker: imagePicker ?? _FakeImagePicker(),
      desktopLyrics: desktopLyrics ?? _FakeDesktopLyrics(),
      dockHidden: dockHidden,
    );
    Widget home = page;
    if (mediaPadding != null ||
        mediaViewPadding != null ||
        mediaViewInsets != null) {
      final inner = home;
      home = Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: mediaPadding,
            viewPadding: mediaViewPadding,
            viewInsets: mediaViewInsets,
          ),
          child: inner,
        ),
      );
    }
    if (consumeViewInsets) {
      final inner = home;
      home = Builder(
        builder: (context) => MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: inner,
        ),
      );
    }
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(_app(home, textScale: textScale, locale: locale));
    await tester.pumpAndSettle();
  }

  Future<void> unmountPage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  /// Pumps fake frames while giving real file/box/plugin I/O event-loop turns.
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    String? reason,
    int attempts = 200,
  }) async {
    for (var i = 0; i < attempts; i++) {
      if (condition()) {
        await tester.pump();
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    if (condition()) {
      await tester.pump();
      return;
    }
    fail(reason ?? 'Condition was not met after $attempts attempts');
  }

  /// Waits until an import run finished (picker.discarded got a new entry and
  /// the plus button is back), giving real I/O/microtask turns via runAsync.
  Future<void> waitForImportIdle(
    WidgetTester tester, {
    required int discardedCount,
  }) async {
    await pumpUntil(
      tester,
      () =>
          picker.discarded.length >= discardedCount &&
          find.byKey(const ValueKey('music-import')).evaluate().isNotEmpty,
      reason: 'import should finish and restore the plus action',
    );
    await tester.pumpAndSettle();
  }

  group('mergeImportProgress', () {
    test('weights native copy 0-60% and store import 60-100%', () {
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(stage: MusicImportStage.picking),
        ).fraction,
        isNull,
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(
            stage: MusicImportStage.copying,
            copiedBytes: 50,
            totalBytes: 100,
          ),
        ).fraction,
        closeTo(0.3, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(
            stage: MusicImportStage.copying,
            copiedBytes: 50,
            totalBytes: 100,
          ),
          store: const MusicImportProgress(
            stage: MusicImportStage.importing,
            done: 1,
            total: 2,
          ),
        ).fraction,
        closeTo(0.8, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(),
          store: const MusicImportProgress(
            stage: MusicImportStage.importing,
            done: 0,
            total: 2,
            copiedBytes: 50,
            totalBytes: 100,
          ),
        ).fraction,
        closeTo(0.7, 1e-9),
      );
      expect(
        mergeImportProgress(
          copy: const MusicImportProgress(),
          store: const MusicImportProgress(
            stage: MusicImportStage.done,
            done: 2,
            total: 2,
          ),
        ).fraction,
        1.0,
      );
      // MusicImportProgress.fraction contract.
      expect(
        const MusicImportProgress(
          stage: MusicImportStage.importing,
          done: 1,
          total: 2,
        ).fraction,
        0.5,
      );
      expect(
        const MusicImportProgress(
          stage: MusicImportStage.copying,
          copiedBytes: 10,
          totalBytes: 0,
        ).fraction,
        isNull,
      );
      expect(
        const MusicImportProgress(copiedBytes: 200, totalBytes: 100).fraction,
        1.0,
      );
    });
  });

  testWidgets('空曲库显示引导文案、导入入口与标题', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mountPage(tester);

    expect(find.text('本地音乐'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byTooltip('导入音频'), findsOneWidget);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '导入音频'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-play-toggle')), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('曲目列表渲染标题、副标题、时长与删除按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final first = audioFile('first.mp3');
    final second = audioFile('second.m4a');
    final third = audioFile('third.flac');
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 't1',
            title: '夜曲',
            artist: '周杰伦',
            album: '十一月的萧邦',
            filePath: first.path,
            addedAt: 1,
            durationMs: 65000,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 't2',
            title: '无标签纯音乐',
            filePath: second.path,
            addedAt: 2,
            durationMs: 0,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 't3',
            title: '只有歌手',
            artist: '久石让',
            filePath: third.path,
            addedAt: 3,
            durationMs: 5000,
          ),
        ),
      ],
    );
    await mountPage(tester);

    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('无标签纯音乐'), findsOneWidget);
    expect(find.text('只有歌手'), findsOneWidget);

    // 副标题：artist · album，空时隐藏。
    expect(find.text('周杰伦 · 十一月的萧邦'), findsOneWidget);
    expect(find.text('久石让'), findsOneWidget);
    final unbrandedTexts = find.descendant(
      of: find.byKey(const ValueKey('music-track-t2')),
      matching: find.byType(Text),
    );
    expect(unbrandedTexts, findsOneWidget);

    // 时长：有 durationMs 才显示；65000ms → 01:05，5000ms → 00:05。
    expect(find.text('01:05'), findsOneWidget);
    expect(find.text('00:05'), findsOneWidget);
    expect(find.text('00:00'), findsNothing);

    for (final id in ['t1', 't2', 't3']) {
      final row = find.byKey(ValueKey('music-track-$id'));
      expect(row, findsOneWidget);
      expect(tester.widget<InkWell>(row).onTap, isNotNull);
      final delete = find.byKey(ValueKey('music-delete-$id'));
      expect(delete, findsOneWidget);
      final deleteButton = tester.widget<IconButton>(delete);
      expect(deleteButton.tooltip, '删除');
      expect(deleteButton.onPressed, isNotNull);
    }

    // addedAt 升序排列。
    final firstY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t1')))
        .dy;
    final secondY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t2')))
        .dy;
    final thirdY = tester
        .getTopLeft(find.byKey(const ValueKey('music-track-t3')))
        .dy;
    expect(firstY, lessThan(secondY));
    expect(secondY, lessThan(thirdY));

    expect(find.byKey(const ValueKey('music-play-toggle')), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('超长标题与超长时长在窄屏与 Windows 宽屏下都不溢出', (tester) async {
    final file = audioFile('long.mp3');
    final longTitle = '很长的歌曲标题' * 12;
    final longArtist = '很长的歌手名' * 8;
    final longAlbum = '很长的专辑名' * 8;
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 'long',
            title: longTitle,
            artist: longArtist,
            album: longAlbum,
            filePath: file.path,
            addedAt: 1,
            durationMs: 360000000,
          ),
        ),
      ],
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final configurations = <(TargetPlatform, Size)>[
      (TargetPlatform.android, const Size(390, 844)),
      (TargetPlatform.windows, const Size(1280, 800)),
    ];
    for (final (platform, size) in configurations) {
      debugDefaultTargetPlatformOverride = platform;
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: MusicPlayer.forTesting(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(longTitle), findsOneWidget);
      expect(find.text('$longArtist · $longAlbum'), findsOneWidget);
      expect(find.text('6000:00'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-long')), findsOneWidget);

      final title = tester.widget<Text>(find.text(longTitle));
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final subtitle = tester.widget<Text>(
        find.text('$longArtist · $longAlbum'),
      );
      expect(subtitle.maxLines, 1);
      expect(subtitle.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);

      await unmountPage(tester);
    }
  });

  testWidgets('取消选择文件时不导入也不报错，且空态按钮同样接线', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(picker.pickCalls, 1);
    expect(picker.chooserTitles, ['导入']);
    expect(store.batches, isEmpty);
    expect(picker.discarded, hasLength(1));
    expect(picker.discarded.single, isEmpty);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // 空状态里的「导入音频」按钮也走同一套选择流程。
    await tester.tap(find.widgetWithText(FilledButton, '导入音频'));
    await waitForImportIdle(tester, discardedCount: 2);
    expect(picker.pickCalls, 2);
    expect(picker.chooserTitles, ['导入', '导入']);
    expect(picker.discarded, hasLength(2));
    expect(store.batches, isEmpty);
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('重复导入已存在的同文件提示没有新增音频', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final existing = audioFile('existing.mp3');
    store = _FakeStore(
      tracks: [
        trackFromMap(
          trackMap(
            id: 'existing',
            title: '已存在',
            filePath: existing.path,
            sourceName: '01 夜曲.mp3',
            sizeBytes: 3,
            addedAt: 1,
            durationMs: 3000,
          ),
        ),
      ],
    )..nextResult = const MusicImportResult(imported: 0, skipped: 1);
    final staged = picked('01 夜曲.mp3', token: 'tok-dup');
    picker.outcome = MusicPickOutcome(files: [staged]);
    await mountPage(tester);
    final changesBefore = store.changes.value;

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(find.text('没有新增音频'), findsOneWidget);
    expect(store.tracks(), hasLength(1));
    expect(store.trackById('existing'), isNotNull);
    expect(store.changes.value, changesBefore);
    expect(find.text('已存在'), findsOneWidget);
    expect(find.text('00:03'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-track-existing')), findsOneWidget);
    expect(store.batches, hasLength(1));
    expect(store.batches.single.single.name, '01 夜曲.mp3');
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      '01 夜曲.mp3',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  for (final code in const [
    'PICKER_UNAVAILABLE',
    'PICKER_BUSY',
    'NO_ACTIVITY',
  ]) {
    testWidgets('文件选择器失败 $code 时提示无法打开文件选择器', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      picker.pickError = PlatformException(code: code);
      await mountPage(tester);
      final changesBefore = store.changes.value;

      await tester.tap(find.byKey(const ValueKey('music-import')));
      await waitForImportIdle(tester, discardedCount: 1);

      expect(
        find.text('无法打开文件选择器'),
        findsOneWidget,
        reason: 'code $code should map to picker failure text',
      );
      expect(picker.pickCalls, 1);
      expect(store.batches, isEmpty);
      expect(picker.discarded, hasLength(1));
      expect(picker.discarded.single, isEmpty);
      expect(find.text(_emptyMessage), findsOneWidget);
      expect(store.tracks(), isEmpty);
      expect(store.changes.value, changesBefore);
      expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });
  }

  testWidgets('不支持的格式给出拒绝提示且不发送给 store', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    picker.outcome = const MusicPickOutcome(
      rejected: [
        MusicRejectedFile(name: 'old.ape', reason: 'unsupported'),
        MusicRejectedFile(name: 'radio.wma', reason: 'unsupported'),
        MusicRejectedFile(name: 'huge.flac', reason: 'too_large'),
        MusicRejectedFile(name: 'broken.mp3', reason: 'read_failed'),
      ],
    );
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(store.batches, isEmpty);
    expect(find.textContaining('2 个文件格式不支持'), findsOneWidget);
    expect(find.textContaining('不支持的格式：old.ape, radio.wma'), findsOneWidget);
    expect(find.textContaining('「huge.flac」过大，已跳过'), findsOneWidget);
    expect(find.textContaining('无法读取「broken.mp3」'), findsOneWidget);
    expect(picker.discarded, hasLength(1));
    expect(picker.discarded.single, isEmpty);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('导入中显示进度条并随 picker 与 store 进度推进', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<MusicPickOutcome>();
    picker.pendingPick = pending;
    store.importGate = Completer<void>();
    store.nextResult = const MusicImportResult(imported: 1, skipped: 0);
    final staged = picked('01 - 长歌.flac', token: 'tok-progress');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await tester.pump();
    await tester.pump();

    // Picking stage: cancel button replaces plus, progress is indeterminate.
    expect(picker.chooserTitles, ['导入']);
    expect(find.byKey(const ValueKey('music-import')), findsNothing);
    expect(find.byKey(const ValueKey('music-import-cancel')), findsOneWidget);
    expect(find.byTooltip('取消导入'), findsOneWidget);
    var bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNull);

    // Native copy progress: first file 50/100 bytes, 2 files total
    // -> 0.6 * ((0 + 0.5) / 2) = 0.15.
    picker.emit(
      const MusicImportProgress(
        stage: MusicImportStage.copying,
        copiedBytes: 50,
        totalBytes: 100,
        done: 0,
        total: 2,
      ),
    );
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.15, 1e-9));

    // Unknown byte total -> indeterminate.
    picker.emit(
      const MusicImportProgress(
        stage: MusicImportStage.copying,
        done: 0,
        total: 2,
      ),
    );
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNull);

    // Finish picking; store import begins and blocks on the gate.
    pending.complete(MusicPickOutcome(files: [staged]));
    await pumpUntil(tester, () => store.batches.isNotEmpty);
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.6, 1e-9));

    // Byte progress within the first of one file -> 0.6 + 0.4 * 0.5 = 0.8.
    store.lastOnFileProgress!.call('01 - 长歌.flac', 50, 100);
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.8, 1e-9));

    // File count progress 1/1 -> 1.0.
    store.lastOnProgress!.call(1, 1);
    await tester.pump();
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(1.0, 1e-9));

    store.importGate!.complete();
    await pumpUntil(tester, () => find.text('已导入 1 首').evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    expect(find.text('已导入 1 首'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(picker.discarded.single.map((file) => file.token).toList(), [
      'tok-progress',
    ]);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('导入中取消按钮调用 cancelCurrent 并在结束时复位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = Completer<MusicPickOutcome>();
    picker.pendingPick = pending;
    final staged = picked('half.flac', token: 'tok-cancel');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await tester.pump();
    await tester.pump();
    final cancel = find.byKey(const ValueKey('music-import-cancel'));
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await tester.pump();
    expect(picker.cancelCalls, 1);

    // Native already finished one file before honouring the cancel.
    pending.complete(MusicPickOutcome(files: [staged], cancelled: true));
    await pumpUntil(
      tester,
      () =>
          find.textContaining('已取消，已导入 1 首').evaluate().isNotEmpty &&
          find.byKey(const ValueKey('music-import')).evaluate().isNotEmpty,
    );
    await tester.pumpAndSettle();

    expect(store.batches, hasLength(1));
    expect(find.textContaining('已导入 1 首'), findsOneWidget);
    expect(find.textContaining('已取消，已导入 1 首'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      'half.flac',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('store 失败时提示导入失败并清理暂存文件', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final staged = picked('broken.flac', token: 'tok-fail');
    picker.outcome = MusicPickOutcome(files: [staged]);
    store.importError = StateError('disk unavailable');
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(store.batches, hasLength(1));
    expect(find.textContaining('导入失败：'), findsOneWidget);
    expect(find.textContaining('disk unavailable'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.token).toList(), [
      'tok-fail',
    ]);
    expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  testWidgets('store 返回的失败归因汇总进提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final staged = picked('ok.mp3', token: 'tok-summary');
    picker.outcome = MusicPickOutcome(files: [staged]);
    store.nextResult = const MusicImportResult(
      imported: 1,
      skipped: 3,
      failures: [
        MusicImportFailure(name: 'bad.ape', reason: 'unsupported'),
        MusicImportFailure(name: 'less.flac', reason: 'storage'),
        MusicImportFailure(name: 'broken.mp3', reason: 'read_failed'),
      ],
    );
    await mountPage(tester);

    await tester.tap(find.byKey(const ValueKey('music-import')));
    await waitForImportIdle(tester, discardedCount: 1);

    expect(find.textContaining('已导入 1 首，跳过 3 个'), findsOneWidget);
    expect(find.textContaining('不支持的格式：bad.ape'), findsOneWidget);
    expect(find.textContaining('存储空间不足或文件过大'), findsOneWidget);
    expect(find.textContaining('无法读取「broken.mp3」'), findsOneWidget);
    expect(picker.discarded.single.map((file) => file.name).toList(), [
      'ok.mp3',
    ]);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);
  });

  group('当前曲目行的高亮语义（§5.4）', () {
    Semantics rowSemantics(WidgetTester tester, String id) =>
        tester.widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(ValueKey('music-track-$id')),
                matching: find.byType(Semantics),
              )
              .first,
        );

    testWidgets('restored current track is selected, bold and accented', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final firstFile = audioFile('highlight-first.mp3');
      final secondFile = audioFile('highlight-second.mp3');
      final tracks = [
        trackFromMap(
          trackMap(
            id: 'h1',
            title: '第一首',
            filePath: firstFile.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        ),
        trackFromMap(
          trackMap(
            id: 'h2',
            title: '当前曲',
            filePath: secondFile.path,
            addedAt: 2,
            durationMs: 90000,
          ),
        ),
      ];
      store = _FakeStore(tracks: tracks);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final player = MusicPlayer.forTesting();

      await tester.runAsync(() async {
        await box.putAll({
          'track:h1': tracks[0].toMap(),
          'track:h2': tracks[1].toMap(),
          'state:playback': {
            'queueIds': ['h1', 'h2'],
            'index': 1,
            'positionMs': 0,
          },
        });
      });
      try {
        await mountPage(tester, player: player);
        await tester.pumpAndSettle();
        expect(player.current?.id, 'h2');

        final context = tester.element(find.byType(MusicLibraryPage));
        final palette = HomePalette.of(context);

        final activeSemantics = rowSemantics(tester, 'h2');
        expect(activeSemantics.properties.selected, isTrue);
        expect(activeSemantics.properties.button, isTrue);
        // 标题由子树 Text 提供，避免 TalkBack 重复朗读。
        expect(activeSemantics.properties.label, isNull);
        expect(rowSemantics(tester, 'h1').properties.selected, isFalse);

        // Paused/restored track keeps the active highlight but uses the
        // paused headphones glyph rather than the playing waveform.
        final activeRow = find.byKey(const ValueKey('music-track-h2'));
        final activeTitle = tester.widget<Text>(
          find.descendant(of: activeRow, matching: find.text('当前曲')),
        );
        expect(activeTitle.style?.fontWeight, FontWeight.w600);
        expect(activeTitle.style?.color, palette.accentFill);
        final inactiveRow = find.byKey(const ValueKey('music-track-h1'));
        final inactiveTitle = tester.widget<Text>(
          find.descendant(of: inactiveRow, matching: find.text('第一首')),
        );
        expect(inactiveTitle.style?.fontWeight, FontWeight.w400);
        expect(inactiveTitle.style?.color, palette.ink);
        final activeIcon = tester.widget<Icon>(
          find.descendant(
            of: activeRow,
            matching: find.byIcon(LucideIcons.headphones),
          ),
        );
        expect(activeIcon.color, palette.accentFill);
        final inactiveIcon = tester.widget<Icon>(
          find.descendant(
            of: inactiveRow,
            matching: find.byIcon(LucideIcons.headphones),
          ),
        );
        expect(inactiveIcon.color, palette.muted);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        await tester.runAsync(() async {
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
        });
      }
    });

    testWidgets('playing row switches icon to waveform and back on pause', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('highlight-playing.mp3');
      final tracks = [
        trackFromMap(
          trackMap(
            id: 'p1',
            title: '正在播放',
            filePath: file.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        ),
      ];
      store = _FakeStore(tracks: tracks);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final eventBus = StreamController<dynamic>.broadcast(sync: true);
      final host = _NativeHost(eventBus);
      PlatformChannels.invoke = host.invoke;
      PlatformChannels.events = (name) =>
          name == _eventsChannel ? eventBus.stream : const Stream.empty();
      PlatformChannels.callbacks.clear();
      NativePlayer.clearRemoteCommandHandler();
      final player = MusicPlayer.forTesting();
      await tester.runAsync(() async {
        await player.playQueue(tracks, 0);
      });
      try {
        expect(player.playing, isTrue);
        await mountPage(tester, player: player);
        await tester.pumpAndSettle();

        final row = find.byKey(const ValueKey('music-track-p1'));
        expect(row, findsOneWidget);
        expect(rowSemantics(tester, 'p1').properties.selected, isTrue);
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.audio_lines),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.headphones),
          ),
          findsNothing,
        );

        // Pause: highlight stays on the row, icon switches back to headphones.
        await tester.runAsync(() async {
          await player.pause();
        });
        await tester.pumpAndSettle();
        expect(player.playing, isFalse);
        expect(rowSemantics(tester, 'p1').properties.selected, isTrue);
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.headphones),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byIcon(LucideIcons.audio_lines),
          ),
          findsNothing,
        );
        final title = tester.widget<Text>(
          find.descendant(of: row, matching: find.text('正在播放')),
        );
        expect(title.style?.fontWeight, FontWeight.w600);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        await tester.runAsync(() async {
          try {
            await player.stop();
          } catch (_) {}
          NativePlayer.clearRemoteCommandHandler();
          PlatformChannels.invoke = null;
          PlatformChannels.events = null;
          PlatformChannels.callbacks.clear();
          if (!eventBus.isClosed) await eventBus.close();
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
        });
      }
    });
  });

  testWidgets('播放条标题区打开全屏播放页、点击歌词跳转并可关闭返回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('bar-lyrics.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'lyric1',
        title: '歌词曲',
        artist: '歌手',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    final lyricsStore = _FakeLyricsStore(
      documents: {'lyric1': LrcParser.parse('[00:01.00]第一句\n[00:05.00]第二句')},
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    try {
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: player,
            lyricsStore: lyricsStore,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.current?.id, 'lyric1');
      final openNowPlaying = find.byKey(
        const ValueKey('music-open-now-playing'),
      );
      expect(openNowPlaying, findsOneWidget);
      expect(find.byTooltip('打开播放页'), findsOneWidget);
      expect(find.byKey(const ValueKey('music-open-lyrics')), findsNothing);

      // 原有播放条按钮保持存在。
      expect(find.byKey(const ValueKey('music-play-toggle')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-previous')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-next')), findsOneWidget);

      await tester.tap(openNowPlaying);
      await tester.pumpAndSettle();
      expect(find.byType(MusicNowPlayingPage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-now-playing-page')),
        findsOneWidget,
      );
      expect(lyricsStore.loadCalls, contains('lyric1'));
      expect(
        find.byKey(const ValueKey('music-now-playing-line-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-line-1')),
        findsOneWidget,
      );
      expect(find.text('第一句'), findsOneWidget);
      expect(find.text('第二句'), findsOneWidget);

      // 点击歌词行调用 player.seek（无原生播放器时更新待播放位置）。
      await tester.tap(find.byKey(const ValueKey('music-now-playing-line-0')));
      await tester.pump();
      expect(player.position, const Duration(seconds: 1));

      // 关闭全屏页回到曲库页，播放条仍在。
      await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicNowPlayingPage), findsNothing);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-open-now-playing')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
    }
  });

  testWidgets('全屏播放页空态导入歌词后跨曲反馈在页面内可见', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('modal-feedback.mp3');
    final t1 = trackFromMap(
      trackMap(
        id: 'fb1',
        title: '当前曲',
        sourceName: '当前曲.mp3',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    final t2 = trackFromMap(
      trackMap(
        id: 'fb2',
        title: '第二首',
        sourceName: '第二首.mp3',
        filePath: file.path,
        addedAt: 2,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [t1, t2]);
    final lyricsStore = _FakeLyricsStore();
    final player = _FakePlayer([t1, t2]);
    try {
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: player,
            lyricsStore: lyricsStore,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(player.current?.id, 'fb1');
      await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicNowPlayingPage), findsOneWidget);
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-now-playing-import')),
        findsOneWidget,
      );

      // 跨曲导入（第二首非当前曲目）：反馈必须在全屏页内可见，
      // 而不是被页面挡住的底层 Scaffold SnackBar。
      picker.lyricsPick = MusicLyricsPick(
        name: '第二首.lrc',
        bytes: Uint8List.fromList(utf8.encode('[00:00.00]跨曲歌词')),
      );
      await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
      await tester.pumpAndSettle();
      expect(lyricsStore.attached, hasLength(1));
      expect(lyricsStore.attached.single.trackId, 'fb2');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('music-now-playing-page')),
          matching: find.text('歌词已导入'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-now-playing-feedback')),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(find.text('跨曲歌词'), findsNothing);

      // 导入失败同样在页面内可见。
      picker.lyricsPickError = PlatformException(
        code: 'LYRICS_TOO_LARGE',
        message: 'too big',
      );
      await tester.tap(find.byKey(const ValueKey('music-now-playing-import')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('music-now-playing-page')),
          matching: find.text('导入歌词失败：歌词文件过大'),
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
    }
  });

  testWidgets('桌面/iOS 导入音频后自动匹配同目录同名 .lrc 外挂歌词', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('fqapp-sidecar-'),
    );
    final root = Directory(p.join(temp!.path, 'library'));
    final srcDir = Directory(p.join(temp.path, 'src'))
      ..createSync(recursive: true);
    const lrcContent = '[00:01.00]同目录歌词\n[00:03.00]第二句';
    final srcMp3 = File(p.join(srcDir.path, 'sidecar_song.mp3'))
      ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
    File(p.join(srcDir.path, 'sidecar_song.lrc')).writeAsStringSync(lrcContent);
    final library = MusicLibraryStore(directoryResolver: () async => root);
    final lyricsStore = MusicLyricsStore(library: library);
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await tester.runAsync(() async {
      final keys = box.keys.toList();
      if (keys.isNotEmpty) await box.deleteAll(keys);
      await library.warmUp();
    });
    picker.outcome = MusicPickOutcome(
      files: [
        MusicPickedFile(
          token: '',
          name: 'sidecar_song.mp3',
          stagedPath: srcMp3.path,
          sizeBytes: 4,
        ),
      ],
    );
    try {
      await mountPage(
        tester,
        customStore: library,
        lyricsStore: lyricsStore,
        player: MusicPlayer.forTesting(),
      );
      await tester.tap(find.byKey(const ValueKey('music-import')));
      await pumpUntil(
        tester,
        () {
          final tracks = library.tracks();
          if (tracks.isEmpty) return false;
          final track = tracks.first;
          return track.sourceName == 'sidecar_song.mp3' &&
              track.lyricsPath.isNotEmpty &&
              picker.discarded.isNotEmpty &&
              find
                  .byKey(ValueKey('music-track-${track.id}'))
                  .evaluate()
                  .isNotEmpty;
        },
        attempts: 600,
        reason: 'import and sidecar lyrics attach should finish',
      );
      await tester.pumpAndSettle();

      final track = library.tracks().single;
      final expectedLyrics = p.join(
        root.path,
        'music',
        'lyrics',
        '${track.id}.lrc',
      );
      expect(track.lyricsPath, expectedLyrics);
      expect(File(expectedLyrics).existsSync(), isTrue);
      expect(File(expectedLyrics).readAsStringSync(), lrcContent);
      expect(File(track.filePath).existsSync(), isTrue);
      expect(find.byKey(ValueKey('music-track-${track.id}')), findsOneWidget);
      expect(find.textContaining('已导入 1 首'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await unmountPage(tester);
      // 共享 Hive box 的写队列由 fake-async 区发起的导入持有：清理操作在
      // fake 区发起并交替让出真实事件循环与 fake 微任务，避免互相等待。
      var cleaned = false;
      Object? cleanupError;
      unawaited(() async {
        try {
          final keys = box.keys.toList();
          if (keys.isNotEmpty) await box.deleteAll(keys);
          lyricsStore.dispose();
          await deleteTempDir(temp);
        } catch (error) {
          cleanupError = error;
        }
        cleaned = true;
      }());
      for (var i = 0; i < 800 && !cleaned; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 2));
      }
      if (cleanupError != null) throw cleanupError!;
      expect(cleaned, isTrue, reason: 'sidecar test cleanup did not finish');
    }
  });

  group('歌单与收藏（曲库页契约 §3）', () {
    MusicTrack makeTrack(String id, {String? title, int addedAt = 0}) {
      final file = audioFile('$id.mp3');
      return trackFromMap(
        trackMap(
          id: id,
          title: title ?? '歌曲 $id',
          artist: '歌手',
          album: '专辑',
          filePath: file.path,
          addedAt: addedAt,
          durationMs: 60000,
        ),
      );
    }

    Future<void> clearSnackBars(WidgetTester tester) async {
      ScaffoldMessenger.of(
        tester.element(find.byType(MusicLibraryPage)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();
    }

    testWidgets('分段切换显示歌单 tab：收藏第一、新建入口与空提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(tracks: [makeTrack('seg1', title: '分段曲', addedAt: 1)]);
      await mountPage(tester);

      expect(find.byKey(const ValueKey('music-section-songs')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-section-playlists')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('music-track-seg1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-playlist-create')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('music-track-seg1')), findsNothing);
      final createEntry = find.byKey(const ValueKey('music-playlist-create'));
      expect(createEntry, findsOneWidget);
      expect(
        find.descendant(of: createEntry, matching: find.text('新建歌单')),
        findsOneWidget,
      );
      final favorites = find.byKey(const ValueKey('music-playlist-favorites'));
      expect(favorites, findsOneWidget);
      expect(
        find.descendant(of: favorites, matching: find.text('我的收藏')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: favorites, matching: find.text('0 首')),
        findsOneWidget,
      );
      final hint = find.byKey(const ValueKey('music-playlist-empty-hint'));
      expect(hint, findsOneWidget);
      expect(tester.widget<Text>(hint).data, '还没有歌单，新建一个来整理你的音乐吧');

      final createY = tester.getTopLeft(createEntry).dy;
      final favoritesY = tester.getTopLeft(favorites).dy;
      final hintY = tester.getTopLeft(hint).dy;
      expect(createY, lessThan(favoritesY));
      expect(favoritesY, lessThan(hintY));

      await tester.tap(find.byKey(const ValueKey('music-section-songs')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-track-seg1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-playlist-create')), findsNothing);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('新建歌单弹窗：空名禁用、确认创建并显示、取消不创建、失败提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore();
      await mountPage(tester);
      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsOneWidget,
      );
      final field = find.byKey(const ValueKey('music-playlist-name-field'));
      final confirm = find.byKey(
        const ValueKey('music-playlist-create-confirm'),
      );
      expect(field, findsOneWidget);
      expect(tester.widget<TextButton>(confirm).onPressed, isNull);

      await tester.enterText(field, '   ');
      await tester.pump();
      expect(tester.widget<TextButton>(confirm).onPressed, isNull);

      await tester.enterText(field, '  我的跑步  ');
      await tester.pump();
      expect(tester.widget<TextButton>(confirm).onPressed, isNotNull);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsNothing,
      );
      expect(store.createPlaylistCalls, ['我的跑步']);
      final names = store.playlists().map((p) => p.name).toList();
      expect(names, ['', '我的跑步']);
      final created = store.playlists().last;
      expect(created.builtIn, isFalse);
      expect(
        find.byKey(ValueKey('music-playlist-${created.id}')),
        findsOneWidget,
      );
      expect(find.text('我的跑步'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-playlist-empty-hint')),
        findsNothing,
      );
      // 收藏固定在用户歌单之前。
      final favoritesY = tester
          .getTopLeft(find.byKey(const ValueKey('music-playlist-favorites')))
          .dy;
      final createdY = tester
          .getTopLeft(find.byKey(ValueKey('music-playlist-${created.id}')))
          .dy;
      expect(favoritesY, lessThan(createdY));

      // 取消不创建。
      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('music-playlist-name-field')),
        '不创建的歌单',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsNothing,
      );
      expect(store.createPlaylistCalls, ['我的跑步']);
      expect(store.playlists(), hasLength(2));
      expect(find.text('不创建的歌单'), findsNothing);

      // 创建失败 → 提示操作失败，弹窗关闭且不新增歌单。
      store.createPlaylistError = StateError('storage gone');
      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('music-playlist-name-field')),
        '失败歌单',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('music-playlist-create-confirm')),
      );
      await tester.pumpAndSettle();
      expect(store.playlists(), hasLength(2));
      expect(find.textContaining('操作失败：'), findsOneWidget);
      expect(find.textContaining('storage gone'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('歌曲行心形按钮切换图标、提示与收藏状态，失败时提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(tracks: [makeTrack('fav1', title: '收藏曲', addedAt: 1)]);
      await mountPage(tester);
      final context = tester.element(find.byType(MusicLibraryPage));
      final palette = HomePalette.of(context);

      final button = find.byKey(const ValueKey('music-favorite-fav1'));
      expect(button, findsOneWidget);
      expect(tester.widget<IconButton>(button).tooltip, '收藏');
      Icon icon() => tester.widget<Icon>(
        find.descendant(of: button, matching: find.byType(Icon)),
      );
      expect(icon().icon, Icons.favorite_border);
      expect(icon().color, palette.muted);
      expect(store.isFavorite('fav1'), isFalse);

      final changesBefore = store.changes.value;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(store.isFavorite('fav1'), isTrue);
      expect(store.toggleFavoriteCalls, ['fav1']);
      expect(store.changes.value, changesBefore + 1);
      expect(tester.widget<IconButton>(button).tooltip, '取消收藏');
      expect(icon().icon, Icons.favorite);
      expect(icon().color, palette.accentFill);

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(store.isFavorite('fav1'), isFalse);
      expect(tester.widget<IconButton>(button).tooltip, '收藏');
      expect(icon().icon, Icons.favorite_border);
      expect(icon().color, palette.muted);

      store.toggleFavoriteError = StateError('write locked');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(store.isFavorite('fav1'), isFalse);
      expect(find.textContaining('操作失败：'), findsOneWidget);
      expect(find.textContaining('write locked'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('长按歌曲打开加入歌单面板：加入、重复加入与失败提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          makeTrack('lp1', title: '第一首', addedAt: 1),
          makeTrack('lp2', title: '第二首', addedAt: 2),
        ],
      );
      final commute = await store.createPlaylist('通勤');
      await store.addTracksToPlaylist(commute.id, ['lp1']);
      await mountPage(tester);

      await tester.longPress(find.byKey(const ValueKey('music-track-lp2')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsOneWidget,
      );
      expect(find.text('加入歌单'), findsOneWidget);
      expect(find.text('第二首'), findsWidgets);

      final favoritesTile = find.byKey(
        const ValueKey('music-add-to-playlist-favorites'),
      );
      expect(favoritesTile, findsOneWidget);
      expect(
        find.descendant(of: favoritesTile, matching: find.text('我的收藏')),
        findsOneWidget,
      );
      final commuteTile = find.byKey(
        ValueKey('music-add-to-playlist-${commute.id}'),
      );
      expect(commuteTile, findsOneWidget);
      expect(
        find.descendant(of: commuteTile, matching: find.text('通勤')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: commuteTile, matching: find.text('1 首')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: commuteTile,
          matching: find.byIcon(LucideIcons.check),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-create')),
        findsOneWidget,
      );

      await tester.tap(commuteTile);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );
      expect(store.addTracksCalls.last.id, commute.id);
      expect(store.addTracksCalls.last.trackIds, ['lp2']);
      expect(store.playlistById(commute.id)!.trackIds, ['lp1', 'lp2']);
      expect(find.text('已加入 1 首'), findsOneWidget);

      // 已加入的曲目再次加入：不重复写入并提示已在歌单中。
      await clearSnackBars(tester);
      final changesBefore = store.changes.value;
      await tester.longPress(find.byKey(const ValueKey('music-track-lp2')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: commuteTile,
          matching: find.byIcon(LucideIcons.check),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: commuteTile, matching: find.text('2 首')),
        findsOneWidget,
      );
      await tester.tap(commuteTile);
      await tester.pumpAndSettle();
      expect(store.playlistById(commute.id)!.trackIds, ['lp1', 'lp2']);
      expect(store.changes.value, changesBefore);
      expect(find.text('已在歌单中'), findsOneWidget);

      // 调用失败（如收藏夹写入异常）→ SnackBar 提示操作失败。
      await clearSnackBars(tester);
      store.addTracksError = StateError('io failed');
      await tester.longPress(find.byKey(const ValueKey('music-track-lp2')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('music-add-to-playlist-favorites')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );
      expect(store.isFavorite('lp2'), isFalse);
      expect(find.textContaining('操作失败：'), findsOneWidget);
      expect(find.textContaining('io failed'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('长按歌曲 → 面板新建歌单：创建后自动把该曲加入并提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [makeTrack('new1', title: '待加入曲', addedAt: 1)],
      );
      await mountPage(tester);

      await tester.longPress(find.byKey(const ValueKey('music-track-new1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('music-add-to-playlist-create')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('music-playlist-name-field')),
        '夜间',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('music-playlist-create-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsNothing,
      );
      expect(store.createPlaylistCalls, ['夜间']);
      final created = store.playlists().last;
      expect(created.name, '夜间');
      expect(created.trackIds, ['new1']);
      expect(store.addTracksCalls.last.id, created.id);
      expect(store.addTracksCalls.last.trackIds, ['new1']);
      expect(find.text('已加入 1 首'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('点歌单行 push MusicPlaylistPage 并传递依赖与歌单 id', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final player = MusicPlayer.forTesting();
      final track = makeTrack('pl1', title: '歌单曲', addedAt: 1);
      store = _FakeStore(tracks: [track]);
      final playlist = await store.createPlaylist('我的歌单');
      await store.addTracksToPlaylist(playlist.id, [track.id]);
      await mountPage(tester, player: player);
      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();

      final row = find.byKey(ValueKey('music-playlist-${playlist.id}'));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('1 首')),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(find.byType(MusicPlaylistPage), findsOneWidget);
      var pushed = tester.widget<MusicPlaylistPage>(
        find.byType(MusicPlaylistPage),
      );
      expect(pushed.playlistId, playlist.id);
      expect(pushed.store, same(store));
      expect(pushed.player, same(player));
      expect(pushed.embeddedInShell, isFalse);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(MusicPlaylistPage), findsNothing);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-playlist-empty-hint')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('music-playlist-favorites')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicPlaylistPage), findsOneWidget);
      pushed = tester.widget<MusicPlaylistPage>(find.byType(MusicPlaylistPage));
      expect(pushed.playlistId, MusicLibraryStore.favoritesPlaylistId);
      expect(pushed.store, same(store));
      expect(pushed.player, same(player));
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('320dp 窄屏歌曲行含心形与删除按钮不溢出', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          makeTrack('narrow1', title: '很长的歌曲标题' * 6, addedAt: 1),
          makeTrack('narrow2', title: '窄屏歌曲', addedAt: 2),
        ],
      );
      await mountPage(tester);
      expect(tester.takeException(), isNull);

      for (final id in ['narrow1', 'narrow2']) {
        expect(find.byKey(ValueKey('music-favorite-$id')), findsOneWidget);
        expect(find.byKey(ValueKey('music-delete-$id')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('music-section-songs')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-section-playlists')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music-favorite-narrow2')));
      await tester.pumpAndSettle();
      expect(store.isFavorite('narrow2'), isTrue);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('加入歌单面板实时反映 store 变化；已删除歌单点击失败不崩溃', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          makeTrack('live1', title: '实时曲', addedAt: 1),
          makeTrack('live2', title: '另一曲', addedAt: 2),
        ],
      );
      final commute = await store.createPlaylist('通勤');
      await mountPage(tester);

      await tester.longPress(find.byKey(const ValueKey('music-track-live1')));
      await tester.pumpAndSettle();
      final commuteTile = find.byKey(
        ValueKey('music-add-to-playlist-${commute.id}'),
      );
      expect(commuteTile, findsOneWidget);
      expect(
        find.descendant(of: commuteTile, matching: find.text('0 首')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: commuteTile,
          matching: find.byIcon(LucideIcons.check),
        ),
        findsNothing,
      );

      // 外部写入歌单：打开中的面板计数随 changes 刷新。
      await store.addTracksToPlaylist(commute.id, ['live2']);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: commuteTile, matching: find.text('1 首')),
        findsOneWidget,
      );

      // 外部新增歌单后出现在打开中的面板里，删除后消失。
      final external = await store.createPlaylist('外部新增');
      await tester.pumpAndSettle();
      final externalTile = find.byKey(
        ValueKey('music-add-to-playlist-${external.id}'),
      );
      expect(externalTile, findsOneWidget);
      expect(
        find.descendant(of: externalTile, matching: find.text('外部新增')),
        findsOneWidget,
      );
      await store.deletePlaylist(external.id);
      await tester.pumpAndSettle();
      expect(externalTile, findsNothing);

      // 面板仍展示旧行时外部删除歌单：点击旧行先 pop 再提示歌单不存在。
      final addCallsBefore = store.addTracksCalls.length;
      unawaited(store.deletePlaylist(commute.id));
      await tester.tap(commuteTile);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );
      expect(store.addTracksCalls.length, addCallsBefore);
      expect(find.textContaining('操作失败：'), findsOneWidget);
      expect(find.textContaining('歌单不存在'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('歌单名按 grapheme 计长：40 个 🎵 创建成功、41 个被 maxLength 限制', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore();
      await mountPage(tester);
      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('music-playlist-name-field'));
      final confirm = find.byKey(
        const ValueKey('music-playlist-create-confirm'),
      );
      final forty = '🎵' * 40;
      await tester.enterText(field, forty);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller?.text, forty);
      expect(tester.widget<TextButton>(confirm).onPressed, isNotNull);

      // 键盘完成键提交等价于点击确认。
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsNothing,
      );
      expect(store.createPlaylistCalls, [forty]);
      final created = store.playlists().last;
      expect(created.name, forty);
      expect(created.name.characters.length, 40);
      expect(find.text(forty), findsOneWidget);

      // 41 个 emoji 被 TextField maxLength（grapheme）截断到 40。
      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      await tester.enterText(field, '🎵' * 41);
      await tester.pump();
      final text = tester.widget<TextField>(field).controller!.text;
      expect(text.characters.length, 40);
      expect(text, forty);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(store.createPlaylistCalls, [forty]);

      // fake 与 store 同口径：超过 40 个 grapheme 直接拒绝。
      await expectLater(
        store.createPlaylist('🎵' * 41),
        throwsA(isA<ArgumentError>()),
      );
      expect(store.playlists(), hasLength(2));
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('320dp + 3.0 大字号下分段栏、歌曲行与歌单 tab 不溢出', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [makeTrack('big1', title: '字号很大的歌名' * 3, addedAt: 1)],
      );
      await mountPage(tester, textScale: 3.0);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('music-section-songs')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-favorite-big1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-delete-big1')), findsOneWidget);

      final playlistsChip = find.byKey(
        const ValueKey('music-section-playlists'),
      );
      await tester.ensureVisible(playlistsChip);
      await tester.pumpAndSettle();
      await tester.tap(playlistsChip);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('music-playlist-create')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-playlist-favorites')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-playlist-empty-hint')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('墨水屏下分段、歌单 tab、加入面板与新建弹窗无异常且仅黑白', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = false);
      store = _FakeStore(tracks: [makeTrack('e1', title: '墨水曲', addedAt: 1)]);
      await mountPage(tester);
      final palette = HomePalette.of(
        tester.element(find.byType(MusicLibraryPage)),
      );
      expect(palette.eink, isTrue);
      expect(palette.canvas, Colors.white);
      expect(palette.surface, Colors.white);
      expect(palette.ink, Colors.black);
      expect(palette.muted, Colors.black);
      expect(palette.accentFill, Colors.black);
      expect(palette.onAccent, Colors.white);

      final songsChip = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('music-section-songs')),
      );
      expect(songsChip.selectedColor, Colors.black);
      expect(songsChip.backgroundColor, Colors.white);
      expect(songsChip.labelStyle?.color, Colors.white);
      final playlistsChip = tester.widget<ChoiceChip>(
        find.byKey(const ValueKey('music-section-playlists')),
      );
      expect(playlistsChip.selectedColor, Colors.black);
      expect(playlistsChip.labelStyle?.color, Colors.black);

      final favoriteIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('music-favorite-e1')),
          matching: find.byType(Icon),
        ),
      );
      expect(favoriteIcon.color, Colors.black);

      // 加入歌单面板：白底、黑白图标，点空白处关闭。
      await tester.longPress(find.byKey(const ValueKey('music-track-e1')));
      await tester.pumpAndSettle();
      final sheet = tester.widget<Material>(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
      );
      expect(sheet.color, Colors.white);
      final sheetFavIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('music-add-to-playlist-favorites')),
          matching: find.byIcon(Icons.favorite),
        ),
      );
      expect(sheetFavIcon.color, Colors.black);
      await tester.tapAt(const Offset(195, 20));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );

      // 歌单 tab：收藏图标、计数与空提示均为黑白。
      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();
      final favoritesTile = find.byKey(
        const ValueKey('music-playlist-favorites'),
      );
      expect(favoritesTile, findsOneWidget);
      final favoritesIcon = tester.widget<Icon>(
        find.descendant(
          of: favoritesTile,
          matching: find.byIcon(Icons.favorite),
        ),
      );
      expect(favoritesIcon.color, Colors.black);
      final hint = tester.widget<Text>(
        find.byKey(const ValueKey('music-playlist-empty-hint')),
      );
      expect(hint.style?.color, Colors.black);

      // 新建歌单弹窗无异常。
      await tester.tap(find.byKey(const ValueKey('music-playlist-create')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-create-dialog')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });
  });

  group('均衡器入口（§3.1）', () {
    testWidgets('AppBar 均衡器按钮在导入前，点击模态打开面板并显示不可用态，可关闭', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fx = _FakeAudioFx();
      store = _FakeStore(
        tracks: [
          trackFromMap(
            trackMap(
              id: 'eq1',
              title: '均衡曲',
              filePath: audioFile('eq1.mp3').path,
              addedAt: 1,
              durationMs: 60000,
            ),
          ),
        ],
      );
      await mountPage(tester, audioFx: fx);

      final open = find.byKey(const ValueKey('music-eq-open'));
      expect(open, findsOneWidget);
      final button = tester.widget<IconButton>(open);
      expect(button.tooltip, '均衡器');
      expect((button.icon as Icon).icon, LucideIcons.sliders_horizontal);
      expect(button.onPressed, isNotNull);
      expect(
        tester.getTopLeft(open).dx,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('music-import'))).dx,
        ),
      );
      expect(find.byKey(const ValueKey('music-track-eq1')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);
      expect(find.byKey(const ValueKey('music-eq-sheet')), findsOneWidget);
      expect(fx.loadCalls, 1);
      expect(
        find.byKey(const ValueKey('music-eq-unavailable')),
        findsOneWidget,
      );
      expect(find.text('当前设备不支持均衡器'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(const ValueKey('music-eq-enable')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(find.byKey(const ValueKey('music-eq-open')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('面板加载后显示可用态控件并转发开关/预设，关闭后可再次打开', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final gate = Completer<void>();
      const bands = <EqualizerBand>[
        EqualizerBand(index: 0, centerHz: 60, minMb: -1200, maxMb: 1200),
        EqualizerBand(index: 1, centerHz: 230, minMb: -1200, maxMb: 1200),
      ];
      final fx = _FakeAudioFx()
        ..loadGate = gate
        ..loadResult = const EqualizerState(
          available: true,
          bands: bands,
          config: EqualizerConfig(
            enabled: false,
            presetId: 'flat',
            levelsMb: <int>[0, 0],
          ),
        );
      store = _FakeStore(
        tracks: [
          trackFromMap(
            trackMap(
              id: 'eq2',
              title: '均衡曲二',
              filePath: audioFile('eq2.mp3').path,
              addedAt: 1,
              durationMs: 60000,
            ),
          ),
        ],
      );
      await mountPage(tester, audioFx: fx);
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();

      // 加载态：静态文案、无进度圈。
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);
      expect(find.text('加载中…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(fx.loadCalls, 1);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('加载中…'), findsNothing);
      expect(find.byKey(const ValueKey('music-eq-unavailable')), findsNothing);
      final enable = find.byKey(const ValueKey('music-eq-enable'));
      expect(enable, findsOneWidget);
      expect(tester.widget<Switch>(enable).value, isFalse);
      expect(find.byType(Slider), findsNWidgets(2));
      expect(find.text('60 Hz'), findsOneWidget);
      expect(find.text('230 Hz'), findsOneWidget);

      await tester.tap(enable);
      await tester.pumpAndSettle();
      expect(fx.setEnabledCalls, <bool>[true]);
      expect(tester.widget<Switch>(enable).value, isTrue);

      await tester.tap(find.byKey(const ValueKey('music-eq-preset-rock')));
      await tester.pumpAndSettle();
      expect(fx.applyPresetCalls, <String>['rock']);
      expect(fx.setBandLevelCalls, isEmpty);
      expect(fx.resetCalls, 0);

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      expect(find.byKey(const ValueKey('music-import')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-eq2')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 再次打开复用注入的 audioFx，重新加载并保持当前状态。
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();
      expect(fx.loadCalls, 2);
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('music-eq-enable')))
            .value,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('均衡器 load 异常时面板降级为不可用态且页面不崩溃', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fx = _FakeAudioFx()..loadError = StateError('boom');
      store = _FakeStore(
        tracks: [
          trackFromMap(
            trackMap(
              id: 'eq3',
              title: '均衡曲三',
              filePath: audioFile('eq3.mp3').path,
              addedAt: 1,
              durationMs: 60000,
            ),
          ),
        ],
      );
      await mountPage(tester, audioFx: fx);
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);
      expect(find.text('加载中…'), findsNothing);
      expect(
        find.byKey(const ValueKey('music-eq-unavailable')),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('面板滑块与重置同步 fake 的 state/loadResult，关闭后重新打开保持', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const bands = <EqualizerBand>[
        EqualizerBand(index: 0, centerHz: 60, minMb: -1200, maxMb: 1200),
        EqualizerBand(index: 1, centerHz: 230, minMb: -1200, maxMb: 1200),
      ];
      final fx = _FakeAudioFx()
        ..loadResult = const EqualizerState(
          available: true,
          bands: bands,
          config: EqualizerConfig(
            enabled: false,
            presetId: 'flat',
            levelsMb: <int>[0, 0],
          ),
        );
      store = _FakeStore(
        tracks: [
          trackFromMap(
            trackMap(
              id: 'eq4',
              title: '均衡曲四',
              filePath: audioFile('eq4.mp3').path,
              addedAt: 1,
              durationMs: 60000,
            ),
          ),
        ],
      );
      await mountPage(tester, audioFx: fx);
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);

      // 拖动 band0 松手：fake 更新 state/loadResult 并切 custom。
      tester
          .widget<Slider>(find.byKey(const ValueKey('music-eq-band-0')))
          .onChangeEnd!(2.0);
      await tester.pumpAndSettle();
      expect(fx.setBandLevelCalls, <({int index, int levelMb})>[
        (index: 0, levelMb: 200),
      ]);
      expect(fx.state.value.config.presetId, 'custom');
      expect(fx.state.value.config.levelsMb, <int>[200, 0]);
      expect(fx.loadResult.config.levelsMb, <int>[200, 0]);
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('music-eq-band-0')))
            .value,
        2.0,
      );

      // 重置：平直、禁用并镜像到 loadResult。
      final reset = find.byKey(const ValueKey('music-eq-reset'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(fx.resetCalls, 1);
      expect(fx.state.value.config.enabled, isFalse);
      expect(fx.state.value.config.presetId, 'flat');
      expect(fx.state.value.config.levelsMb, <int>[0, 0]);
      expect(fx.loadResult.config.enabled, isFalse);
      expect(fx.loadResult.config.presetId, 'flat');
      expect(fx.loadResult.config.levelsMb, <int>[0, 0]);

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();
      expect(fx.loadCalls, 2);
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('music-eq-enable')))
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<Slider>(find.byKey(const ValueKey('music-eq-band-0')))
            .value,
        0.0,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('注入 spectrum：面板切频谱 active → 关闭面板不 stop、播放条出现频谱画布并随 bars 重绘', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const bands = <EqualizerBand>[
        EqualizerBand(index: 0, centerHz: 60, minMb: -1200, maxMb: 1200),
        EqualizerBand(index: 1, centerHz: 230, minMb: -1200, maxMb: 1200),
      ];
      final fx = _FakeAudioFx()
        ..loadResult = const EqualizerState(
          available: true,
          bands: bands,
          config: EqualizerConfig(
            enabled: false,
            presetId: 'flat',
            levelsMb: <int>[0, 0],
          ),
        );
      final spectrum = _FakeSpectrum();
      final file = audioFile('sp1.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'sp1',
          title: '频谱曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      try {
        await mountPage(
          tester,
          player: player,
          audioFx: fx,
          spectrum: spectrum,
        );
        expect(player.current?.id, 'sp1');
        final palette = HomePalette.of(
          tester.element(find.byType(MusicLibraryPage)),
        );
        final barSpectrum = find.byKey(const ValueKey('music-player-spectrum'));
        expect(barSpectrum, findsNothing);

        await tester.tap(find.byKey(const ValueKey('music-eq-open')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicEqualizerSheet), findsOneWidget);

        final toggle = find.byKey(const ValueKey('music-eq-spectrum-toggle'));
        final canvas = find.byKey(const ValueKey('music-eq-spectrum-canvas'));
        expect(toggle, findsOneWidget);
        expect(find.text('频谱'), findsOneWidget);
        expect(find.text('显示频谱需要「录音」权限，仅用于分析正在播放的音乐，不会录制或保存'), findsOneWidget);
        expect(canvas, findsNothing);
        expect(tester.widget<Switch>(toggle).value, isFalse);
        expect(spectrum.startCalls, 0);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(spectrum.startCalls, 1);
        expect(canvas, findsOneWidget);
        expect(tester.widget<Switch>(toggle).value, isTrue);
        final paint = tester.widget<CustomPaint>(
          find.descendant(of: canvas, matching: find.byType(CustomPaint)),
        );
        final painter = paint.painter! as SpectrumVisualizerPainter;
        expect(painter.bars, hasLength(kSpectrumBarCount));
        expect(painter.bars, spectrum.state.value.bars);
        expect(painter.form, SpectrumForm.neonBars);
        expect(
          painter.colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );

        // 关闭面板：不触发 stop，state 保持 active；迷你播放条出现频谱层。
        await tester.tap(find.byKey(const ValueKey('music-eq-close')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicEqualizerSheet), findsNothing);
        expect(spectrum.stopCalls, 0);
        expect(spectrum.state.value.active, isTrue);
        expect(spectrum.calls, <String>['start']);
        expect(barSpectrum, findsOneWidget);

        final barPaint = tester.widget<CustomPaint>(
          find.descendant(of: barSpectrum, matching: find.byType(CustomPaint)),
        );
        final barPainter = barPaint.painter! as SpectrumVisualizerPainter;
        expect(barPainter.bars, spectrum.state.value.bars);
        expect(barPainter.form, SpectrumForm.neonBars);
        expect(
          barPainter.colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );
        expect(barPainter.opacity, 0.20);

        final nextBars = List<double>.generate(
          kSpectrumBarCount,
          (i) => (i + 1) / kSpectrumBarCount,
        );
        spectrum.state.value = MusicSpectrumState(
          active: true,
          bars: nextBars,
          samplingRate: 44100,
        );
        await tester.pump();
        final nextPaint = tester.widget<CustomPaint>(
          find.descendant(of: barSpectrum, matching: find.byType(CustomPaint)),
        );
        final nextPainter = nextPaint.painter! as SpectrumVisualizerPainter;
        expect(nextPainter.bars, nextBars);
        expect(nextPainter.shouldRepaint(barPainter), isTrue);

        // 播放条原有控件与布局保持。
        expect(
          find.byKey(const ValueKey('music-open-now-playing')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('music-play-toggle')), findsOneWidget);
        expect(find.byKey(const ValueKey('music-previous')), findsOneWidget);
        expect(find.byKey(const ValueKey('music-next')), findsOneWidget);
        expect(find.byType(Slider), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
      }
    });

    testWidgets('频谱等待授权中关闭面板不调用 stop，迟到结果正常生效不抛异常', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const bands = <EqualizerBand>[
        EqualizerBand(index: 0, centerHz: 60, minMb: -1200, maxMb: 1200),
      ];
      final fx = _FakeAudioFx()
        ..loadResult = const EqualizerState(
          available: true,
          bands: bands,
          config: EqualizerConfig(
            enabled: true,
            presetId: 'flat',
            levelsMb: <int>[0],
          ),
        );
      final gate = Completer<MusicSpectrumStartOutcome>();
      final spectrum = _FakeSpectrum()..startGate = gate;
      store = _FakeStore();
      await mountPage(tester, audioFx: fx, spectrum: spectrum);
      await tester.tap(find.byKey(const ValueKey('music-eq-open')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('music-eq-spectrum-toggle')));
      await tester.pump();
      expect(spectrum.startCalls, 1);
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-status')),
        findsOneWidget,
      );
      expect(find.text('等待授权…'), findsOneWidget);
      expect(
        tester
            .widget<Switch>(
              find.byKey(const ValueKey('music-eq-spectrum-toggle')),
            )
            .onChanged,
        isNull,
      );
      expect(
        find.byKey(const ValueKey('music-eq-spectrum-canvas')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('music-eq-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicEqualizerSheet), findsNothing);
      expect(spectrum.stopCalls, 0);

      gate.complete(MusicSpectrumStartOutcome.started);
      await tester.pump();
      // 未 stop：迟到的 start 正常生效为 active（采集由曲库页生命周期保持）。
      expect(spectrum.state.value.active, isTrue);
      expect(spectrum.state.value.requesting, isFalse);
      expect(spectrum.calls, <String>['start']);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });
  });

  group('曲库页频谱与 dock 保持（§5）', () {
    testWidgets('播放条频谱层：inactive 不出现；active 绘制 32 柱并随 bars 重绘；不拦截点击；打开并返回全屏页', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('bar-spectrum.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'bs1',
          title: '频谱迷你曲',
          artist: '歌手',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum();
      final imagePicker = _FakeImagePicker();
      try {
        await mountPage(
          tester,
          player: player,
          spectrum: spectrum,
          imagePicker: imagePicker,
        );
        expect(player.current?.id, 'bs1');
        final palette = HomePalette.of(
          tester.element(find.byType(MusicLibraryPage)),
        );
        final layer = find.byKey(const ValueKey('music-player-spectrum'));
        expect(layer, findsNothing);
        expect(
          find.byKey(const ValueKey('music-open-now-playing')),
          findsOneWidget,
        );

        final firstBars = List<double>.generate(
          kSpectrumBarCount,
          (i) => (i % 5) / 5,
        );
        spectrum.state.value = MusicSpectrumState(
          active: true,
          bars: firstBars,
          samplingRate: 44100,
        );
        await tester.pump();
        expect(layer, findsOneWidget);
        SpectrumVisualizerPainter barPainter() {
          final paint = tester.widget<CustomPaint>(
            find.descendant(of: layer, matching: find.byType(CustomPaint)),
          );
          return paint.painter! as SpectrumVisualizerPainter;
        }

        final first = barPainter();
        expect(first.bars, firstBars);
        expect(first.form, SpectrumForm.neonBars);
        expect(
          first.colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );
        expect(first.opacity, 0.20);

        final secondBars = List<double>.generate(
          kSpectrumBarCount,
          (i) => (kSpectrumBarCount - i) / kSpectrumBarCount,
        );
        spectrum.state.value = MusicSpectrumState(
          active: true,
          bars: secondBars,
          samplingRate: 44100,
        );
        await tester.pump();
        final second = barPainter();
        expect(second.bars, secondBars);
        expect(second.shouldRepaint(first), isTrue);

        // 频谱层不拦截点击：标题区仍可打开全屏播放页并返回。
        await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicNowPlayingPage), findsOneWidget);
        final nowPlaying = tester.widget<MusicNowPlayingPage>(
          find.byType(MusicNowPlayingPage),
        );
        expect(nowPlaying.player, same(player));
        expect(nowPlaying.store, same(store));
        expect(nowPlaying.spectrum, same(spectrum));
        expect(nowPlaying.imagePicker, same(imagePicker));
        await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicNowPlayingPage), findsNothing);
        expect(find.byType(MusicLibraryPage), findsOneWidget);
        expect(layer, findsOneWidget);
        expect(spectrum.state.value.active, isTrue);
        expect(spectrum.stopCalls, 0);

        // inactive 后频谱层移除。
        spectrum.state.value = const MusicSpectrumState();
        await tester.pump();
        expect(layer, findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
      }
    });

    testWidgets('墨水屏下播放条不构建频谱层（即使 state active）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = false);
      final file = audioFile('bar-spectrum-eink.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'be1',
          title: '墨水频谱曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      try {
        await mountPage(tester, player: player, spectrum: spectrum);
        expect(find.byKey(const ValueKey('music-play-toggle')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('music-open-now-playing')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('music-player-spectrum')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
      }
    });

    testWidgets(
      'embeddedInShell + dockHidden：clearance 初始 90，隐藏折叠为系统安全区 34，恢复后再回到 90',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final dockHidden = ValueNotifier<bool>(false);
        addTearDown(dockHidden.dispose);
        store = _FakeStore();
        await mountPage(
          tester,
          embeddedInShell: true,
          dockHidden: dockHidden,
          // 真实壳层：padding.bottom = dock 占位 90，viewPadding.bottom = 系统
          // 手势条安全区 34（removePadding 会把它减成 0，页面需在包裹前捕获）。
          mediaPadding: const EdgeInsets.only(bottom: 90),
          mediaViewPadding: const EdgeInsets.only(bottom: 34),
        );
        final clearance = find.byKey(const ValueKey('music-dock-clearance'));
        expect(clearance, findsOneWidget);
        expect(tester.getSize(clearance).height, 90.0);
        expect(find.byType(BackButton), findsNothing);

        dockHidden.value = true;
        await tester.pumpAndSettle();
        expect(tester.getSize(clearance).height, 34.0);

        dockHidden.value = false;
        await tester.pumpAndSettle();
        expect(tester.getSize(clearance).height, 90.0);

        // 未注入 dockHidden 时回退全局 shellDockHidden。
        await unmountPage(tester);
        await mountPage(
          tester,
          embeddedInShell: true,
          mediaPadding: const EdgeInsets.only(bottom: 90),
          mediaViewPadding: const EdgeInsets.only(bottom: 0),
        );
        final fallbackClearance = find.byKey(
          const ValueKey('music-dock-clearance'),
        );
        expect(tester.getSize(fallbackClearance).height, 90.0);
        shellDockHidden.value = true;
        await tester.pumpAndSettle();
        expect(tester.getSize(fallbackClearance).height, 0.0);
        shellDockHidden.value = false;
        await tester.pumpAndSettle();
        expect(tester.getSize(fallbackClearance).height, 90.0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '页面生命周期 paused/hidden/detached 停止频谱，inactive/resumed 不停止也不重启；卸载也停止',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(() {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });
        final file = audioFile('lifecycle-spectrum.mp3');
        final track = trackFromMap(
          trackMap(
            id: 'lc1',
            title: '生命周期曲',
            filePath: file.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        );
        store = _FakeStore(tracks: [track]);
        final player = _FakePlayer([track]);
        final spectrum = _FakeSpectrum(
          initial: MusicSpectrumState(
            active: true,
            bars: List<double>.filled(kSpectrumBarCount, 0.5),
          ),
        );
        try {
          await mountPage(tester, player: player, spectrum: spectrum);
          final layer = find.byKey(const ValueKey('music-player-spectrum'));
          expect(layer, findsOneWidget);
          expect(spectrum.state.value.active, isTrue);

          // inactive：不停止，仍显示频谱层。
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await tester.pump();
          expect(spectrum.stopCalls, 0);
          expect(spectrum.state.value.active, isTrue);
          expect(layer, findsOneWidget);

          // 真实时序 inactive → hidden → paused：hidden 与 paused 都会停止。
          // （页面含搜索输入框后需遵循框架 AppLifecycleListener 的合法转移。）
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          await tester.pump();
          expect(spectrum.stopCalls, 1);
          expect(spectrum.state.value.active, isFalse);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(spectrum.stopCalls, 2);

          // 恢复前台 paused → hidden → inactive → resumed：不重启频谱，
          // 画布随 inactive state 移除。
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(spectrum.stopCalls, 3);
          expect(spectrum.startCalls, 0);
          expect(spectrum.state.value.active, isFalse);
          expect(layer, findsNothing);

          // hidden：从 resumed 经 inactive 进入 hidden，停止并移除频谱层，
          // 回前台（hidden → inactive → resumed）不重启。
          spectrum.state.value = MusicSpectrumState(
            active: true,
            bars: List<double>.filled(kSpectrumBarCount, 0.5),
          );
          await tester.pump();
          expect(layer, findsOneWidget);
          var stopsBefore = spectrum.stopCalls;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          await tester.pump();
          expect(spectrum.stopCalls, stopsBefore + 1);
          expect(spectrum.state.value.active, isFalse);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(spectrum.stopCalls, stopsBefore + 1);
          expect(spectrum.startCalls, 0);
          expect(layer, findsNothing);

          // detached：需经 paused 到达；paused 与 detached 都会停止。
          spectrum.state.value = MusicSpectrumState(
            active: true,
            bars: List<double>.filled(kSpectrumBarCount, 0.5),
          );
          await tester.pump();
          expect(layer, findsOneWidget);
          stopsBefore = spectrum.stopCalls;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(spectrum.stopCalls, stopsBefore + 2);
          expect(spectrum.state.value.active, isFalse);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.detached,
          );
          await tester.pump();
          expect(spectrum.stopCalls, stopsBefore + 3);
          // detached 后可直接回 resumed，不重启频谱；恢复帧后画布移除。
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(spectrum.stopCalls, stopsBefore + 3);
          expect(spectrum.startCalls, 0);
          expect(layer, findsNothing);
          expect(tester.takeException(), isNull);

          // 页面卸载也停止频谱。
          final stopsBeforeUnmount = spectrum.stopCalls;
          await unmountPage(tester);
          expect(spectrum.stopCalls, stopsBeforeUnmount + 1);
        } finally {
          await unmountPage(tester);
        }
      },
    );

    testWidgets('注入 appearance 不加载也不释放；自建 appearance 加载并在卸载时释放', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('appearance.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'ap1',
          title: '外观曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum();
      final appearance = MusicAppearanceStore(
        library: store,
        initialStyle: const MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
        ),
      );
      addTearDown(appearance.dispose);
      final imagePicker = _FakeImagePicker();
      try {
        await mountPage(
          tester,
          player: player,
          spectrum: spectrum,
          appearance: appearance,
          imagePicker: imagePicker,
        );
        expect(appearance.loaded, isFalse);
        expect(appearance.lyricsStyle.value.fontSize, MusicLyricFontSize.large);

        await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
        await tester.pumpAndSettle();
        final pageWidget = tester.widget<MusicNowPlayingPage>(
          find.byType(MusicNowPlayingPage),
        );
        expect(pageWidget.appearance, same(appearance));
        expect(pageWidget.imagePicker, same(imagePicker));
        expect(pageWidget.spectrum, same(spectrum));
        expect(pageWidget.player, same(player));
        expect(pageWidget.store, same(store));
        expect(pageWidget.picker, same(picker));
        expect(pageWidget.lyricsStore, isNotNull);
        await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
        await tester.pumpAndSettle();
        await unmountPage(tester);
        // 注入的 appearance 未被曲库页释放。
        appearance.lyricsStyle.value = const MusicLyricsStyle();
        expect(
          appearance.lyricsStyle.value.fontSize,
          MusicLyricFontSize.medium,
        );

        // 自建 appearance：从 fake store 读取已保存样式，卸载时释放。
        store = _FakeStore(tracks: [track]);
        await store.saveLyricsStyleConfig(
          const MusicLyricsStyle(fontSize: MusicLyricFontSize.small).toMap(),
        );
        await mountPage(
          tester,
          player: _FakePlayer([track]),
          spectrum: _FakeSpectrum(),
        );
        await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
        await tester.pumpAndSettle();
        final builtPage = tester.widget<MusicNowPlayingPage>(
          find.byType(MusicNowPlayingPage),
        );
        final built = builtPage.appearance!;
        expect(built.loaded, isTrue);
        expect(built.lyricsStyle.value.fontSize, MusicLyricFontSize.small);
        await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
        await tester.pumpAndSettle();
        await unmountPage(tester);
        expect(
          () => built.lyricsStyle.value = const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.large,
          ),
          throwsFlutterError,
        );
        // 自建 appearance 的持久化写入走 fake store。
        expect(store.lyricsStyleConfig()?['fontSize'], 'small');
      } finally {
        await unmountPage(tester);
      }
    });

    testWidgets('dispose 仅停止 embedded 根页或注入的独立频谱；非 embedded 共享单例页不误停，生命周期仍停止', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        MusicSpectrum.instance.state.value = const MusicSpectrumState();
      });
      store = _FakeStore();
      final singleton = MusicSpectrum.instance;

      // 非 embedded 且未注入 spectrum → 共享单例。生命周期回调仍停止（隐私优先）。
      singleton.state.value = const MusicSpectrumState(active: true);
      await mountPage(tester, player: _FakePlayer(const <MusicTrack>[]));
      expect(singleton.state.value.active, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(singleton.state.value.active, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // 恢复 active 后卸载：非 embedded 单例页不调用 stop，共享采集保持。
      singleton.state.value = const MusicSpectrumState(active: true);
      await tester.pump();
      await unmountPage(tester);
      await tester.pump();
      expect(singleton.state.value.active, isTrue);

      // embedded 根页卸载仍停止共享单例。
      await mountPage(
        tester,
        embeddedInShell: true,
        player: _FakePlayer(const <MusicTrack>[]),
      );
      expect(singleton.state.value.active, isTrue);
      await unmountPage(tester);
      await tester.pump();
      expect(singleton.state.value.active, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('父级重建替换 dockHidden 时 clearance 重新绑定新 notifier', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final first = ValueNotifier<bool>(false);
      final second = ValueNotifier<bool>(false);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      store = _FakeStore();
      var active = first;
      late StateSetter setHostState;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(bottom: 90),
                viewPadding: const EdgeInsets.only(bottom: 34),
              ),
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return MusicLibraryPage(
                    embeddedInShell: true,
                    picker: picker,
                    store: store,
                    player: _FakePlayer(const <MusicTrack>[]),
                    imagePicker: _FakeImagePicker(),
                    dockHidden: active,
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final clearance = find.byKey(const ValueKey('music-dock-clearance'));
      expect(tester.getSize(clearance).height, 90.0);
      first.value = true;
      await tester.pumpAndSettle();
      expect(tester.getSize(clearance).height, 34.0);

      // 父级重建换成第二个 notifier：ValueListenableBuilder 重新绑定。
      setHostState(() => active = second);
      await tester.pumpAndSettle();
      expect(tester.getSize(clearance).height, 90.0);
      first.value = false;
      await tester.pump();
      expect(tester.getSize(clearance).height, 90.0);
      second.value = true;
      await tester.pumpAndSettle();
      expect(tester.getSize(clearance).height, 34.0);
      second.value = false;
      await tester.pumpAndSettle();
      expect(tester.getSize(clearance).height, 90.0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('墨水屏下打开全屏播放页路由零动效（首帧直接落位）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = false);
      final file = audioFile('eink-route.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'er1',
          title: '墨水路由曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      await tester.pumpWidget(
        _app(
          MusicLibraryPage(
            picker: picker,
            store: store,
            player: player,
            spectrum: _FakeSpectrum(),
            imagePicker: _FakeImagePicker(),
          ),
          disableAnimations: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-open-now-playing')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(MusicNowPlayingPage), findsOneWidget);
      // 零动效：页面首帧即在最终位置（否则 0.04 上滑会让顶部下移 ~33.8dp）。
      expect(tester.getTopLeft(find.byType(MusicNowPlayingPage)), Offset.zero);
      expect(
        find.ancestor(
          of: find.byType(MusicNowPlayingPage),
          matching: find.byType(SlideTransition),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicNowPlayingPage), findsNothing);
      expect(find.byType(MusicLibraryPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('桌面歌词', () {
    testWidgets('注入桌面歌词控制器会 attach 并传给全屏播放页，卸载时不 dispose 注入实例', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('desktop-lyrics.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'dl1',
          title: '桌面歌词曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final desktopLyrics = _FakeDesktopLyrics();
      await mountPage(tester, player: player, desktopLyrics: desktopLyrics);
      expect(desktopLyrics.attachCalls, 1);

      await tester.tap(find.byKey(const ValueKey('music-open-now-playing')));
      await tester.pumpAndSettle();
      expect(find.byType(MusicNowPlayingPage), findsOneWidget);
      final button = find.byKey(
        const ValueKey('music-now-playing-desktop-lyrics'),
      );
      expect(button, findsOneWidget);
      expect(desktopLyrics.enabled.value, isFalse);
      final icon = find
          .descendant(of: button, matching: find.byType(Icon))
          .first;
      expect(tester.widget<Icon>(icon).color, Colors.white);

      await tester.tap(button);
      await tester.pump();
      expect(desktopLyrics.toggleCalls, 1);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(tester.widget<Icon>(icon).color, isNot(Colors.white));
      expect(find.text('桌面歌词已开启'), findsOneWidget);

      await unmountPage(tester);
      expect(desktopLyrics.disposeCalls, 0);
      expect(tester.takeException(), isNull);
    });
  });

  group('共享路径外观加载', () {
    testWidgets('默认共享曲库页触发 MusicAppearanceStore.instance.load', (tester) async {
      // 真实 Hive 写入在整文件 widget 测试环境下会排队挂起；改以
      // MusicAppearanceStore.instance.loaded 由 false → true 证明 useShared
      // 分支确实调用了共享实例的 load()（未调用则保持 false 并失败的回归）。
      expect(MusicAppearanceStore.instance.loaded, isFalse);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_app(const MusicLibraryPage()));
      await tester.pumpAndSettle();

      expect(MusicAppearanceStore.instance.loaded, isTrue);
      await unmountPage(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('多彩频谱 UI 接线（§6）', () {
    const coverPngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAF0lEQVR4nGN4pqHxHxlrBDxDwQwjQwEAEA2SQVp+RvMAAAAASUVORK5CYII=';

    testWidgets('迷你条频谱：均衡器面板选择形态/配色后同步更新并持久化；cover 回退霓虹；不拦截点击', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = audioFile('bar-style.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'bs2',
          title: '样式曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final appearance = MusicAppearanceStore(library: store);
      final fx = _FakeAudioFx()
        ..loadResult = const EqualizerState(
          available: true,
          bands: <EqualizerBand>[],
          config: EqualizerConfig(
            enabled: false,
            presetId: 'flat',
            levelsMb: <int>[],
          ),
        );
      try {
        await mountPage(
          tester,
          player: player,
          spectrum: spectrum,
          appearance: appearance,
          audioFx: fx,
        );
        expect(player.current?.id, 'bs2');
        final palette = HomePalette.of(
          tester.element(find.byType(MusicLibraryPage)),
        );
        final layer = find.byKey(const ValueKey('music-player-spectrum'));
        expect(layer, findsOneWidget);
        SpectrumVisualizerPainter painter() {
          final paint = tester.widget<CustomPaint>(
            find.descendant(of: layer, matching: find.byType(CustomPaint)),
          );
          return paint.painter! as SpectrumVisualizerPainter;
        }

        final initial = painter();
        expect(initial.form, SpectrumForm.neonBars);
        expect(
          initial.colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );
        expect(initial.opacity, 0.20);

        // 打开均衡器面板 → 选择形态与配色 → 关闭。
        await tester.tap(find.byKey(const ValueKey('music-eq-open')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicEqualizerSheet), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const ValueKey('music-spectrum-form-flowWave')),
        );
        await tester.tap(
          find.byKey(const ValueKey('music-spectrum-form-flowWave')),
        );
        await tester.pump();
        await tester.ensureVisible(
          find.byKey(const ValueKey('music-spectrum-color-aurora')),
        );
        await tester.tap(
          find.byKey(const ValueKey('music-spectrum-color-aurora')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('music-eq-close')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicEqualizerSheet), findsNothing);
        expect(
          appearance.spectrumStyle.value,
          const MusicSpectrumStyle(
            form: SpectrumForm.flowWave,
            colorMode: SpectrumColorMode.aurora,
          ),
        );
        expect(store.savedSpectrumConfigs, hasLength(2));
        expect(store.spectrumConfig, <String, dynamic>{
          'form': 'flowWave',
          'colorMode': 'aurora',
        });
        final styled = painter();
        expect(styled.form, SpectrumForm.flowWave);
        expect(
          styled.colors,
          resolveSpectrumColors(SpectrumColorMode.aurora, palette),
        );
        expect(styled.opacity, 0.20);

        // 外部样式改为 cover 且当前曲目无封面 → 回退霓虹。
        appearance.spectrumStyle.value = const MusicSpectrumStyle(
          form: SpectrumForm.classicMirror,
          colorMode: SpectrumColorMode.cover,
        );
        await tester.pump();
        final covered = painter();
        expect(covered.form, SpectrumForm.classicMirror);
        expect(
          covered.colors,
          resolveSpectrumColors(
            SpectrumColorMode.cover,
            palette,
            coverColors: const <Color>[],
          ),
        );
        expect(
          covered.colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );

        // 频谱层不拦截播放条按钮点击。
        expect(player.playing, isFalse);
        await tester.tap(find.byKey(const ValueKey('music-play-toggle')));
        await tester.pump();
        expect(player.playing, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        appearance.dispose();
      }
    });

    testWidgets('迷你条频谱封面取色：随当前曲目封面加载，缺失/切换后回退霓虹', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      clearSpectrumCoverPaletteCache();
      addTearDown(clearSpectrumCoverPaletteCache);
      final dir = Directory.systemTemp.createTempSync('lib-spectrum-cover-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final coverFile = File('${dir.path}${Platform.pathSeparator}cover.png')
        ..writeAsBytesSync(base64Decode(coverPngBase64));
      final expectedPalette = await tester.runAsync<List<Color>>(
        () => loadSpectrumCoverPalette(coverFile.path),
      );
      expect(expectedPalette, isNotNull);
      expect(expectedPalette!, isNotEmpty);
      final missingPath = '${dir.path}${Platform.pathSeparator}missing.png';
      await tester.runAsync(() => loadSpectrumCoverPalette(missingPath));

      final audio = audioFile('cover-track.mp3');
      final withCover = trackFromMap(<String, dynamic>{
        ...trackMap(
          id: 'cv1',
          title: '封面曲',
          filePath: audio.path,
          addedAt: 1,
          durationMs: 60000,
        ),
        'coverPath': coverFile.path,
      });
      final missingCover = trackFromMap(<String, dynamic>{
        ...trackMap(
          id: 'cv2',
          title: '缺失封面曲',
          filePath: audio.path,
          addedAt: 2,
          durationMs: 60000,
        ),
        'coverPath': missingPath,
      });
      store = _FakeStore(tracks: [withCover, missingCover]);
      final player = _FakePlayer([withCover, missingCover]);
      final spectrum = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      final appearance = MusicAppearanceStore(
        library: store,
        initialSpectrumStyle: const MusicSpectrumStyle(
          colorMode: SpectrumColorMode.cover,
        ),
      );
      try {
        await mountPage(
          tester,
          player: player,
          spectrum: spectrum,
          appearance: appearance,
        );
        await tester.pumpAndSettle();
        final palette = HomePalette.of(
          tester.element(find.byType(MusicLibraryPage)),
        );
        final layer = find.byKey(const ValueKey('music-player-spectrum'));
        SpectrumVisualizerPainter painter() {
          final paint = tester.widget<CustomPaint>(
            find.descendant(of: layer, matching: find.byType(CustomPaint)),
          );
          return paint.painter! as SpectrumVisualizerPainter;
        }

        expect(
          painter().colors,
          resolveSpectrumColors(
            SpectrumColorMode.cover,
            palette,
            coverColors: expectedPalette,
          ),
        );
        expect(
          painter().colors,
          isNot(equals(resolveSpectrumColors(SpectrumColorMode.neon, palette))),
        );

        // 切到封面缺失的曲目：取色为空 → 回退霓虹调色板。
        await player.next();
        await tester.pumpAndSettle();
        expect(player.current?.id, 'cv2');
        expect(
          painter().colors,
          resolveSpectrumColors(
            SpectrumColorMode.cover,
            palette,
            coverColors: const <Color>[],
          ),
        );
        expect(
          painter().colors,
          resolveSpectrumColors(SpectrumColorMode.neon, palette),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await unmountPage(tester);
        appearance.dispose();
      }
    });
  });

  testWidgets('迷你播放条播放模式按钮循环切换并更新提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('mode.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'mode1',
        title: '模式曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();

    final modeButton = find.byKey(const ValueKey('music-play-mode'));
    expect(modeButton, findsOneWidget);
    expect(player.playbackSettings.mode, MusicPlaybackMode.list);
    expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
    IconData icon() => tester
        .widget<Icon>(
          find.descendant(of: modeButton, matching: find.byType(Icon)),
        )
        .icon!;
    expect(icon(), LucideIcons.list_music);

    await tester.tap(modeButton);
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.repeatOne);
    expect(
      player.playbackSettingsUpdates.last.mode,
      MusicPlaybackMode.repeatOne,
    );
    expect(find.byTooltip('播放模式：单曲循环'), findsOneWidget);
    expect(icon(), LucideIcons.repeat_1);

    await tester.tap(modeButton);
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.shuffle);
    expect(find.byTooltip('播放模式：随机播放'), findsOneWidget);
    expect(icon(), LucideIcons.shuffle);

    await tester.tap(modeButton);
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.list);
    expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
    expect(icon(), LucideIcons.list_music);
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板：模式、歌曲/音量渐入渐出开关与音量滑杆', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('settings.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'set1',
        title: '设置曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    expect(find.text('播放设置'), findsOneWidget);
    expect(find.text('播放模式'), findsOneWidget);
    expect(find.text('列表播放'), findsOneWidget);
    expect(find.text('单曲循环'), findsOneWidget);
    expect(find.text('随机播放'), findsOneWidget);
    expect(find.text('歌曲渐入渐出'), findsOneWidget);
    expect(find.text('音量渐入渐出'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('music-mode-list')))
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-song-fade-toggle')),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-volume-fade-toggle')),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<Slider>(find.byKey(const ValueKey('music-volume-slider')))
          .value,
      1.0,
    );
    expect(find.text('100%'), findsOneWidget);

    final updatesBefore = player.playbackSettingsUpdates.length;
    await tester.tap(find.byKey(const ValueKey('music-mode-shuffle')));
    await tester.pump();
    expect(player.playbackSettings.mode, MusicPlaybackMode.shuffle);
    expect(player.playbackSettingsUpdates.length, updatesBefore + 1);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('music-mode-shuffle')))
          .selected,
      isTrue,
    );
    // 重复点选已生效模式不再提交更新。
    await tester.tap(find.byKey(const ValueKey('music-mode-shuffle')));
    await tester.pump();
    expect(player.playbackSettingsUpdates.length, updatesBefore + 1);

    await tester.tap(find.byKey(const ValueKey('music-song-fade-toggle')));
    await tester.pump();
    expect(player.playbackSettings.songFadeEnabled, isFalse);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('music-song-fade-toggle')),
          )
          .value,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('music-volume-fade-toggle')));
    await tester.pump();
    expect(player.playbackSettings.volumeFadeEnabled, isFalse);

    final sliderFinder = find.byKey(const ValueKey('music-volume-slider'));
    tester.widget<Slider>(sliderFinder).onChanged!(0.5);
    await tester.pump();
    expect(player.playbackSettings.volume, 0.5);
    expect(player.playbackSettingsUpdates.last.volume, 0.5);
    expect(find.text('50%'), findsOneWidget);
    expect(
      tester.widget<Slider>(sliderFinder).semanticFormatterCallback!(0.75),
      '75%',
    );

    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置面板显示方式：曲库页传入 desktopLyrics，默认桌面悬浮并可切换顶部胶囊', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final handle = tester.ensureSemantics();
    try {
      final file = audioFile('desktop-mode.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'mode1',
          title: '模式曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final desktopLyrics = _FakeDesktopLyrics();
      addTearDown(desktopLyrics.dispose);
      await mountPage(tester, player: player, desktopLyrics: desktopLyrics);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
      expect(sheet, findsOneWidget);
      final panelFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-panel'),
      );
      final capsuleFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-capsule'),
      );
      await tester.ensureVisible(panelFinder);
      await tester.pumpAndSettle();
      expect(find.text('显示方式'), findsOneWidget);
      expect(
        find.text(
          '三种方式共用悬浮窗权限与下方样式；桌面悬浮可拖动，顶部胶囊固定在状态栏下方（仿灵动岛），状态栏歌词为悬浮在状态栏区域的透明文字条；跨应用显示，轻触胶囊展开或收起',
        ),
        findsOneWidget,
      );
      expect(find.text('桌面悬浮歌词'), findsOneWidget);
      expect(find.text('顶部胶囊歌词'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(
        tester.getSemantics(panelFinder).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(capsuleFinder).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      // 关闭态提示。
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      expect(find.text('桌面歌词当前已关闭；选择显示方式后，请在播放页点顶栏「桌面歌词」按钮开启'), findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);
      // 保留原有桌面歌词样式标题、说明与入口。
      expect(find.text('桌面歌词样式'), findsOneWidget);
      expect(
        find.text(
          '桌面悬浮、顶部胶囊与状态栏歌词共用样式：字号、颜色、渐变和行数，不影响全屏歌词样式；状态栏宽度/位置在显示方式下方单独调整',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-settings-open')),
        findsOneWidget,
      );

      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(
        tester.getSemantics(capsuleFinder).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsOneWidget);

      // 开启态切回桌面悬浮，关闭态提示隐藏。
      desktopLyrics.setEnabled(true);
      await tester.pump();
      expect(disabledHintFinder, findsNothing);
      await tester.tap(panelFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.capsule,
        MusicDesktopLyricsMode.panel,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(feedbackFinder, findsNothing);

      // 注入失败：显示失败反馈并禁用，模式芯片选中新值。
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await tester.tap(capsuleFinder);
      await tester.pumpAndSettle();
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.capsule,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(find.text('桌面歌词开启失败'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);

      // 成功切换（开启态）清空失败反馈并隐藏关闭态提示。
      desktopLyrics.setDisplayModeOutcome = null;
      desktopLyrics.setEnabled(true);
      await tester.pump();
      expect(disabledHintFinder, findsNothing);
      await tester.tap(panelFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.panel);
      expect(desktopLyrics.enabled.value, isTrue);
      expect(feedbackFinder, findsNothing);
      expect(disabledHintFinder, findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('播放设置面板（曲库页）状态栏歌词：三芯片、布局滑杆写入与兜底胶囊可用', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final handle = tester.ensureSemantics();
    try {
      final file = audioFile('status-bar-mode.mp3');
      final track = trackFromMap(
        trackMap(
          id: 'statusmode1',
          title: '状态栏模式曲',
          filePath: file.path,
          addedAt: 1,
          durationMs: 60000,
        ),
      );
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final appearance = MusicAppearanceStore(library: store);
      addTearDown(appearance.dispose);
      final desktopLyrics = _FakeDesktopLyrics();
      addTearDown(desktopLyrics.dispose);
      await mountPage(
        tester,
        player: player,
        appearance: appearance,
        desktopLyrics: desktopLyrics,
      );
      await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('music-playback-settings-sheet'));
      expect(sheet, findsOneWidget);
      final panelFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-panel'),
      );
      final capsuleFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-capsule'),
      );
      final statusBarFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-status-bar'),
      );
      final layoutFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-layout'),
      );
      final feedbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-feedback'),
      );
      final disabledHintFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-mode-disabled-hint'),
      );
      await tester.ensureVisible(statusBarFinder);
      await tester.pumpAndSettle();
      expect(find.text('显示方式'), findsOneWidget);
      expect(find.text('桌面悬浮歌词'), findsOneWidget);
      expect(find.text('顶部胶囊歌词'), findsOneWidget);
      expect(find.text('状态栏歌词'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isFalse);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
      expect(layoutFinder, findsNothing);

      // 点击第三芯片：调用 setDisplayMode(statusBar)，关闭态保存偏好并显示布局区。
      await tester.tap(statusBarFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.statusBar,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.statusBar);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(panelFinder).selected, isFalse);
      expect(disabledHintFinder, findsOneWidget);
      expect(feedbackFinder, findsNothing);
      await tester.ensureVisible(layoutFinder);
      await tester.pumpAndSettle();
      expect(layoutFinder, findsOneWidget);
      expect(find.text('状态栏歌词布局'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-desktop-lyrics-status-bar-hint')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-status-bar-width-value'),
              ),
            )
            .data,
        '60%',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey(
                  'music-desktop-lyrics-status-bar-horizontal-value',
                ),
              ),
            )
            .data,
        '0 dp',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey(
                  'music-desktop-lyrics-status-bar-vertical-value',
                ),
              ),
            )
            .data,
        '0 dp',
      );

      // 滑杆写入 appearance 实时生效并更新读数。
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-width-slider'),
            ),
          )
          .onChanged!(0.55);
      await tester.pumpAndSettle();
      expect(appearance.desktopLyricsStyle.value.statusBarWidthFraction, 0.55);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('music-desktop-lyrics-status-bar-width-value'),
              ),
            )
            .data,
        '55%',
      );
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey(
                'music-desktop-lyrics-status-bar-horizontal-slider',
              ),
            ),
          )
          .onChanged!(20);
      await tester.pumpAndSettle();
      expect(
        appearance.desktopLyricsStyle.value.statusBarHorizontalOffset,
        20.0,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey(
                  'music-desktop-lyrics-status-bar-horizontal-value',
                ),
              ),
            )
            .data,
        '+20 dp',
      );
      tester
          .widget<Slider>(
            find.byKey(
              const ValueKey('music-desktop-lyrics-status-bar-vertical-slider'),
            ),
          )
          .onChanged!(-2);
      await tester.pumpAndSettle();
      expect(appearance.desktopLyricsStyle.value.statusBarVerticalOffset, -2.0);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey(
                  'music-desktop-lyrics-status-bar-vertical-value',
                ),
              ),
            )
            .data,
        '-2 dp',
      );

      // 兜底按钮：调用 setDisplayMode(capsule)，更新芯片选择并隐藏布局区。
      final fallbackFinder = find.byKey(
        const ValueKey('music-desktop-lyrics-status-bar-fallback-capsule'),
      );
      await tester.ensureVisible(fallbackFinder);
      await tester.pumpAndSettle();
      await tester.tap(fallbackFinder);
      await tester.pumpAndSettle();
      expect(desktopLyrics.setDisplayModeCalls, [
        MusicDesktopLyricsMode.statusBar,
        MusicDesktopLyricsMode.capsule,
      ]);
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);
      expect(tester.widget<ChoiceChip>(statusBarFinder).selected, isFalse);
      expect(layoutFinder, findsNothing);
      expect(feedbackFinder, findsNothing);

      // 失败时通过现有模式反馈展示，不绕过失败处理。
      await tester.ensureVisible(statusBarFinder);
      await tester.pumpAndSettle();
      await tester.tap(statusBarFinder);
      await tester.pumpAndSettle();
      expect(layoutFinder, findsOneWidget);
      desktopLyrics.setDisplayModeOutcome = MusicDesktopLyricsOutcome.failed;
      await tester.ensureVisible(fallbackFinder);
      await tester.pumpAndSettle();
      await tester.tap(fallbackFinder);
      await tester.pumpAndSettle();
      expect(
        desktopLyrics.setDisplayModeCalls.last,
        MusicDesktopLyricsMode.capsule,
      );
      expect(desktopLyrics.mode.value, MusicDesktopLyricsMode.capsule);
      expect(desktopLyrics.enabled.value, isFalse);
      expect(find.text('桌面歌词开启失败'), findsOneWidget);
      expect(feedbackFinder, findsOneWidget);
      expect(disabledHintFinder, findsOneWidget);
      expect(layoutFinder, findsNothing);
      expect(tester.widget<ChoiceChip>(capsuleFinder).selected, isTrue);

      await tester.tap(
        find.byKey(const ValueKey('music-playback-settings-close')),
      );
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('播放设置面板在 320dp 与 2.0 字号缩放下可滚动且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('small-settings.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'small1',
        title: '窄屏曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player, textScale: 2.0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    final slider = find.byKey(const ValueKey('music-volume-slider'));
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    expect(
      tester
          .getRect(find.byKey(const ValueKey('music-playback-settings-sheet')))
          .width,
      lessThanOrEqualTo(320.5),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('music-sleep-timer-custom')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-settings-sheet')),
      findsNothing,
    );
  });

  testWidgets('播放设置面板在墨水屏使用高对比黑轨/白滑块与反色选中芯片', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    einkModeNotifier.value = true;
    addTearDown(() => einkModeNotifier.value = false);
    final file = audioFile('eink-settings.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'eink-set1',
        title: '墨水屏设置曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    final palette = HomePalette.of(
      tester.element(
        find.byKey(const ValueKey('music-playback-settings-sheet')),
      ),
    );
    expect(palette.eink, isTrue);

    final selectedChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-mode-list')),
    );
    expect(selectedChip.selectedColor, palette.accentFill);
    expect(selectedChip.labelStyle?.color, palette.onAccent);
    expect(selectedChip.backgroundColor, palette.surface);
    expect(selectedChip.showCheckmark, isFalse);
    final timerOffChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-sleep-timer-off')),
    );
    expect(timerOffChip.selectedColor, palette.accentFill);
    expect(timerOffChip.labelStyle?.color, palette.onAccent);
    expect(timerOffChip.backgroundColor, palette.surface);
    final speedChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-playback-rate-1')),
    );
    expect(speedChip.selected, isTrue);
    expect(speedChip.selectedColor, palette.accentFill);
    expect(speedChip.labelStyle?.color, palette.onAccent);
    expect(speedChip.backgroundColor, palette.surface);
    final unselectedChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-mode-shuffle')),
    );
    expect(unselectedChip.labelStyle?.color, palette.ink);
    final unselectedSpeedChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('music-playback-rate-1.5')),
    );
    expect(unselectedSpeedChip.selected, isFalse);
    expect(unselectedSpeedChip.backgroundColor, palette.surface);
    expect(unselectedSpeedChip.labelStyle?.color, palette.ink);

    for (final key in const [
      'music-song-fade-toggle',
      'music-volume-fade-toggle',
    ]) {
      final tile = tester.widget<SwitchListTile>(find.byKey(ValueKey(key)));
      expect(tile.activeThumbColor, palette.onAccent, reason: key);
      expect(tile.activeTrackColor, palette.accentFill, reason: key);
      expect(tile.inactiveThumbColor, palette.ink, reason: key);
      expect(tile.inactiveTrackColor, palette.surface, reason: key);
    }
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('music-volume-slider')),
    );
    expect(slider.activeColor, palette.accentFill);
    expect(slider.inactiveColor, const Color(0xFFBDBDBD));
    expect(slider.thumbColor, palette.accentFill);
    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置定时关闭：播完当前曲、自定义时长校验/倒计时与取消', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('sleep-settings.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'sleep1',
        title: '定时曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();

    final offFinder = find.byKey(const ValueKey('music-sleep-timer-off'));
    final endFinder = find.byKey(const ValueKey('music-sleep-timer-end'));
    final customFinder = find.byKey(const ValueKey('music-sleep-timer-custom'));
    final noteFinder = find.byKey(const ValueKey('music-sleep-timer-note'));
    final countdownFinder = find.byKey(
      const ValueKey('music-sleep-timer-countdown'),
    );
    await tester.ensureVisible(offFinder);
    await tester.pumpAndSettle();
    expect(find.text('定时关闭'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('播完当前曲后关闭'), findsOneWidget);
    expect(find.text('自定义时长…'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(offFinder).selected, isTrue);
    expect(noteFinder, findsNothing);
    expect(countdownFinder, findsNothing);

    // 播完当前曲后关闭。
    await tester.tap(endFinder);
    await tester.pump();
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);
    expect(tester.widget<ChoiceChip>(endFinder).selected, isTrue);
    expect(tester.widget<ChoiceChip>(offFinder).selected, isFalse);
    expect(noteFinder, findsOneWidget);
    expect(find.text('当前曲目播完后停止播放'), findsOneWidget);
    expect(countdownFinder, findsNothing);

    // 自定义时长：非法输入（0 / 601）阻止确认并提示；有效 15 分钟生效。
    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-sleep-timer-dialog')),
      findsOneWidget,
    );
    expect(find.text('自定义定时关闭'), findsOneWidget);
    final field = find.byKey(const ValueKey('music-sleep-timer-minutes-field'));
    final confirm = find.byKey(const ValueKey('music-sleep-timer-confirm'));
    await tester.enterText(field, '0');
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text('请输入 1–600 之间的分钟数'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-sleep-timer-dialog')),
      findsOneWidget,
    );

    await tester.enterText(field, '601');
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text('请输入 1–600 之间的分钟数'), findsOneWidget);

    // 四位输入不能被静默截断为合法值，应按范围校验拒绝。
    await tester.enterText(field, '1000');
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text('请输入 1–600 之间的分钟数'), findsOneWidget);
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.endOfTrack);

    await tester.enterText(field, '15');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-sleep-timer-dialog')),
      findsNothing,
    );
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
    expect(player.sleepTimer.value.remaining, const Duration(minutes: 15));
    expect(tester.widget<ChoiceChip>(customFinder).selected, isTrue);
    expect(noteFinder, findsNothing);
    expect(countdownFinder, findsOneWidget);
    expect(find.text('剩余 15:00 后关闭播放'), findsOneWidget);

    // 倒计时文本随后续状态更新。
    player.sleepTimer.value = const MusicSleepTimerState.duration(
      remaining: Duration(minutes: 14, seconds: 59),
    );
    await tester.pump();
    expect(find.text('剩余 14:59 后关闭播放'), findsOneWidget);

    // 再次打开对话框取消不改变当前计时；随后关闭定时。
    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-sleep-timer-cancel')));
    await tester.pumpAndSettle();
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
    expect(find.text('剩余 14:59 后关闭播放'), findsOneWidget);

    await tester.ensureVisible(offFinder);
    await tester.tap(offFinder);
    await tester.pump();
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.off);
    expect(tester.widget<ChoiceChip>(offFinder).selected, isTrue);
    expect(noteFinder, findsNothing);
    expect(countdownFinder, findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放设置倍速：预设档位、自定义倍数校验与取消', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('rate-settings.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'rate1',
        title: '倍速曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 120000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();

    String rateValue() => tester
        .widget<Text>(find.byKey(const ValueKey('music-playback-rate-value')))
        .data!;
    final customFinder = find.byKey(
      const ValueKey('music-playback-rate-custom'),
    );
    await tester.ensureVisible(customFinder);
    await tester.pumpAndSettle();
    expect(find.text('播放速度'), findsOneWidget);
    expect(rateValue(), '1×');
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-1')),
          )
          .selected,
      isTrue,
    );
    for (final key in const [
      'music-playback-rate-0.5',
      'music-playback-rate-0.75',
      'music-playback-rate-1.25',
      'music-playback-rate-1.5',
      'music-playback-rate-2',
      'music-playback-rate-3',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }
    expect(tester.widget<ChoiceChip>(customFinder).selected, isFalse);

    // 预设档位即时生效，重复点选当前档位不重复提交。
    final rateOneHalf = find.byKey(const ValueKey('music-playback-rate-1.5'));
    await tester.ensureVisible(rateOneHalf);
    await tester.pumpAndSettle();
    await tester.tap(rateOneHalf);
    await tester.pump();
    expect(player.playbackSettings.playbackRate, 1.5);
    expect(rateValue(), '1.5×');
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-1.5')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-1')),
          )
          .selected,
      isFalse,
    );
    final updatesAfterPreset = player.playbackSettingsUpdates.length;
    await tester.tap(rateOneHalf);
    await tester.pump();
    expect(player.playbackSettingsUpdates.length, updatesAfterPreset);

    // 自定义倍数：非法输入（0 / 3.1 / 超过两位小数）阻止确认并提示。
    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsOneWidget,
    );
    expect(find.text('自定义播放速度'), findsOneWidget);
    final field = find.byKey(const ValueKey('music-playback-rate-field'));
    final confirm = find.byKey(const ValueKey('music-playback-rate-confirm'));
    final fieldWidget = tester.widget<TextField>(field);
    expect(fieldWidget.controller?.text, '1.5');
    expect(
      fieldWidget.controller?.selection,
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
    expect(fieldWidget.decoration?.helperMaxLines, 3);
    expect(fieldWidget.decoration?.errorMaxLines, 4);
    expect(find.text('0.5–3.0 倍，最多两位小数'), findsOneWidget);

    for (final invalid in const ['0', '3.1', '1.234', '.', '']) {
      await tester.enterText(field, invalid);
      await tester.tap(confirm);
      await tester.pump();
      expect(
        find.text('请输入 0.5–3.0 之间的倍数（最多两位小数）'),
        findsOneWidget,
        reason: invalid,
      );
      expect(
        find.byKey(const ValueKey('music-playback-rate-dialog')),
        findsOneWidget,
      );
      expect(player.playbackSettings.playbackRate, 1.5);
    }

    await tester.enterText(field, '1.2');
    await tester.pump();
    expect(find.text('请输入 0.5–3.0 之间的倍数（最多两位小数）'), findsNothing);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsNothing,
    );
    expect(player.playbackSettings.playbackRate, 1.2);
    expect(rateValue(), '1.2×');
    expect(tester.widget<ChoiceChip>(customFinder).selected, isTrue);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-1.5')),
          )
          .selected,
      isFalse,
    );

    // 重开弹窗预填当前自定义值并全选；取消不改变当前倍速。
    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    final reopened = tester.widget<TextField>(field);
    expect(reopened.controller?.text, '1.2');
    expect(
      reopened.controller?.selection,
      const TextSelection(baseOffset: 0, extentOffset: 3),
    );
    await tester.enterText(field, '2.5');
    await tester.tap(find.byKey(const ValueKey('music-playback-rate-cancel')));
    await tester.pumpAndSettle();
    expect(player.playbackSettings.playbackRate, 1.2);
    expect(tester.widget<ChoiceChip>(customFinder).selected, isTrue);

    // 边界输入：.5 通过键盘完成键提交，与预设 0.5 合并选中；
    // 3. 按 3.0 接受；1.50 与预设 1.5 合并选中（自定义芯片取消）。
    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    await tester.enterText(field, '.5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsNothing,
    );
    expect(player.playbackSettings.playbackRate, 0.5);
    expect(rateValue(), '0.5×');
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-0.5')),
          )
          .selected,
      isTrue,
    );
    expect(tester.widget<ChoiceChip>(customFinder).selected, isFalse);

    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    await tester.enterText(field, '3.');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(player.playbackSettings.playbackRate, 3.0);
    expect(rateValue(), '3×');
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-3')),
          )
          .selected,
      isTrue,
    );
    expect(tester.widget<ChoiceChip>(customFinder).selected, isFalse);

    await tester.ensureVisible(customFinder);
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    await tester.enterText(field, '1.50');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(player.playbackSettings.playbackRate, 1.5);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('music-playback-rate-1.5')),
          )
          .selected,
      isTrue,
    );
    expect(tester.widget<ChoiceChip>(customFinder).selected, isFalse);

    // 预设 1× 恢复默认。
    final rateOne = find.byKey(const ValueKey('music-playback-rate-1'));
    await tester.ensureVisible(rateOne);
    await tester.pumpAndSettle();
    await tester.tap(rateOne);
    await tester.pump();
    expect(player.playbackSettings.playbackRate, 1.0);
    expect(rateValue(), '1×');
    expect(tester.widget<ChoiceChip>(customFinder).selected, isFalse);

    await tester.tap(
      find.byKey(const ValueKey('music-playback-settings-close')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('倍速自定义弹窗在 320dp 与 2.0 字号缩放下可滚动不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('rate-small.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'rate-small1',
        title: '窄屏倍速曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player, textScale: 2.0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    final customFinder = find.byKey(
      const ValueKey('music-playback-rate-custom'),
    );
    await tester.ensureVisible(customFinder);
    await tester.pumpAndSettle();
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    final field = find.byKey(const ValueKey('music-playback-rate-field'));
    final confirm = find.byKey(const ValueKey('music-playback-rate-confirm'));
    await tester.enterText(field, '0');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('请输入 0.5–3.0 之间的倍数（最多两位小数）'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(field, '2.25');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsNothing,
    );
    expect(player.playbackSettings.playbackRate, 2.25);
    expect(tester.widget<ChoiceChip>(customFinder).selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('倍速面板与弹窗在英文 320dp 与 2.0 字号缩放下不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('rate-small-en.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'rate-small-en1',
        title: 'Narrow English track',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(
      tester,
      player: player,
      textScale: 2.0,
      locale: const Locale('en', 'US'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    final customFinder = find.byKey(
      const ValueKey('music-playback-rate-custom'),
    );
    await tester.ensureVisible(customFinder);
    await tester.pumpAndSettle();
    expect(find.text('Playback speed'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('music-playback-rate-value')))
          .data,
      '1×',
    );
    expect(tester.takeException(), isNull);

    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsOneWidget,
    );
    expect(find.text('Custom playback speed'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final field = find.byKey(const ValueKey('music-playback-rate-field'));
    final confirm = find.byKey(const ValueKey('music-playback-rate-confirm'));
    final decoration = tester.widget<TextField>(field).decoration;
    expect(decoration?.helperMaxLines, 3);
    expect(decoration?.errorMaxLines, 4);

    await tester.enterText(field, '0');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a speed from 0.5× to 3.0× (up to 2 decimal places)'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.enterText(field, '2.25');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playback-rate-dialog')),
      findsNothing,
    );
    expect(player.playbackSettings.playbackRate, 2.25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('定时关闭自定义弹窗在 320dp 与 2.0 字号缩放下可滚动不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('sleep-small.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'sleep-small1',
        title: '窄屏定时曲',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player, textScale: 2.0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playback-settings')));
    await tester.pumpAndSettle();
    final customFinder = find.byKey(const ValueKey('music-sleep-timer-custom'));
    await tester.ensureVisible(customFinder);
    await tester.pumpAndSettle();
    await tester.tap(customFinder);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-sleep-timer-dialog')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    final field = find.byKey(const ValueKey('music-sleep-timer-minutes-field'));
    final confirm = find.byKey(const ValueKey('music-sleep-timer-confirm'));
    await tester.enterText(field, '0');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('请输入 1–600 之间的分钟数'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(field, '15');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-sleep-timer-dialog')),
      findsNothing,
    );
    expect(player.sleepTimer.value.mode, MusicSleepTimerMode.duration);
    expect(player.sleepTimer.value.remaining, const Duration(minutes: 15));
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近播放：列表顺序、点击播放最近队列、清空与空态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fa = audioFile('recent-a.mp3');
    final fb = audioFile('recent-b.mp3');
    final fc = audioFile('recent-c.mp3');
    final a = trackFromMap(
      trackMap(
        id: 'recent-a',
        title: '最近歌曲A',
        filePath: fa.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    final b = trackFromMap(
      trackMap(
        id: 'recent-b',
        title: '最近歌曲B',
        filePath: fb.path,
        addedAt: 2,
        durationMs: 60000,
      ),
    );
    final c = trackFromMap(
      trackMap(
        id: 'recent-c',
        title: '最近歌曲C',
        filePath: fc.path,
        addedAt: 3,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [a, b, c], recentIds: [c.id, a.id]);
    final player = _FakePlayer([a, b, c]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('music-section-recent')), findsOneWidget);
    expect(find.text('最近播放'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    expect(find.text('最近播放'), findsNWidgets(2));
    final rowC = find.byKey(ValueKey('music-recent-track-${c.id}'));
    final rowA = find.byKey(ValueKey('music-recent-track-${a.id}'));
    expect(rowC, findsOneWidget);
    expect(rowA, findsOneWidget);
    expect(find.byKey(ValueKey('music-recent-track-${b.id}')), findsNothing);
    expect(tester.getTopLeft(rowC).dy, lessThan(tester.getTopLeft(rowA).dy));
    expect(find.byKey(const ValueKey('music-recent-clear')), findsOneWidget);

    await tester.tap(rowA);
    await tester.pumpAndSettle();
    expect(player.current?.id, a.id);
    expect(player.queue.map((item) => item.id).toList(), [c.id, a.id]);

    await tester.tap(find.byKey(const ValueKey('music-recent-clear')));
    await tester.pumpAndSettle();
    expect(store.recentPlayedIds(), isEmpty);
    expect(find.byKey(const ValueKey('music-recent-clear')), findsNothing);
    expect(find.byKey(const ValueKey('music-recent-empty')), findsOneWidget);
    expect(find.text('还没有播放记录'), findsOneWidget);
    expect(find.text('播放过的歌曲会按最近顺序显示在这里'), findsOneWidget);
    expect(find.text('已清空播放记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近播放：无记录空态、删除曲目移除记录与空曲库提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('recent-del.mp3');
    final a = trackFromMap(
      trackMap(
        id: 'recent-del-a',
        title: '会被删除的曲目',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [a]);
    final player = _FakePlayer([a]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-recent-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-recent-clear')), findsNothing);
    expect(tester.takeException(), isNull);
    await unmountPage(tester);

    store = _FakeStore(tracks: [a], recentIds: [a.id]);
    final player2 = _FakePlayer([a]);
    await mountPage(tester, player: player2);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('music-recent-track-${a.id}')), findsOneWidget);
    await store.remove(a);
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('music-recent-track-${a.id}')), findsNothing);
    expect(store.recentPlayedIds(), isEmpty);
    await unmountPage(tester);

    store = _FakeStore();
    final player3 = _FakePlayer(const []);
    await mountPage(tester, player: player3);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    expect(find.text(_emptyMessage), findsOneWidget);
    expect(find.text('导入音频'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近播放：320dp 与 2.0 字号下长标题列表不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('recent-narrow.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'recent-narrow1',
        title: '很长的最近播放歌曲标题' * 6,
        artist: '很长的歌手名' * 5,
        album: '专辑',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track], recentIds: [track.id]);
    final player = _FakePlayer([track]);
    await mountPage(tester, player: player, textScale: 2.0);
    await tester.pumpAndSettle();
    final chip = find.byKey(const ValueKey('music-section-recent'));
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey('music-recent-track-${track.id}')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-recent-clear')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近播放空态在 320dp 与 2.0/3.0 字号下可滚动不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('recent-empty-small.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'recent-empty-small1',
        title: '空态曲目',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    for (final scale in const [2.0, 3.0]) {
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      await mountPage(tester, player: player, textScale: scale);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-section-recent')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-recent-empty')),
        findsOneWidget,
        reason: '$scale',
      );
      expect(find.byKey(const ValueKey('music-recent-clear')), findsNothing);
      expect(tester.takeException(), isNull, reason: '$scale');
      await unmountPage(tester);
    }
  });

  testWidgets('分段栏在 320dp 大字号下折行显示最近播放（中英文）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('recent-tab-small.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'recent-tab-small1',
        title: '分段栏曲目',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    for (final locale in const [Locale('zh', 'CN'), Locale('en', 'US')]) {
      store = _FakeStore(tracks: [track], recentIds: [track.id]);
      final player = _FakePlayer([track]);
      await mountPage(tester, player: player, textScale: 2.0, locale: locale);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final recentChip = find.byKey(const ValueKey('music-section-recent'));
      expect(recentChip, findsOneWidget);
      final rect = tester.getRect(recentChip);
      expect(rect.left, greaterThanOrEqualTo(0), reason: '$locale');
      expect(rect.right, lessThanOrEqualTo(320.5), reason: '$locale');
      expect(rect.top, greaterThanOrEqualTo(0), reason: '$locale');
      expect(rect.bottom, lessThanOrEqualTo(640.5), reason: '$locale');
      // 不调用 ensureVisible：芯片本身就应在视口内可点。
      await tester.tap(recentChip);
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey('music-recent-track-${track.id}')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    }
  });

  testWidgets('最近播放：失效记录可清空，清空失败保留记录并提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = audioFile('recent-stale.mp3');
    final track = trackFromMap(
      trackMap(
        id: 'recent-stale1',
        title: '有效曲目',
        filePath: file.path,
        addedAt: 1,
        durationMs: 60000,
      ),
    );
    store = _FakeStore(tracks: [track], recentIds: ['ghost-id']);
    var player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('music-recent-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-recent-clear')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music-recent-clear')));
    await tester.pumpAndSettle();
    expect(store.recentPlayedIds(), isEmpty);
    expect(find.byKey(const ValueKey('music-recent-clear')), findsNothing);
    expect(find.text('已清空播放记录'), findsOneWidget);
    await unmountPage(tester);

    store = _FakeStore(tracks: [track], recentIds: [track.id])
      ..failClearRecent = true;
    player = _FakePlayer([track]);
    await mountPage(tester, player: player);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-section-recent')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-recent-clear')));
    await tester.pumpAndSettle();
    expect(find.text('清空播放记录失败，请重试'), findsOneWidget);
    expect(store.recentPlayedIds(), [track.id]);
    expect(
      find.byKey(ValueKey('music-recent-track-${track.id}')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-recent-clear')), findsOneWidget);

    store.failClearRecent = false;
    await tester.tap(find.byKey(const ValueKey('music-recent-clear')));
    await tester.pumpAndSettle();
    expect(store.recentPlayedIds(), isEmpty);
    expect(find.byKey(const ValueKey('music-recent-empty')), findsOneWidget);
    expect(find.text('已清空播放记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('曲库歌曲搜索（§21）', () {
    MusicTrack searchTrack(
      String id, {
      required String title,
      String artist = '',
      String album = '',
      int addedAt = 0,
      int durationMs = 60000,
    }) {
      final file = audioFile('$id.mp3');
      return trackFromMap(
        trackMap(
          id: id,
          title: title,
          artist: artist,
          album: album,
          filePath: file.path,
          addedAt: addedAt,
          durationMs: durationMs,
        ),
      );
    }

    testWidgets('歌曲分段常驻搜索栏：中英文/多词/全角/标点过滤、计数与清空', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack(
            'sr1',
            title: '晴天',
            artist: '周杰伦',
            album: '叶惠美',
            addedAt: 1,
          ),
          searchTrack(
            'sr2',
            title: 'Shape of You',
            artist: 'Ed Sheeran',
            album: 'Divide',
            addedAt: 2,
          ),
          searchTrack(
            'sr3',
            title: '稻香',
            artist: '周杰伦',
            album: '魔杰座',
            addedAt: 3,
          ),
        ],
      );
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      expect(field, findsOneWidget);
      expect(find.text('搜索歌曲、歌手或专辑'), findsOneWidget);
      expect(
        find.descendant(of: field, matching: find.byIcon(LucideIcons.search)),
        findsOneWidget,
      );
      for (final id in const ['sr1', 'sr2', 'sr3']) {
        expect(find.byKey(ValueKey('music-track-$id')), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsNothing,
      );
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('music-track-sr1'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('music-track-sr2'))).dy,
        ),
      );
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('music-track-sr2'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('music-track-sr3'))).dy,
        ),
      );

      // 中文标题/歌手。
      await tester.enterText(field, '晴天');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-sr1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sr2')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-sr3')), findsNothing);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);
      final clear = find.byKey(const ValueKey('music-library-search-clear'));
      expect(clear, findsOneWidget);
      expect(find.byTooltip('清空搜索'), findsOneWidget);

      // 英文大小写、多词 AND 与全角 ASCII/全角空格。
      for (final query in const [
        'shape',
        'SHAPE OF',
        'ed sheeran',
        'divide',
        'ｓｈａｐｅ　ｏｆ',
      ]) {
        await tester.enterText(field, query);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('music-track-sr2')),
          findsOneWidget,
          reason: query,
        );
        expect(
          find.byKey(const ValueKey('music-track-sr1')),
          findsNothing,
          reason: query,
        );
        expect(
          find.byKey(const ValueKey('music-track-sr3')),
          findsNothing,
          reason: query,
        );
        expect(find.text('找到 1 首歌曲'), findsOneWidget, reason: query);
      }

      // 多关键词跨字段 AND（歌手 + 标题/专辑），中英文标点作分隔。
      await tester.enterText(field, '周杰伦');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-sr1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sr2')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-sr3')), findsOneWidget);
      expect(find.text('找到 2 首歌曲'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('music-track-sr1'))).dy,
        lessThan(
          tester.getTopLeft(find.byKey(const ValueKey('music-track-sr3'))).dy,
        ),
      );
      for (final query in const ['周杰伦 稻香', '周杰伦·稻香', '稻香，周杰伦。']) {
        await tester.enterText(field, query);
        await tester.pump();
        expect(
          find.byKey(const ValueKey('music-track-sr3')),
          findsOneWidget,
          reason: query,
        );
        expect(
          find.byKey(const ValueKey('music-track-sr1')),
          findsNothing,
          reason: query,
        );
        expect(find.text('找到 1 首歌曲'), findsOneWidget, reason: query);
      }
      await tester.enterText(field, '周杰伦 叶惠美');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-sr1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sr3')), findsNothing);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);

      // 空白/纯标点查询视为无搜索：全部显示，不计数也不显示清空按钮。
      for (final query in const ['   ', '·', '，。', '  ·  ']) {
        await tester.enterText(field, query);
        await tester.pump();
        for (final id in const ['sr1', 'sr2', 'sr3']) {
          expect(
            find.byKey(ValueKey('music-track-$id')),
            findsOneWidget,
            reason: query,
          );
        }
        expect(
          find.byKey(const ValueKey('music-library-search-count')),
          findsNothing,
          reason: query,
        );
        expect(
          find.byKey(const ValueKey('music-library-search-clear')),
          findsNothing,
          reason: query,
        );
      }

      // 清空按钮恢复完整列表与初始状态。
      await tester.enterText(field, '晴天');
      await tester.pump();
      expect(clear, findsOneWidget);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller?.text, isEmpty);
      for (final id in const ['sr1', 'sr2', 'sr3']) {
        expect(find.byKey(ValueKey('music-track-$id')), findsOneWidget);
      }
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('歌曲搜索无结果：空态、计数 0、提示与空态清空恢复', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('nr1', title: '晴天', addedAt: 1),
          searchTrack('nr2', title: '稻香', addedAt: 2),
        ],
      );
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '不存在');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-nr1')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-nr2')), findsNothing);
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsOneWidget,
      );
      expect(find.text('没有找到匹配的歌曲'), findsOneWidget);
      expect(find.text('换个关键词试试，中英文均可搜索'), findsOneWidget);
      expect(find.text('找到 0 首歌曲'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsOneWidget,
      );
      final emptyClear = find.byKey(
        const ValueKey('music-library-search-empty-clear'),
      );
      expect(emptyClear, findsOneWidget);
      expect(
        find.ancestor(
          of: emptyClear,
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: emptyClear, matching: find.text('清空搜索')),
        findsOneWidget,
      );
      await tester.tap(emptyClear);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller?.text, isEmpty);
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('music-track-nr1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-nr2')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('无结果空态可滚动并预留底部 viewPadding 安全区', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(tracks: [searchTrack('bi1', title: '晴天', addedAt: 1)]);
      await mountPage(
        tester,
        mediaPadding: const EdgeInsets.only(bottom: 48),
        mediaViewPadding: const EdgeInsets.only(bottom: 48),
      );
      await tester.enterText(
        find.byKey(const ValueKey('music-library-search-field')),
        '不存在',
      );
      await tester.pump();
      final clear = find.byKey(
        const ValueKey('music-library-search-empty-clear'),
      );
      expect(clear, findsOneWidget);
      expect(tester.getRect(clear).bottom, lessThanOrEqualTo(844 - 48));
      final scroll = find.ancestor(
        of: find.byKey(const ValueKey('music-library-search-empty')),
        matching: find.byType(SingleChildScrollView),
      );
      expect(scroll, findsOneWidget);
      expect(
        tester
            .widget<SingleChildScrollView>(scroll)
            .padding
            ?.resolve(TextDirection.ltr)
            .bottom,
        72.0,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('点击过滤结果以当前可见列表为播放队列并重定位索引', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('q1', title: '晴天', artist: '周杰伦', addedAt: 1),
          searchTrack(
            'q2',
            title: 'Shape of You',
            artist: 'Ed Sheeran',
            addedAt: 2,
          ),
          searchTrack('q3', title: '稻香', artist: '周杰伦', addedAt: 3),
        ],
      );
      final player = _FakePlayer(const <MusicTrack>[]);
      await mountPage(tester, player: player);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '周杰伦');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('music-track-q3')));
      await tester.pump();
      expect(player.queue.map((t) => t.id).toList(), ['q1', 'q3']);
      expect(player.current?.id, 'q3');

      await tester.enterText(field, 'shape');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('music-track-q2')));
      await tester.pump();
      expect(player.queue.map((t) => t.id).toList(), ['q2']);
      expect(player.current?.id, 'q2');

      await tester.tap(
        find.byKey(const ValueKey('music-library-search-clear')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('music-track-q1')));
      await tester.pump();
      expect(player.queue.map((t) => t.id).toList(), ['q1', 'q2', 'q3']);
      expect(player.current?.id, 'q1');
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('搜索中收藏、长按加入歌单与删除仍作用于真实曲目且保留查询', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('act1', title: '晴天', artist: '周杰伦', addedAt: 1),
          searchTrack(
            'act2',
            title: 'Shape of You',
            artist: 'Ed Sheeran',
            addedAt: 2,
          ),
          searchTrack('act3', title: '稻香', artist: '周杰伦', addedAt: 3),
        ],
      );
      final commute = await store.createPlaylist('通勤');
      final player = _FakePlayer(const <MusicTrack>[]);
      await mountPage(tester, player: player);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '周杰伦');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-act1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-act2')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-act3')), findsOneWidget);

      // 收藏真实曲目后查询保留、过滤结果与计数刷新。
      await tester.tap(find.byKey(const ValueKey('music-favorite-act1')));
      await tester.pumpAndSettle();
      expect(store.isFavorite('act1'), isTrue);
      expect(tester.widget<TextField>(field).controller?.text, '周杰伦');
      expect(find.text('找到 2 首歌曲'), findsOneWidget);

      // 长按过滤结果仍加入真实曲目。
      await tester.longPress(find.byKey(const ValueKey('music-track-act3')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(ValueKey('music-add-to-playlist-${commute.id}')),
      );
      await tester.pumpAndSettle();
      expect(store.playlistById(commute.id)?.trackIds, ['act3']);
      expect(
        find.byKey(const ValueKey('music-add-to-playlist-sheet')),
        findsNothing,
      );
      expect(tester.widget<TextField>(field).controller?.text, '周杰伦');
      expect(find.text('找到 2 首歌曲'), findsOneWidget);

      // 删除真实曲目后按查询重新过滤/计数。
      await tester.tap(find.byKey(const ValueKey('music-delete-act3')));
      await tester.pumpAndSettle();
      expect(find.text('删除歌曲'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '删除'));
      await tester.pumpAndSettle();
      expect(store.removeCalls, 1);
      expect(find.byKey(const ValueKey('music-track-act3')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-act1')), findsOneWidget);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller?.text, '周杰伦');
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('store 变更刷新后保留查询并重新过滤（新增/移除/全部不匹配）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('rf1', title: '晴天', artist: '周杰伦', addedAt: 1),
          searchTrack('rf2', title: '稻香', artist: '周杰伦', addedAt: 2),
        ],
      );
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '周杰伦');
      await tester.pump();
      expect(find.text('找到 2 首歌曲'), findsOneWidget);

      // 外部新增匹配曲目。
      store._tracks.add(
        searchTrack('rf3', title: '晴天娃娃', artist: '周杰伦', addedAt: 3),
      );
      store.changes.value++;
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller?.text, '周杰伦');
      expect(find.byKey(const ValueKey('music-track-rf3')), findsOneWidget);
      expect(find.text('找到 3 首歌曲'), findsOneWidget);

      // 外部移除一条匹配曲目。
      store._tracks.removeWhere((track) => track.id == 'rf1');
      store.changes.value++;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-track-rf1')), findsNothing);
      expect(find.text('找到 2 首歌曲'), findsOneWidget);

      // 仅剩不匹配曲目 → 0 结果空态仍保留查询。
      store._tracks.add(
        searchTrack(
          'rf4',
          title: 'Shape of You',
          artist: 'Ed Sheeran',
          addedAt: 4,
        ),
      );
      store._tracks.removeWhere(
        (track) => track.id == 'rf2' || track.id == 'rf3',
      );
      store.changes.value++;
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsOneWidget,
      );
      expect(find.text('找到 0 首歌曲'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller?.text, '周杰伦');

      // 新增匹配曲目 → 空态消失并直接显示过滤结果。
      store._tracks.add(
        searchTrack('rf5', title: '晴天', artist: '周杰伦', addedAt: 5),
      );
      store.changes.value++;
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('music-track-rf5')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-rf4')), findsNothing);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('切换分段保留查询但非歌曲分段不显示搜索栏', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('sw1', title: '晴天', addedAt: 1),
          searchTrack('sw2', title: '稻香', addedAt: 2),
        ],
      );
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '稻香');
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-sw2')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sw1')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('music-section-playlists')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-library-search-field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-playlist-create')),
        findsOneWidget,
      );
      expect(find.text('找到 1 首歌曲'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('music-section-recent')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-library-search-field')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('music-recent-empty')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('music-section-songs')));
      await tester.pumpAndSettle();
      final restored = find.byKey(const ValueKey('music-library-search-field'));
      expect(restored, findsOneWidget);
      expect(tester.widget<TextField>(restored).controller?.text, '稻香');
      expect(find.byKey(const ValueKey('music-track-sw2')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sw1')), findsNothing);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('music-library-search-clear')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-track-sw1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-sw2')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('输入法组词中暂缓过滤，上屏后再应用查询', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(
        tracks: [
          searchTrack('ime1', title: '晴天', addedAt: 1),
          searchTrack('ime2', title: '稻香', addedAt: 2),
        ],
      );
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '晴天',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-ime1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-ime2')), findsNothing);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);

      // 组词中：暂缓过滤，保持上一次结果与计数，不闪烁空态。
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'dao',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 0, end: 3),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-ime1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-ime2')), findsNothing);
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsNothing,
      );
      expect(find.text('找到 1 首歌曲'), findsOneWidget);

      // 上屏（composing 收起）后应用新查询。
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '稻香',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('music-track-ime1')), findsNothing);
      expect(find.byKey(const ValueKey('music-track-ime2')), findsOneWidget);
      expect(find.text('找到 1 首歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('空曲库保持原空态且不显示搜索栏；清空曲库后也收起搜索栏', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore();
      await mountPage(tester);
      expect(find.text(_emptyMessage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-library-search-field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsNothing,
      );
      await unmountPage(tester);

      store = _FakeStore(tracks: [searchTrack('em1', title: '晴天', addedAt: 1)]);
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '晴天');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsOneWidget,
      );
      store._tracks.clear();
      store.changes.value++;
      await tester.pumpAndSettle();
      expect(find.text(_emptyMessage), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music-library-search-field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('music-library-search-empty')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('搜索栏语义标签与清空提示', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        store = _FakeStore(
          tracks: [searchTrack('sm1', title: '晴天', addedAt: 1)],
        );
        await mountPage(tester);
        final field = find.byKey(const ValueKey('music-library-search-field'));
        final editable = find.descendant(
          of: field,
          matching: find.byType(EditableText),
        );
        final node = tester.getSemantics(editable);
        expect(node.label, '搜索歌曲、歌手或专辑');
        await tester.enterText(field, '晴天');
        await tester.pump();
        expect(
          find.byKey(const ValueKey('music-library-search-clear')),
          findsOneWidget,
        );
        expect(find.byTooltip('清空搜索'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
      await unmountPage(tester);
    });

    testWidgets('320dp 短屏 + 2.0/3.0 字号：搜索栏、计数与无结果空态不溢出（中英文）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final config in const <(Locale, double)>[
        (Locale('zh', 'CN'), 2.0),
        (Locale('zh', 'CN'), 3.0),
        (Locale('en', 'US'), 2.0),
      ]) {
        final (locale, scale) = config;
        final id = 'srch-tiny-${locale.languageCode}-$scale';
        final file = audioFile('$id.mp3');
        final track = trackFromMap(
          trackMap(
            id: id,
            title: '很长的歌曲标题' * 4,
            artist: '很长的歌手名' * 3,
            album: '专辑',
            filePath: file.path,
            addedAt: 1,
            durationMs: 60000,
          ),
        );
        store = _FakeStore(tracks: [track]);
        final player = _FakePlayer([track]);
        await mountPage(
          tester,
          player: player,
          textScale: scale,
          locale: locale,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$locale $scale');
        final field = find.byKey(const ValueKey('music-library-search-field'));
        expect(field, findsOneWidget, reason: '$locale $scale');
        expect(
          find.byKey(const ValueKey('music-player-bar')),
          findsOneWidget,
          reason: '$locale $scale',
        );

        await tester.enterText(field, '不存在');
        await tester.pump();
        expect(
          find.byKey(
            const ValueKey('music-library-search-empty'),
            skipOffstage: false,
          ),
          findsOneWidget,
          reason: '$locale $scale',
        );
        expect(
          find.byKey(const ValueKey('music-library-search-count')),
          findsOneWidget,
          reason: '$locale $scale',
        );
        expect(tester.takeException(), isNull, reason: '$locale $scale');

        final emptyClear = find.byKey(
          const ValueKey('music-library-search-empty-clear'),
          skipOffstage: false,
        );
        await tester.ensureVisible(emptyClear);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('music-library-search-empty')),
          findsOneWidget,
          reason: '$locale $scale',
        );
        // 极短屏可视高度可能小于按钮高度：点击按钮与滚动视口交集中心。
        final scrollRect = tester.getRect(find.byType(CustomScrollView));
        final clearRect = tester.getRect(emptyClear);
        final visibleTop = clearRect.top > scrollRect.top
            ? clearRect.top
            : scrollRect.top;
        final visibleBottom = clearRect.bottom < scrollRect.bottom
            ? clearRect.bottom
            : scrollRect.bottom;
        expect(
          visibleBottom,
          greaterThan(visibleTop),
          reason: '$locale $scale',
        );
        await tester.tapAt(
          Offset(clearRect.center.dx, (visibleTop + visibleBottom) / 2),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$locale $scale');
        // 清空后回到完整列表；极短屏可滚动分支中头部可能已滚出视口，按在树判断。
        expect(
          tester
              .widget<TextField>(
                find.byKey(
                  const ValueKey('music-library-search-field'),
                  skipOffstage: false,
                ),
              )
              .controller
              ?.text,
          isEmpty,
          reason: '$locale $scale',
        );
        expect(
          find.byKey(
            const ValueKey('music-library-search-empty'),
            skipOffstage: false,
          ),
          findsNothing,
          reason: '$locale $scale',
        );
        expect(
          find.byKey(
            const ValueKey('music-library-search-count'),
            skipOffstage: false,
          ),
          findsNothing,
          reason: '$locale $scale',
        );
        await unmountPage(tester);
      }
    });

    testWidgets('搜索聚焦后键盘抬起：固定栏隐藏但搜索框不重建、焦点保持且可继续输入', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final sunny = searchTrack('kbtr1', title: '晴天', addedAt: 1);
      final rainy = searchTrack('kbtr2', title: '雨天', addedAt: 2);
      store = _FakeStore(tracks: [sunny, rainy]);
      await mountPage(
        tester,
        player: _FakePlayer([sunny, rainy]),
        textScale: 2.0,
      );
      final field = find.byKey(const ValueKey('music-library-search-field'));
      expect(field, findsOneWidget);
      expect(find.byKey(const ValueKey('music-section-songs')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-player-bar')), findsOneWidget);

      await tester.tap(field);
      await tester.pump();
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final stateBefore = tester.state<EditableTextState>(editable);
      expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);

      // 模拟软键盘弹出：页面改为隐藏固定栏并收缩，搜索框必须保持同一 State。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final fieldAfter = find.byKey(
        const ValueKey('music-library-search-field'),
      );
      expect(fieldAfter, findsOneWidget);
      expect(find.byKey(const ValueKey('music-section-songs')), findsNothing);
      expect(find.byKey(const ValueKey('music-player-bar')), findsNothing);
      final editableAfter = find.descendant(
        of: fieldAfter,
        matching: find.byType(EditableText),
      );
      final stateAfter = tester.state<EditableTextState>(editableAfter);
      expect(identical(stateAfter, stateBefore), isTrue);
      expect(
        tester.widget<EditableText>(editableAfter).focusNode.hasFocus,
        isTrue,
      );

      await tester.enterText(fieldAfter, '晴天');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('music-track-kbtr1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-kbtr2')), findsNothing);

      // 键盘收起后固定栏恢复，搜索框仍在并保持焦点。
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('music-section-songs')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-player-bar')), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const ValueKey('music-library-search-field')),
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      await unmountPage(tester);
    });

    testWidgets('320×360 搜索键盘占用不溢出，隐藏分段/迷你条且搜索框状态与焦点保持', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final sunny = searchTrack('kb1', title: '晴天', addedAt: 1);
      final rainy = searchTrack('kb2', title: '雨天', addedAt: 2);
      store = _FakeStore(tracks: [sunny, rainy]);
      await mountPage(
        tester,
        player: _FakePlayer([sunny, rainy]),
        textScale: 2.0,
        mediaViewInsets: const EdgeInsets.only(bottom: 140),
      );
      expect(tester.takeException(), isNull);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      expect(field, findsOneWidget);
      expect(find.byKey(const ValueKey('music-section-songs')), findsNothing);
      expect(find.byKey(const ValueKey('music-player-bar')), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
      final editableFinder = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final stateBefore = tester.state<EditableTextState>(editableFinder);

      await tester.tap(field);
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      await tester.enterText(field, '晴天');
      await tester.pump();

      expect(tester.takeException(), isNull);
      final stateAfter = tester.state<EditableTextState>(
        find.descendant(
          of: find.byKey(const ValueKey('music-library-search-field')),
          matching: find.byType(EditableText),
        ),
      );
      expect(identical(stateAfter, stateBefore), isTrue);
      expect(stateAfter.widget.focusNode.hasFocus, isTrue);
      expect(
        find.byKey(const ValueKey('music-library-search-count')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('music-track-kb1')), findsOneWidget);
      expect(find.byKey(const ValueKey('music-track-kb2')), findsNothing);
      await unmountPage(tester);
    });

    testWidgets('壳层消费 MediaQuery.viewInsets 时仍按 FlutterView 原始键盘区隐藏固定栏', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      final sunny = searchTrack('rawkb1', title: '晴天', addedAt: 1);
      store = _FakeStore(tracks: [sunny]);
      await mountPage(
        tester,
        player: _FakePlayer([sunny]),
        textScale: 2.0,
        consumeViewInsets: true,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('music-library-search-field')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('music-section-songs')), findsNothing);
      expect(find.byKey(const ValueKey('music-player-bar')), findsNothing);
      await unmountPage(tester);
    });

    testWidgets('搜索输入控制器随页面 dispose 释放（含非空查询）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      store = _FakeStore(tracks: [searchTrack('dp1', title: '晴天', addedAt: 1)]);
      await mountPage(tester);
      final field = find.byKey(const ValueKey('music-library-search-field'));
      await tester.enterText(field, '晴天');
      await tester.pump();
      expect(
        find.byKey(const ValueKey('music-library-search-clear')),
        findsOneWidget,
      );
      final controller = tester.widget<TextField>(field).controller!;
      await unmountPage(tester);
      expect(() => controller.addListener(() {}), throwsFlutterError);
      expect(tester.takeException(), isNull);
    });
  });

  group('迷你播放条胶囊化（§22）', () {
    const coverPngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAF0lEQVR4nGN4pqHxHxlrBDxDwQwjQwEAEA2SQVp+RvMAAAAASUVORK5CYII=';

    MusicTrack barTrack(
      String id, {
      String? title,
      String? artist,
      String? coverPath,
      int durationMs = 60000,
    }) {
      final file = audioFile('$id.mp3');
      return trackFromMap(<String, dynamic>{
        ...trackMap(
          id: id,
          title: title ?? '胶囊曲',
          artist: artist ?? '歌手',
          album: '专辑',
          filePath: file.path,
          addedAt: 1,
          durationMs: durationMs,
        ),
        'coverPath': ?coverPath,
      });
    }

    testWidgets('胶囊外观：外边距、圆角 28、surface 底色、hairline 边框、轻阴影与子 key 保留', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final track = barTrack('cap1');
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      await mountPage(tester, player: player);
      final palette = HomePalette.of(
        tester.element(find.byType(MusicLibraryPage)),
      );
      final bar = find.byKey(const ValueKey('music-player-bar'));
      expect(bar, findsOneWidget);
      final rect = tester.getRect(bar);
      expect(rect.left, 12.0);
      expect(rect.right, 390.0 - 12.0);
      expect(rect.bottom, 844.0 - 8.0);
      expect(rect.width, 366.0);
      final box = tester.widget<DecoratedBox>(bar).decoration as BoxDecoration;
      expect(box.color, palette.surface);
      expect(box.borderRadius, BorderRadius.circular(28));
      final border = box.border! as Border;
      expect(border.top.color, palette.line);
      expect(border.top.width, 0.8);
      expect(box.boxShadow, isNotNull);
      expect(box.boxShadow, hasLength(1));
      expect(box.boxShadow!.single.blurRadius, greaterThan(0));
      final capsuleClips = tester
          .widgetList<ClipRRect>(
            find.descendant(of: bar, matching: find.byType(ClipRRect)),
          )
          .where((clip) => clip.borderRadius == BorderRadius.circular(28))
          .toList();
      expect(capsuleClips, hasLength(1));
      for (final key in const [
        'music-open-now-playing',
        'music-play-mode',
        'music-previous',
        'music-play-toggle',
        'music-next',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      expect(
        find.descendant(of: bar, matching: find.byType(Slider)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text('00:00')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text('01:00')),
        findsOneWidget,
      );
      expect(find.byTooltip('打开播放页'), findsOneWidget);
      expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
      expect(find.byTooltip('上一首'), findsOneWidget);
      expect(find.byTooltip('播放'), findsOneWidget);
      expect(find.byTooltip('下一首'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('频谱层仍被胶囊 ClipRRect 裁切且不拦截点击', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final track = barTrack('capSpec');
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      await mountPage(tester, player: player, spectrum: spectrum);
      final palette = HomePalette.of(
        tester.element(find.byType(MusicLibraryPage)),
      );
      final bar = find.byKey(const ValueKey('music-player-bar'));
      final layer = find.byKey(const ValueKey('music-player-spectrum'));
      expect(layer, findsOneWidget);
      expect(tester.widget<IgnorePointer>(layer).ignoring, isTrue);
      final barRect = tester.getRect(bar);
      final layerRect = tester.getRect(layer);
      expect(layerRect.left, closeTo(barRect.left, 0.01));
      expect(layerRect.top, closeTo(barRect.top, 0.01));
      expect(layerRect.right, closeTo(barRect.right, 0.01));
      expect(layerRect.bottom, closeTo(barRect.bottom, 0.01));
      final ancestorClips = tester
          .widgetList<ClipRRect>(
            find.ancestor(of: layer, matching: find.byType(ClipRRect)),
          )
          .where((clip) => clip.borderRadius == BorderRadius.circular(28))
          .toList();
      expect(ancestorClips, isNotEmpty);
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: layer, matching: find.byType(CustomPaint)),
      );
      final painter = paint.painter! as SpectrumVisualizerPainter;
      expect(painter.bars, spectrum.state.value.bars);
      expect(painter.opacity, 0.20);
      expect(
        painter.colors,
        resolveSpectrumColors(SpectrumColorMode.neon, palette),
      );
      // 频谱层不拦截点击：播放按钮仍可切换并同步提示。
      expect(player.playing, isFalse);
      await tester.tap(find.byKey(const ValueKey('music-play-toggle')));
      await tester.pump();
      expect(player.playing, isTrue);
      expect(find.byTooltip('暂停'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('播放条封面圆形裁切，列表缩略图保持圆角方形', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final coverFile = File(p.join(hiveDir.path, 'cap-cover.png'))
        ..writeAsBytesSync(base64Decode(coverPngBase64));
      final track = barTrack('capCover', coverPath: coverFile.path);
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      await mountPage(tester, player: player);
      await tester.pumpAndSettle();
      final barCover = find.descendant(
        of: find.byKey(const ValueKey('music-open-now-playing')),
        matching: find.byType(ClipRRect),
      );
      expect(barCover, findsOneWidget);
      expect(
        tester.widget<ClipRRect>(barCover).borderRadius,
        BorderRadius.circular(20),
      );
      expect(tester.getSize(barCover), const Size(40, 40));
      final rowCover = find.descendant(
        of: find.byKey(const ValueKey('music-track-capCover')),
        matching: find.byType(ClipRRect),
      );
      expect(rowCover, findsOneWidget);
      expect(
        tester.widget<ClipRRect>(rowCover).borderRadius,
        BorderRadius.circular(6),
      );
      expect(tester.getSize(rowCover), const Size(44, 44));
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('播放条进度与时间随位置更新，Slider 可 seek，播放/暂停按钮同步', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final track = barTrack('capProg', durationMs: 60000);
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      await mountPage(tester, player: player);
      final bar = find.byKey(const ValueKey('music-player-bar'));
      final sliderFinder = find.descendant(
        of: bar,
        matching: find.byType(Slider),
      );
      expect(sliderFinder, findsOneWidget);
      expect(tester.widget<Slider>(sliderFinder).value, 0.0);
      expect(tester.widget<Slider>(sliderFinder).onChanged, isNotNull);
      expect(
        find.descendant(of: bar, matching: find.text('00:00')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text('01:00')),
        findsOneWidget,
      );

      await player.seek(const Duration(seconds: 30));
      await tester.pump();
      expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.5, 1e-6));
      expect(
        find.descendant(of: bar, matching: find.text('00:30')),
        findsOneWidget,
      );

      tester.widget<Slider>(sliderFinder).onChanged!(0.25);
      await tester.pump();
      expect(player.position, const Duration(seconds: 15));
      expect(tester.widget<Slider>(sliderFinder).value, closeTo(0.25, 1e-6));
      expect(
        find.descendant(of: bar, matching: find.text('00:15')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('music-play-toggle')));
      await tester.pump();
      expect(player.playing, isTrue);
      expect(find.byTooltip('暂停'), findsOneWidget);
      expect(
        tester
            .widget<Icon>(
              find.descendant(
                of: find.byKey(const ValueKey('music-play-toggle')),
                matching: find.byType(Icon),
              ),
            )
            .icon,
        LucideIcons.pause,
      );
      await tester.tap(find.byKey(const ValueKey('music-play-toggle')));
      await tester.pump();
      expect(player.playing, isFalse);
      expect(find.byTooltip('播放'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('上一首/下一首按钮可用态随队列更新并切换曲目', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final first = barTrack('capT1', title: '第一首');
      final secondFile = audioFile('capT2.mp3');
      final second = trackFromMap(
        trackMap(
          id: 'capT2',
          title: '第二首',
          filePath: secondFile.path,
          addedAt: 2,
          durationMs: 90000,
        ),
      );
      store = _FakeStore(tracks: [first, second]);
      final player = _FakePlayer([first, second]);
      await mountPage(tester, player: player);
      final bar = find.byKey(const ValueKey('music-player-bar'));
      final previous = find.byKey(const ValueKey('music-previous'));
      final next = find.byKey(const ValueKey('music-next'));
      expect(tester.widget<IconButton>(previous).onPressed, isNull);
      expect(tester.widget<IconButton>(next).onPressed, isNotNull);
      expect(
        find.descendant(of: bar, matching: find.text('第一首')),
        findsOneWidget,
      );
      await tester.tap(next);
      await tester.pump();
      expect(player.current?.id, 'capT2');
      expect(tester.widget<IconButton>(previous).onPressed, isNotNull);
      expect(tester.widget<IconButton>(next).onPressed, isNull);
      expect(
        find.descendant(of: bar, matching: find.text('第二首')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text('01:30')),
        findsOneWidget,
      );
      await tester.tap(previous);
      await tester.pump();
      expect(player.current?.id, 'capT1');
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('墨水屏下胶囊无阴影、黑色高对比描边、白色表面且不构建频谱层', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = false);
      final track = barTrack('capEink');
      store = _FakeStore(tracks: [track]);
      final player = _FakePlayer([track]);
      final spectrum = _FakeSpectrum(
        initial: MusicSpectrumState(
          active: true,
          bars: List<double>.filled(kSpectrumBarCount, 0.5),
        ),
      );
      await mountPage(tester, player: player, spectrum: spectrum);
      final bar = find.byKey(const ValueKey('music-player-bar'));
      final box = tester.widget<DecoratedBox>(bar).decoration as BoxDecoration;
      expect(box.color, Colors.white);
      expect(box.boxShadow, isEmpty);
      final border = box.border! as Border;
      expect(border.top.color, Colors.black);
      expect(border.top.width, 1.2);
      expect(box.borderRadius, BorderRadius.circular(28));
      expect(find.byKey(const ValueKey('music-player-spectrum')), findsNothing);
      expect(find.byKey(const ValueKey('music-play-toggle')), findsOneWidget);
      final playIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const ValueKey('music-play-toggle')),
          matching: find.byType(Icon),
        ),
      );
      expect(playIcon.color, Colors.black);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('320dp 窄屏 + 大字号下胶囊播放条不溢出，文本按 1.5 倍 clamp', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final longTitle = '很长的歌曲标题' * 5;
      final track = barTrack(
        'capNarrow',
        title: longTitle,
        artist: '很长的歌手名' * 4,
      );
      store = _FakeStore(tracks: [track]);
      for (final scale in const [2.0, 3.0]) {
        final player = _FakePlayer([track]);
        await mountPage(tester, player: player, textScale: scale);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$scale');
        final bar = find.byKey(const ValueKey('music-player-bar'));
        expect(bar, findsOneWidget);
        final rect = tester.getRect(bar);
        expect(rect.left, 12.0, reason: '$scale');
        expect(rect.right, 308.0, reason: '$scale');
        expect(rect.bottom, 360.0 - 8.0, reason: '$scale');
        expect(rect.width, 296.0, reason: '$scale');
        for (final key in const [
          'music-open-now-playing',
          'music-play-mode',
          'music-previous',
          'music-play-toggle',
          'music-next',
        ]) {
          expect(
            find.byKey(ValueKey(key)),
            findsOneWidget,
            reason: '$scale $key',
          );
        }
        expect(
          find.descendant(of: bar, matching: find.byType(Slider)),
          findsOneWidget,
          reason: '$scale',
        );
        final titleFinder = find.descendant(
          of: bar,
          matching: find.text(longTitle),
        );
        expect(titleFinder, findsOneWidget, reason: '$scale');
        final title = tester.widget<Text>(titleFinder);
        expect(title.maxLines, 1);
        expect(title.overflow, TextOverflow.ellipsis);
        final titleContext = tester.element(titleFinder);
        expect(
          MediaQuery.textScalerOf(titleContext).scale(10),
          closeTo(15.0, 0.001),
          reason: '$scale',
        );
        final toggleSize = tester.getSize(
          find.byKey(const ValueKey('music-play-toggle')),
        );
        expect(toggleSize.width, greaterThanOrEqualTo(48.0), reason: '$scale');
        expect(toggleSize.height, greaterThanOrEqualTo(48.0), reason: '$scale');
        await unmountPage(tester);
      }
    });

    testWidgets('胶囊安全区：系统底部 inset 与嵌入 dock clearance 协作不重叠', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final track = barTrack('capSafe');
      store = _FakeStore(tracks: [track]);
      await mountPage(
        tester,
        player: _FakePlayer([track]),
        mediaPadding: const EdgeInsets.only(bottom: 34),
        mediaViewPadding: const EdgeInsets.only(bottom: 34),
      );
      final bar = find.byKey(const ValueKey('music-player-bar'));
      expect(tester.getRect(bar).bottom, 844.0 - 8.0 - 34.0);
      expect(tester.getRect(bar).left, 12.0);
      expect(tester.getRect(bar).right, 390.0 - 12.0);
      await unmountPage(tester);

      // 嵌入式：底部 padding 由 dock 占用，页面 removePadding 后 SafeArea 不再叠加，
      // clearance 折叠/展开时胶囊跟随上移/下移且始终保留 8dp 外边距。
      await tester.binding.setSurfaceSize(const Size(360, 800));
      final dockHidden = ValueNotifier<bool>(false);
      addTearDown(dockHidden.dispose);
      store = _FakeStore(tracks: [track]);
      await mountPage(
        tester,
        player: _FakePlayer([track]),
        embeddedInShell: true,
        dockHidden: dockHidden,
        mediaPadding: const EdgeInsets.only(bottom: 90),
        mediaViewPadding: const EdgeInsets.only(bottom: 34),
      );
      final clearance = find.byKey(const ValueKey('music-dock-clearance'));
      expect(tester.getSize(clearance).height, 90.0);
      final embeddedBar = find.byKey(const ValueKey('music-player-bar'));
      expect(tester.getRect(embeddedBar).bottom, 800.0 - 90.0 - 8.0);
      expect(tester.getRect(embeddedBar).left, 12.0);
      expect(tester.getRect(embeddedBar).right, 348.0);
      dockHidden.value = true;
      await tester.pumpAndSettle();
      expect(tester.getSize(clearance).height, 34.0);
      expect(tester.getRect(embeddedBar).bottom, 800.0 - 34.0 - 8.0);
      expect(tester.takeException(), isNull);
      await unmountPage(tester);
    });

    testWidgets('胶囊播放条语义与提示：打开播放页按钮/播放模式/播放按钮', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final track = barTrack('capSem');
        store = _FakeStore(tracks: [track]);
        final player = _FakePlayer([track]);
        await mountPage(tester, player: player);
        final openFinder = find.byKey(const ValueKey('music-open-now-playing'));
        final openNode = tester.getSemantics(openFinder);
        expect(openNode.label, contains('打开播放页'));
        expect(openNode.flagsCollection.isButton, isTrue);
        expect(find.byTooltip('播放模式：列表播放'), findsOneWidget);
        expect(find.byTooltip('播放'), findsOneWidget);
        // 点击标题区仍进入全屏播放页并可返回。
        await tester.tap(openFinder);
        await tester.pumpAndSettle();
        expect(find.byType(MusicNowPlayingPage), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('music-now-playing-close')));
        await tester.pumpAndSettle();
        expect(find.byType(MusicLibraryPage), findsOneWidget);
        expect(find.byKey(const ValueKey('music-player-bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
      }
      await unmountPage(tester);
    });
  });
}
