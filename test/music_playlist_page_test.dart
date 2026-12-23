import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/l10n/app_localizations.dart';
import 'package:fqapp/pages/music_playlist_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_playback_settings.dart';
import 'package:fqapp/services/music_sleep_timer.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/widgets/home/home_design.dart';

import 'support/temp_dir.dart';

const _emptyLibraryMessage = '曲库还是空的。导入本地音频文件后，就能在这里播放。';
const _unavailableText = '文件不可用';
const _notFoundText = '歌单不存在';
const _emptyNoticeText = '歌单还没有歌曲';
const _renameText = '重命名';
const _deleteText = '删除歌单';

final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// 可驱动的 [MusicPlayer] 测试替身：记录 [playQueue] 调用并支持切换当前曲目。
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
    playbackSettingsUpdates.add(settings);
    _playbackSettings = settings;
    notifyListeners();
  }

  _FakePlayer({MusicTrack? current}) {
    _current = current;
  }

  MusicTrack? _current;
  bool _playing = false;

  @override
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  void _syncPositionTick() {
    if (positionTick.value != Duration.zero) {
      positionTick.value = Duration.zero;
    }
  }

  final List<({List<MusicTrack> queue, int index})> playCalls =
      <({List<MusicTrack> queue, int index})>[];
  Object? playError;

  void setCurrent(MusicTrack? track) {
    _current = track;
    _syncPositionTick();
    notifyListeners();
  }

  @override
  MusicTrack? get current => _current;

  @override
  List<MusicTrack> get queue => const <MusicTrack>[];

  @override
  Duration get position => Duration.zero;

  @override
  Duration get duration => Duration.zero;

  @override
  bool get playing => _playing;

  @override
  bool get hasPrevious => false;

  @override
  bool get hasNext => false;

  @override
  Object? get error => null;

  @override
  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    playCalls.add((queue: List<MusicTrack>.of(tracks), index: index));
    final error = playError;
    if (error != null) throw error;
    if (tracks.isEmpty) return;
    _current = tracks[index.clamp(0, tracks.length - 1)];
    _syncPositionTick();
    notifyListeners();
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> toggle() async {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> resume() async {
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> seek(Duration position) async {
    _syncPositionTick();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stopIfTrack(String id) async {
    if (_current?.id != id) return;
    _current = null;
    _syncPositionTick();
    notifyListeners();
  }
}

/// 内存歌单/曲库替身：不触碰 Hive、磁盘写锁或真实音乐目录。
class _FakeStore extends MusicLibraryStore {
  _FakeStore({
    List<MusicTrack> tracks = const <MusicTrack>[],
    List<MusicPlaylist> playlists = const <MusicPlaylist>[],
  }) : _tracks = List<MusicTrack>.of(tracks) {
    _playlists = List<MusicPlaylist>.of(playlists);
    if (!_playlists.any(
      (item) => item.id == MusicLibraryStore.favoritesPlaylistId,
    )) {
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
    }
  }

  final List<MusicTrack> _tracks;
  late List<MusicPlaylist> _playlists;
  int _seq = 0;

  int warmUpCalls = 0;

  final List<({String id, String trackId})> removeTrackCalls =
      <({String id, String trackId})>[];
  final List<({String id, int oldIndex, int newIndex})> reorderCalls =
      <({String id, int oldIndex, int newIndex})>[];
  final List<({String id, String name})> renameCalls =
      <({String id, String name})>[];
  final List<String> deleteCalls = <String>[];
  final List<({String id, List<String> trackIds})> addTracksCalls =
      <({String id, List<String> trackIds})>[];
  final List<String> toggleFavoriteCalls = <String>[];
  final List<String> createCalls = <String>[];

  Object? removeError;
  Object? reorderError;
  Object? renameError;
  Object? deleteError;
  Object? addError;
  Object? createError;
  Object? playlistByIdError;
  Object? tracksError;
  bool addTracksNoop = false;

  int _playlistIndex(String id) =>
      _playlists.indexWhere((item) => item.id == id);

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {
    warmUpCalls++;
  }

  @override
  List<MusicTrack> tracks() {
    final error = tracksError;
    if (error != null) throw error;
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

  @override
  List<MusicPlaylist> playlists() {
    final favorites = <MusicPlaylist>[];
    final others = <MusicPlaylist>[];
    for (final item in _playlists) {
      if (item.id == MusicLibraryStore.favoritesPlaylistId) {
        favorites.add(
          MusicPlaylist(
            id: MusicLibraryStore.favoritesPlaylistId,
            name: '',
            trackIds: List<String>.of(item.trackIds),
            createdAt: item.createdAt,
            updatedAt: item.updatedAt,
            builtIn: true,
          ),
        );
      } else {
        others.add(item);
      }
    }
    others.sort((a, b) {
      final byCreated = a.createdAt.compareTo(b.createdAt);
      return byCreated != 0 ? byCreated : a.id.compareTo(b.id);
    });
    return List<MusicPlaylist>.unmodifiable([...favorites, ...others]);
  }

  @override
  MusicPlaylist? playlistById(String id) {
    final error = playlistByIdError;
    if (error != null) throw error;
    final index = _playlistIndex(id);
    if (index < 0) return null;
    return _playlists[index];
  }

  @override
  bool isFavorite(String trackId) {
    if (trackId.isEmpty) return false;
    final favorites = playlistById(MusicLibraryStore.favoritesPlaylistId);
    return favorites?.trackIds.contains(trackId) ?? false;
  }

  @override
  Future<MusicPlaylist> createPlaylist(String name) async {
    final trimmed = name.trim();
    createCalls.add(trimmed);
    final error = createError;
    if (error != null) throw error;
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw ArgumentError.value(name, 'name', '歌单名称长度须为 1..40');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final created = MusicPlaylist(
      id: 'pl_fake_${++_seq}',
      name: trimmed,
      trackIds: const <String>[],
      createdAt: now,
      updatedAt: now,
    );
    _playlists.add(created);
    changes.value++;
    return created;
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    final trimmed = name.trim();
    renameCalls.add((id: id, name: trimmed));
    final error = renameError;
    if (error != null) throw error;
    if (id == MusicLibraryStore.favoritesPlaylistId) {
      throw ArgumentError.value(id, 'id', '收藏歌单不可重命名');
    }
    if (trimmed.isEmpty || trimmed.length > 40) {
      throw ArgumentError.value(name, 'name', '歌单名称长度须为 1..40');
    }
    final index = _playlistIndex(id);
    if (index < 0) throw StateError('歌单不存在: $id');
    final existing = _playlists[index];
    _playlists[index] = MusicPlaylist(
      id: existing.id,
      name: trimmed,
      trackIds: List<String>.of(existing.trackIds),
      createdAt: existing.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: existing.builtIn,
    );
    changes.value++;
  }

  @override
  Future<void> deletePlaylist(String id) async {
    deleteCalls.add(id);
    final error = deleteError;
    if (error != null) throw error;
    if (id == MusicLibraryStore.favoritesPlaylistId) {
      throw ArgumentError.value(id, 'id', '收藏歌单不可删除');
    }
    final index = _playlistIndex(id);
    if (index < 0) return;
    _playlists.removeAt(index);
    changes.value++;
  }

  @override
  Future<MusicPlaylist> addTracksToPlaylist(
    String id,
    Iterable<String> trackIds,
  ) async {
    final requested = <String>[
      for (final raw in trackIds)
        if (raw.trim().isNotEmpty) raw,
    ];
    addTracksCalls.add((id: id, trackIds: requested));
    final error = addError;
    if (error != null) throw error;
    final index = _playlistIndex(id);
    if (index < 0) throw StateError('歌单不存在: $id');
    final existing = _playlists[index];
    if (addTracksNoop) return existing;
    final seen = existing.trackIds.toSet();
    final added = <String>[];
    for (final trackId in requested) {
      if (trackById(trackId) == null) continue;
      if (!seen.add(trackId)) continue;
      added.add(trackId);
    }
    if (added.isEmpty) return existing;
    final updated = MusicPlaylist(
      id: existing.id,
      name: existing.name,
      trackIds: [...existing.trackIds, ...added],
      createdAt: existing.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: existing.builtIn,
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
    removeTrackCalls.add((id: id, trackId: trackId));
    final error = removeError;
    if (error != null) throw error;
    final index = _playlistIndex(id);
    if (index < 0) throw StateError('歌单不存在: $id');
    final existing = _playlists[index];
    if (!existing.trackIds.contains(trackId)) return existing;
    final updated = MusicPlaylist(
      id: existing.id,
      name: existing.name,
      trackIds: [
        for (final item in existing.trackIds)
          if (item != trackId) item,
      ],
      createdAt: existing.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: existing.builtIn,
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
    reorderCalls.add((id: id, oldIndex: oldIndex, newIndex: newIndex));
    final error = reorderError;
    if (error != null) throw error;
    final index = _playlistIndex(id);
    if (index < 0) throw StateError('歌单不存在: $id');
    final existing = _playlists[index];
    final len = existing.trackIds.length;
    if (len < 2) return existing;
    final oldI = oldIndex.clamp(0, len - 1);
    var newI = newIndex.clamp(0, len);
    if (newI > oldI) newI -= 1;
    newI = newI.clamp(0, len - 1);
    final list = List<String>.of(existing.trackIds);
    final item = list.removeAt(oldI);
    list.insert(newI, item);
    if (listEquals(list, existing.trackIds)) return existing;
    final updated = MusicPlaylist(
      id: existing.id,
      name: existing.name,
      trackIds: list,
      createdAt: existing.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: existing.builtIn,
    );
    _playlists[index] = updated;
    changes.value++;
    return updated;
  }

  @override
  Future<bool> toggleFavorite(String trackId) async {
    toggleFavoriteCalls.add(trackId);
    if (trackById(trackId) == null) return false;
    final index = _playlistIndex(MusicLibraryStore.favoritesPlaylistId);
    final existing = _playlists[index];
    final has = existing.trackIds.contains(trackId);
    final trackIds = List<String>.of(existing.trackIds);
    if (has) {
      trackIds.remove(trackId);
    } else {
      trackIds.add(trackId);
    }
    _playlists[index] = MusicPlaylist(
      id: MusicLibraryStore.favoritesPlaylistId,
      name: '',
      trackIds: trackIds,
      createdAt: existing.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      builtIn: true,
    );
    changes.value++;
    return !has;
  }

  @override
  Future<void> remove(MusicTrack track) async {
    _tracks.removeWhere((item) => item.id == track.id);
    for (var i = 0; i < _playlists.length; i++) {
      final item = _playlists[i];
      if (!item.trackIds.contains(track.id)) continue;
      _playlists[i] = MusicPlaylist(
        id: item.id,
        name: item.name,
        trackIds: [
          for (final id in item.trackIds)
            if (id != track.id) id,
        ],
        createdAt: item.createdAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        builtIn: item.builtIn,
      );
    }
    changes.value++;
  }
}

Widget _app(
  Widget home, {
  bool eink = false,
  double bottomInset = 0,
  double textScale = 1.0,
  Locale locale = const Locale('zh', 'CN'),
  double viewInsetsBottom = 0,
}) => MaterialApp(
  theme: AppTheme.createTheme(
    Brightness.light,
    style: AppThemeStyle.classic,
    einkMode: eink,
  ),
  themeAnimationDuration: Duration.zero,
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: true,
      textScaler: TextScaler.linear(textScale),
      viewInsets: viewInsetsBottom > 0
          ? EdgeInsets.only(bottom: viewInsetsBottom)
          : EdgeInsets.zero,
      padding: bottomInset > 0 ? EdgeInsets.only(bottom: bottomInset) : null,
    ),
    child: child!,
  ),
  home: home,
);

MusicTrack _track(
  String id, {
  required String filePath,
  String? title,
  String artist = '',
  String album = '',
  int durationMs = 0,
  int addedAt = 1,
  String coverPath = '',
}) => MusicTrack(
  id: id,
  title: title ?? '曲目$id',
  artist: artist,
  album: album,
  filePath: filePath,
  sourceName: '$id.mp3',
  sizeBytes: 4,
  addedAt: addedAt,
  durationMs: durationMs,
  coverPath: coverPath,
);

MusicPlaylist _playlist(
  String id,
  String name,
  List<String> trackIds, {
  int createdAt = 1,
}) => MusicPlaylist(
  id: id,
  name: name,
  trackIds: trackIds,
  createdAt: createdAt,
  updatedAt: createdAt,
);

MusicPlaylist _favorites(List<String> trackIds) => MusicPlaylist(
  id: MusicLibraryStore.favoritesPlaylistId,
  name: '',
  trackIds: trackIds,
  createdAt: 0,
  updatedAt: 0,
  builtIn: true,
);

Finder _row(String id) => find.byKey(ValueKey('music-playlist-track-$id'));

Finder _trackTitleFinder(String id, String title) =>
    find.descendant(of: _row(id), matching: find.text(title));

Text _trackTitle(WidgetTester tester, String id, String title) =>
    tester.widget<Text>(_trackTitleFinder(id, title));

Semantics _rowSemantics(WidgetTester tester, String id) =>
    tester.widget<Semantics>(
      find
          .descendant(
            of: _row(id),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Semantics && widget.properties.button == true,
            ),
          )
          .first,
    );

void _expectRowOrder(WidgetTester tester, List<String> ids) {
  final tops = <double>[for (final id in ids) tester.getTopLeft(_row(id)).dy];
  for (var i = 1; i < tops.length; i++) {
    expect(
      tops[i],
      greaterThan(tops[i - 1]),
      reason: 'row ${ids[i]} should be below ${ids[i - 1]}',
    );
  }
}

Future<void> _dismissSnackBars(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    tempDir = Directory.systemTemp.createTempSync('fqapp-playlist-page-');
  });

  tearDown(() async {
    einkModeNotifier.value = false;
    oledModeNotifier.value = false;
    try {
      await deleteTempDir(tempDir);
    } catch (_) {
      // 清理残留临时目录失败不影响测试结论。
    }
  });

  File audioFile(String name, {List<int> bytes = const <int>[1, 2, 3, 4]}) {
    final file = File(p.join(tempDir.path, name));
    file.writeAsBytesSync(bytes, flush: true);
    return file;
  }

  String missingPath(String name) => p.join(tempDir.path, name);

  Future<_FakePlayer> mountPage(
    WidgetTester tester, {
    required _FakeStore store,
    required String playlistId,
    _FakePlayer? player,
    Size size = const Size(390, 844),
    bool eink = false,
    double bottomInset = 0,
    double textScale = 1.0,
    Locale locale = const Locale('zh', 'CN'),
    double viewInsetsBottom = 0,
  }) async {
    final fakePlayer = player ?? _FakePlayer();
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _app(
        MusicPlaylistPage(
          playlistId: playlistId,
          store: store,
          player: fakePlayer,
        ),
        eink: eink,
        bottomInset: bottomInset,
        textScale: textScale,
        locale: locale,
        viewInsetsBottom: viewInsetsBottom,
      ),
    );
    await tester.pumpAndSettle();
    return fakePlayer;
  }

  Future<_FakePlayer> mountPushedPage(
    WidgetTester tester, {
    required _FakeStore store,
    required String playlistId,
  }) async {
    final player = _FakePlayer();
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const ValueKey('open-playlist'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MusicPlaylistPage(
                      playlistId: playlistId,
                      store: store,
                      player: player,
                    ),
                  ),
                ),
                child: const Text('打开歌单'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-playlist')));
    await tester.pumpAndSettle();
    return player;
  }

  testWidgets('加载并渲染歌单曲目行：标题、副标题、时长与封面缩略图', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final cover = File(p.join(tempDir.path, 'cover.png'))
      ..writeAsBytesSync(_pngBytes, flush: true);
    final t1 = _track(
      't1',
      filePath: f1.path,
      title: '夜曲',
      artist: '周杰伦',
      album: '十一月的萧邦',
      durationMs: 185000,
      addedAt: 1,
      coverPath: cover.path,
    );
    final t2 = _track('t2', filePath: f2.path, title: '晴天', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t2', 't1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');

    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('通勤')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-playlist-add')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-play-all')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-playlist-menu')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-empty-add')),
      findsNothing,
    );

    // 展示顺序遵循歌单 trackIds，而非曲库 addedAt 排序。
    _expectRowOrder(tester, const ['t2', 't1']);
    expect(_trackTitleFinder('t1', '夜曲'), findsOneWidget);
    expect(find.text('周杰伦 · 十一月的萧邦'), findsOneWidget);
    expect(find.text('03:05'), findsOneWidget);

    // 有封面文件：显示 44 缩略图（ResizeImage 包装 FileImage）。
    final coveredRow = _row('t1');
    final coveredImage = tester.widget<Image>(
      find.descendant(of: coveredRow, matching: find.byType(Image)),
    );
    final provider = coveredImage.image;
    final fileProvider = provider is ResizeImage
        ? provider.imageProvider
        : provider;
    expect(fileProvider, isA<FileImage>());
    expect((fileProvider as FileImage).file.path, cover.path);
    expect(coveredImage.fit, BoxFit.cover);
    expect(coveredImage.width, 44);
    expect(coveredImage.height, 44);

    // 无封面路径：不渲染 Image，直接显示耳机图标。
    expect(
      find.descendant(of: _row('t2'), matching: find.byType(Image)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: _row('t2'),
        matching: find.byIcon(LucideIcons.headphones),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺失封面文件回退为耳机图标且不抛异常', (tester) async {
    final f1 = audioFile('cover_missing.mp3');
    final missingCover = missingPath('missing_cover.png');
    final track = _track(
      'cm',
      filePath: f1.path,
      title: '缺封面',
      addedAt: 1,
      coverPath: missingCover,
    );
    final store = _FakeStore(
      tracks: [track],
      playlists: [
        _playlist('pl_cover', '封面', const ['cm']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_cover');
    expect(
      find.descendant(of: _row('cm'), matching: find.byType(Image)),
      findsOneWidget,
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: _row('cm'),
        matching: find.byIcon(LucideIcons.headphones),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('空歌单显示空态与添加入口，空态按钮打开选歌面板且取消无副作用', (tester) async {
    final f1 = audioFile('t1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '待添加曲');
    final store = _FakeStore(
      tracks: [t1],
      playlists: [_playlist('pl_empty', '空歌单', const [])],
    );
    await mountPage(tester, store: store, playlistId: 'pl_empty');

    expect(find.text(_emptyNoticeText), findsOneWidget);
    expect(find.byIcon(LucideIcons.list_music), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-empty-add')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-playlist-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('music-playlist-play-all')), findsNothing);
    expect(find.byKey(const ValueKey('music-playlist-menu')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-playlist-empty-add')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-add-sheet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('music-playlist-add-track-t1')),
      findsOneWidget,
    );

    // 点击面板外空白区域关闭，不产生任何加入调用。
    await tester.tapAt(const Offset(10, 30));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-add-sheet')),
      findsNothing,
    );
    expect(store.addTracksCalls, isEmpty);
    expect(find.text(_emptyNoticeText), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空曲库时点击添加只提示曲库为空，不打开选歌面板', (tester) async {
    final store = _FakeStore(
      tracks: const [],
      playlists: [_playlist('pl_empty', '空歌单', const [])],
    );
    await mountPage(tester, store: store, playlistId: 'pl_empty');

    await tester.tap(find.byKey(const ValueKey('music-playlist-empty-add')));
    await tester.pumpAndSettle();
    expect(find.text(_emptyLibraryMessage), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-add-sheet')),
      findsNothing,
    );
    expect(store.addTracksCalls, isEmpty);
    await _dismissSnackBars(tester);

    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    expect(find.text(_emptyLibraryMessage), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-add-sheet')),
      findsNothing,
    );
    expect(store.addTracksCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺失文件曲目显示不可用且不可播放，播放与播放全部排除缺失项并重映射索引', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f3 = audioFile('t3.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '第一首', addedAt: 1);
    final t2 = _track(
      't2',
      filePath: missingPath('t2.mp3'),
      title: '第二首',
      addedAt: 2,
    );
    final t3 = _track('t3', filePath: f3.path, title: '第三首', addedAt: 3);
    final store = _FakeStore(
      tracks: [t1, t2, t3],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1', 't2', 't3']),
      ],
    );
    final player = await mountPage(tester, store: store, playlistId: 'pl_1');
    final palette = HomePalette.of(
      tester.element(find.byType(MusicPlaylistPage)),
    );

    expect(
      find.descendant(of: _row('t2'), matching: find.text(_unavailableText)),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.descendant(
              of: _row('t2'),
              matching: find.text(_unavailableText),
            ),
          )
          .style
          ?.color,
      palette.ink,
    );
    expect(
      tester
          .widget<Opacity>(
            find
                .descendant(of: _row('t2'), matching: find.byType(Opacity))
                .first,
          )
          .opacity,
      closeTo(0.8, 0.001),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t2'),
              matching: find.byIcon(LucideIcons.x),
            ),
          )
          .color,
      palette.ink,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t2'),
              matching: find.byIcon(LucideIcons.grip_vertical),
            ),
          )
          .color,
      palette.ink,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t1'),
              matching: find.byIcon(LucideIcons.x),
            ),
          )
          .color,
      palette.muted,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t1'),
              matching: find.byIcon(LucideIcons.grip_vertical),
            ),
          )
          .color,
      palette.muted,
    );
    expect(
      find.descendant(of: _row('t1'), matching: find.text(_unavailableText)),
      findsNothing,
    );

    // 缺失行点击不触发播放。
    await tester.tap(_row('t2'));
    await tester.pumpAndSettle();
    expect(player.playCalls, isEmpty);

    // 正常行播放：队列排除缺失项，索引按可见可播列表重映射。
    await tester.tap(_row('t3'));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(1));
    expect(
      player.playCalls.single.queue.map((track) => track.id).toList(),
      const ['t1', 't3'],
    );
    expect(player.playCalls.single.index, 1);

    // 播放高亮：当前曲目标题强调色 + w600，其余普通色 + w400。
    final activeTitle = _trackTitle(tester, 't3', '第三首');
    expect(activeTitle.style?.fontWeight, FontWeight.w600);
    expect(activeTitle.style?.color, palette.accentFill);
    final inactiveTitle = _trackTitle(tester, 't1', '第一首');
    expect(inactiveTitle.style?.fontWeight, FontWeight.w400);
    expect(inactiveTitle.style?.color, palette.ink);

    // 播放全部：跳过缺失项，从可播列表第 0 首开始。
    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(2));
    expect(
      player.playCalls.last.queue.map((track) => track.id).toList(),
      const ['t1', 't3'],
    );
    expect(player.playCalls.last.index, 0);

    // 运行时文件被删：store 变更后重载同步重算不可用项。
    f1.deleteSync();
    store.changes.value++;
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _row('t1'), matching: find.text(_unavailableText)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _row('t3'), matching: find.text(_unavailableText)),
      findsNothing,
    );
    await tester.tap(_row('t1'));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(2));
    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(3));
    expect(
      player.playCalls.last.queue.map((track) => track.id).toList(),
      const ['t3'],
    );
    expect(player.playCalls.last.index, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击正常曲目按歌单顺序播放，当前曲目高亮且语义选中随播放器变化', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final f3 = audioFile('t3.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track(
      't2',
      filePath: f2.path,
      title: '二',
      artist: '歌手',
      addedAt: 2,
    );
    final t3 = _track('t3', filePath: f3.path, title: '三', addedAt: 3);
    final store = _FakeStore(
      tracks: [t1, t2, t3],
      playlists: [
        _playlist('pl_1', '通勤', const ['t3', 't1', 't2']),
      ],
    );
    final player = await mountPage(tester, store: store, playlistId: 'pl_1');
    final palette = HomePalette.of(
      tester.element(find.byType(MusicPlaylistPage)),
    );

    _expectRowOrder(tester, const ['t3', 't1', 't2']);
    expect(_rowSemantics(tester, 't1').properties.selected, isFalse);
    expect(_rowSemantics(tester, 't1').properties.button, isTrue);

    await tester.tap(_row('t1'));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(1));
    expect(
      player.playCalls.single.queue.map((track) => track.id).toList(),
      const ['t3', 't1', 't2'],
    );
    expect(player.playCalls.single.index, 1);
    expect(player.current?.id, 't1');

    final active = _trackTitle(tester, 't1', '一');
    expect(active.style?.color, palette.accentFill);
    expect(active.style?.fontWeight, FontWeight.w600);
    expect(_rowSemantics(tester, 't1').properties.selected, isTrue);
    final inactive = _trackTitle(tester, 't3', '三');
    expect(inactive.style?.color, palette.ink);
    expect(inactive.style?.fontWeight, FontWeight.w400);
    expect(_rowSemantics(tester, 't3').properties.selected, isFalse);

    // 播放器外部切歌：页面监听 player 并刷新高亮。
    player.setCurrent(t2);
    await tester.pump();
    expect(_trackTitle(tester, 't2', '二').style?.color, palette.accentFill);
    expect(_trackTitle(tester, 't1', '一').style?.color, palette.ink);
    expect(_rowSemantics(tester, 't2').properties.selected, isTrue);
    expect(_rowSemantics(tester, 't1').properties.selected, isFalse);

    // 播放全部从第 0 首开始（此处为歌单顺序 t3）。
    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pumpAndSettle();
    expect(player.playCalls, hasLength(2));
    expect(
      player.playCalls.last.queue.map((track) => track.id).toList(),
      const ['t3', 't1', 't2'],
    );
    expect(player.playCalls.last.index, 0);
    expect(player.current?.id, 't3');
    expect(tester.takeException(), isNull);
  });

  testWidgets('移除按钮调用 removeTrackFromPlaylist 并刷新，异常时提示失败且保留曲目', (
    tester,
  ) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1', 't2']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');

    await tester.tap(find.byKey(const ValueKey('music-playlist-remove-t1')));
    await tester.pumpAndSettle();
    expect(store.removeTrackCalls, [(id: 'pl_1', trackId: 't1')]);
    expect(_row('t1'), findsNothing);
    expect(_row('t2'), findsOneWidget);

    store.removeError = StateError('fail');
    await tester.tap(find.byKey(const ValueKey('music-playlist-remove-t2')));
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: fail'), findsOneWidget);
    expect(_row('t2'), findsOneWidget);
    expect(store.removeTrackCalls, hasLength(2));
    await _dismissSnackBars(tester);

    store.removeError = null;
    await tester.tap(find.byKey(const ValueKey('music-playlist-remove-t2')));
    await tester.pumpAndSettle();
    expect(_row('t2'), findsNothing);
    expect(find.text(_emptyNoticeText), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重排通过 onReorder 调用 reorderPlaylist 并刷新顺序，异常提示失败', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final f3 = audioFile('t3.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final t3 = _track('t3', filePath: f3.path, title: '三', addedAt: 3);
    final store = _FakeStore(
      tracks: [t1, t2, t3],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1', 't2', 't3']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');

    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byIcon(LucideIcons.grip_vertical), findsNWidgets(3));
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    // 契约冻结要求 onReorder 语义（本 SDK 标记 deprecated，收紧为 info）。
    // ignore: deprecated_member_use
    final reorder = list.onReorder!;
    reorder(0, 2);
    await tester.pumpAndSettle();
    expect(store.reorderCalls, [(id: 'pl_1', oldIndex: 0, newIndex: 2)]);
    _expectRowOrder(tester, const ['t2', 't1', 't3']);

    store.reorderError = StateError('oops');
    reorder(0, 2);
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: oops'), findsOneWidget);
    _expectRowOrder(tester, const ['t2', 't1', 't3']);
    expect(store.reorderCalls, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('重命名对话框预填、空名禁用、确认调用 store 并更新标题，异常提示', (tester) async {
    final f1 = audioFile('t1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_1', '旧名', const ['t1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');

    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    expect(find.text(_renameText), findsOneWidget);
    expect(find.text(_deleteText), findsOneWidget);
    await tester.tap(find.text(_renameText));
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('music-playlist-rename-field'));
    expect(field, findsOneWidget);
    final textField = tester.widget<TextField>(field);
    expect(textField.controller?.text, '旧名');
    expect(textField.maxLength, 40);
    final confirm = find.byKey(const ValueKey('music-playlist-rename-confirm'));
    expect(tester.widget<TextButton>(confirm).onPressed, isNotNull);

    await tester.enterText(field, '   ');
    await tester.pump();
    expect(tester.widget<TextButton>(confirm).onPressed, isNull);

    await tester.enterText(field, '  新名字  ');
    await tester.pump();
    expect(tester.widget<TextButton>(confirm).onPressed, isNotNull);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(store.renameCalls, [(id: 'pl_1', name: '新名字')]);
    expect(field, findsNothing);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('新名字')),
      findsOneWidget,
    );

    // 取消不调用 store。
    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_renameText));
    await tester.pumpAndSettle();
    await tester.enterText(field, '取消名');
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.renameCalls, hasLength(1));
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('新名字')),
      findsOneWidget,
    );

    // store 异常 → SnackBar 提示失败。
    store.renameError = StateError('rename');
    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_renameText));
    await tester.pumpAndSettle();
    await tester.enterText(field, '不会生效');
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: rename'), findsOneWidget);
    expect(store.renameCalls, hasLength(2));
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('新名字')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除歌单：取消不操作，确认调用 deletePlaylist 并返回上一页，异常留在本页', (tester) async {
    final f1 = audioFile('t1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    await mountPushedPage(tester, store: store, playlistId: 'pl_1');

    expect(find.byType(MusicPlaylistPage), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_deleteText));
    await tester.pumpAndSettle();
    expect(find.text('删除歌单「通勤」？歌曲文件不会被删除'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.deleteCalls, isEmpty);
    expect(find.byType(MusicPlaylistPage), findsOneWidget);

    // store 异常：弹失败提示，不退出页面。
    store.deleteError = StateError('delete');
    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_deleteText));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-delete-confirm')),
    );
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: delete'), findsOneWidget);
    expect(find.byType(MusicPlaylistPage), findsOneWidget);
    expect(store.deleteCalls, ['pl_1']);
    await _dismissSnackBars(tester);

    // 成功后 maybePop 回到上一页。
    store.deleteError = null;
    await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_deleteText));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-delete-confirm')),
    );
    await tester.pumpAndSettle();
    expect(store.deleteCalls, ['pl_1', 'pl_1']);
    expect(store.playlistById('pl_1'), isNull);
    expect(find.byType(MusicPlaylistPage), findsNothing);
    expect(find.byKey(const ValueKey('open-playlist')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的收藏：标题与无菜单，仍可添加、重排、播放与移除', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final f3 = audioFile('t3.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final t3 = _track('t3', filePath: f3.path, title: '三', addedAt: 3);
    final store = _FakeStore(
      tracks: [t1, t2, t3],
      playlists: [
        _favorites(const ['t1', 't2']),
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    final player = await mountPage(
      tester,
      store: store,
      playlistId: MusicLibraryStore.favoritesPlaylistId,
    );

    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('我的收藏')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('music-playlist-menu')), findsNothing);
    expect(find.byKey(const ValueKey('music-playlist-add')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-play-all')),
      findsOneWidget,
    );
    _expectRowOrder(tester, const ['t1', 't2']);

    // 添加到收藏（store 允许向 favorites 追加）。
    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t3')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-confirm')));
    await tester.pumpAndSettle();
    expect(store.addTracksCalls, hasLength(1));
    expect(
      store.addTracksCalls.single.id,
      MusicLibraryStore.favoritesPlaylistId,
    );
    expect(store.addTracksCalls.single.trackIds, const ['t3']);
    expect(find.text('已加入 1 首'), findsOneWidget);
    _expectRowOrder(tester, const ['t1', 't2', 't3']);
    await _dismissSnackBars(tester);

    // 点击播放使用收藏顺序。
    await tester.tap(_row('t1'));
    await tester.pumpAndSettle();
    expect(
      player.playCalls.single.queue.map((track) => track.id).toList(),
      const ['t1', 't2', 't3'],
    );
    expect(player.playCalls.single.index, 0);

    // 收藏同样支持重排。
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    // ignore: deprecated_member_use
    final reorder = list.onReorder!;
    reorder(0, 2);
    await tester.pumpAndSettle();
    expect(store.reorderCalls, [
      (id: MusicLibraryStore.favoritesPlaylistId, oldIndex: 0, newIndex: 2),
    ]);
    _expectRowOrder(tester, const ['t2', 't1', 't3']);

    // 移除收藏。
    await tester.tap(find.byKey(const ValueKey('music-playlist-remove-t1')));
    await tester.pumpAndSettle();
    expect(store.removeTrackCalls, [
      (id: MusicLibraryStore.favoritesPlaylistId, trackId: 't1'),
    ]);
    expect(_row('t1'), findsNothing);
    _expectRowOrder(tester, const ['t2', 't3']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('添加歌曲面板：列出曲库、已在歌单禁用选中、多选确认按顺序加入并提示', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final f3 = audioFile('t3.mp3');
    final f4 = audioFile('t4.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '曲一', addedAt: 1);
    final t2 = _track(
      't2',
      filePath: f2.path,
      title: '曲二',
      artist: '歌手二',
      addedAt: 2,
    );
    final t3 = _track('t3', filePath: f3.path, title: '曲三', addedAt: 3);
    final t4 = _track('t4', filePath: f4.path, title: '曲四', addedAt: 4);
    final store = _FakeStore(
      tracks: [t1, t2, t3, t4],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');

    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('music-playlist-add-sheet'));
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).width, lessThanOrEqualTo(640.5));
    for (final id in const ['t1', 't2', 't3', 't4']) {
      expect(
        find.byKey(ValueKey('music-playlist-add-track-$id')),
        findsOneWidget,
      );
    }
    expect(find.text('曲二'), findsOneWidget);
    expect(find.text('歌手二'), findsOneWidget);

    final existingTile = tester.widget<CheckboxListTile>(
      find.byKey(const ValueKey('music-playlist-add-track-t1')),
    );
    expect(existingTile.value, isTrue);
    expect(existingTile.onChanged, isNull);
    final selectableTile = tester.widget<CheckboxListTile>(
      find.byKey(const ValueKey('music-playlist-add-track-t2')),
    );
    expect(selectableTile.value, isFalse);
    expect(selectableTile.onChanged, isNotNull);

    final confirm = find.byKey(const ValueKey('music-playlist-add-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    // 勾选/取消 t3，再依次勾选 t4、t2；确认时按勾选顺序提交。
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t3')));
    await tester.pump();
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const ValueKey('music-playlist-add-track-t3')),
          )
          .value,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t3')));
    await tester.pump();
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const ValueKey('music-playlist-add-track-t3')),
          )
          .value,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t4')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t2')));
    await tester.pump();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(store.addTracksCalls, hasLength(1));
    expect(store.addTracksCalls.single.id, 'pl_1');
    expect(store.addTracksCalls.single.trackIds, const ['t4', 't2']);
    expect(find.text('已加入 2 首'), findsOneWidget);
    expect(sheet, findsNothing);
    _expectRowOrder(tester, const ['t1', 't4', 't2']);
    await _dismissSnackBars(tester);

    // 重新打开：已在歌单的全部选中且禁用，确认按钮保持禁用。
    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    for (final id in const ['t1', 't4', 't2']) {
      final tile = tester.widget<CheckboxListTile>(
        find.byKey(ValueKey('music-playlist-add-track-$id')),
      );
      expect(tile.value, isTrue, reason: 'track $id should be checked');
      expect(tile.onChanged, isNull, reason: 'track $id should be disabled');
    }
    final confirmAgain = find.byKey(
      const ValueKey('music-playlist-add-confirm'),
    );
    expect(tester.widget<FilledButton>(confirmAgain).onPressed, isNull);
    await tester.tapAt(const Offset(10, 30));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(store.addTracksCalls, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('加入歌单异常提示失败且不修改歌单', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '曲一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '曲二', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');
    store.addError = StateError('add');

    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t2')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: add'), findsOneWidget);
    expect(store.addTracksCalls, hasLength(1));
    expect(store.addTracksCalls.single.id, 'pl_1');
    expect(store.addTracksCalls.single.trackIds, const ['t2']);
    _expectRowOrder(tester, const ['t1']);
    expect(_row('t2'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌单不存在时显示未找到提示且不显示操作按钮', (tester) async {
    final f1 = audioFile('t1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一');
    final store = _FakeStore(tracks: [t1]);
    await mountPage(tester, store: store, playlistId: 'pl_missing');

    expect(
      find.byKey(const ValueKey('music-playlist-not-found')),
      findsOneWidget,
    );
    expect(find.text(_notFoundText), findsOneWidget);
    expect(find.byKey(const ValueKey('music-playlist-add')), findsNothing);
    expect(find.byKey(const ValueKey('music-playlist-play-all')), findsNothing);
    expect(find.byKey(const ValueKey('music-playlist-menu')), findsNothing);
    expect(
      find.byKey(const ValueKey('music-playlist-empty-add')),
      findsNothing,
    );
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('歌单')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('store.changes 外部变更自动重新加载：新增曲目出现、删除歌单转为未找到', (tester) async {
    final f1 = audioFile('t1.mp3');
    final f2 = audioFile('t2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');
    _expectRowOrder(tester, const ['t1']);
    expect(_row('t2'), findsNothing);

    await store.addTracksToPlaylist('pl_1', const ['t2']);
    await tester.pumpAndSettle();
    _expectRowOrder(tester, const ['t1', 't2']);

    await store.deletePlaylist('pl_1');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-not-found')),
      findsOneWidget,
    );
    expect(store.warmUpCalls, greaterThanOrEqualTo(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp / 768dp / 1280dp 宽度无溢出，宽屏列表限宽 720 居中，添加面板与对话框在窄屏可用', (
    tester,
  ) async {
    final longPlaylistName = '长歌单名称' * 8;
    expect(longPlaylistName.length, 40);
    final tracks = <MusicTrack>[];
    final ids = <String>[];
    for (var i = 1; i <= 4; i++) {
      final id = 'long$i';
      ids.add(id);
      tracks.add(
        _track(
          id,
          filePath: audioFile('$id.mp3').path,
          title: '很长的歌曲标题' * 10,
          artist: '很长的歌手名' * 6,
          album: '很长的专辑名' * 6,
          durationMs: 360000000,
          addedAt: i,
        ),
      );
    }
    final store = _FakeStore(
      tracks: tracks,
      playlists: [_playlist('pl_long', longPlaylistName, ids)],
    );

    for (final size in const <Size>[
      Size(320, 640),
      Size(768, 1024),
      Size(1280, 800),
    ]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await mountPage(tester, store: store, playlistId: 'pl_long', size: size);
      expect(tester.takeException(), isNull, reason: 'size $size');

      final rowRect = tester.getRect(_row('long1'));
      expect(rowRect.width, greaterThan(0), reason: 'size $size');
      expect(rowRect.width, lessThanOrEqualTo(720.5), reason: 'size $size');
      if (size.width > 720) {
        expect(rowRect.width, closeTo(720, 1.0), reason: 'size $size');
        expect(
          rowRect.left,
          closeTo((size.width - 720) / 2, 1.0),
          reason: 'size $size',
        );
      } else {
        expect(rowRect.width, closeTo(size.width, 1.0), reason: 'size $size');
        expect(rowRect.left, closeTo(0, 1.0), reason: 'size $size');
      }

      final title = tester.widget<Text>(
        find.descendant(of: _row('long1'), matching: find.text('很长的歌曲标题' * 10)),
      );
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      final appBarTitle = tester.widget<Text>(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text(longPlaylistName),
        ),
      );
      expect(appBarTitle.maxLines, 1);
      expect(appBarTitle.overflow, TextOverflow.ellipsis);

      if (size.width == 320) {
        await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
        await tester.pumpAndSettle();
        final sheetRect = tester.getRect(
          find.byKey(const ValueKey('music-playlist-add-sheet')),
        );
        expect(sheetRect.width, lessThanOrEqualTo(640.5));
        expect(sheetRect.width, lessThanOrEqualTo(320.5));
        expect(sheetRect.left, greaterThanOrEqualTo(0));
        expect(tester.takeException(), isNull, reason: 'sheet at $size');
        await tester.tapAt(const Offset(10, 30));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('music-playlist-add-sheet')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('music-playlist-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_deleteText));
        await tester.pumpAndSettle();
        expect(find.text('删除歌单「$longPlaylistName」？歌曲文件不会被删除'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'dialog at $size');
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('墨水屏：颜色仅黑白灰，无进度圈或多余动画', (tester) async {
    addTearDown(() => einkModeNotifier.value = false);
    final f1 = audioFile('t1.mp3');
    final t1 = _track(
      't1',
      filePath: f1.path,
      title: '当前曲',
      artist: '歌手',
      durationMs: 60000,
      addedAt: 1,
    );
    final t2 = _track(
      't2',
      filePath: missingPath('t2.mp3'),
      title: '不可用曲',
      addedAt: 2,
    );
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1', 't2']),
      ],
    );
    final player = _FakePlayer(current: t1);
    einkModeNotifier.value = true;
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_1',
      player: player,
      eink: true,
    );

    final context = tester.element(find.byType(MusicPlaylistPage));
    final palette = HomePalette.of(context);
    expect(palette.eink, isTrue);
    expect(palette.ink, Colors.black);
    expect(palette.muted, Colors.black);
    expect(palette.canvas, Colors.white);
    expect(palette.surface, Colors.white);
    expect(palette.accentFill, Colors.black);
    expect(palette.onAccent, Colors.white);
    expect(palette.line, Colors.black);
    expect(Theme.of(context).colorScheme.primary, Colors.black);
    expect(Theme.of(context).scaffoldBackgroundColor, Colors.white);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      tester.widget<AppBar>(find.byType(AppBar)).backgroundColor,
      Colors.white,
    );

    final activeTitle = _trackTitle(tester, 't1', '当前曲');
    expect(activeTitle.style?.color, Colors.black);
    expect(activeTitle.style?.fontWeight, FontWeight.w600);
    final inactiveTitle = _trackTitle(tester, 't2', '不可用曲');
    expect(inactiveTitle.style?.color, Colors.black);
    expect(inactiveTitle.style?.fontWeight, FontWeight.w400);
    expect(
      tester
          .widget<Text>(
            find.descendant(
              of: _row('t2'),
              matching: find.text(_unavailableText),
            ),
          )
          .style
          ?.color,
      Colors.black,
    );
    expect(
      tester
          .widget<Opacity>(
            find
                .descendant(of: _row('t2'), matching: find.byType(Opacity))
                .first,
          )
          .opacity,
      closeTo(0.8, 0.001),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t2'),
              matching: find.byIcon(LucideIcons.x),
            ),
          )
          .color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t2'),
              matching: find.byIcon(LucideIcons.grip_vertical),
            ),
          )
          .color,
      Colors.black,
    );
    expect(
      tester
          .widget<Text>(
            find.descendant(of: _row('t1'), matching: find.text('01:00')),
          )
          .style
          ?.color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t1'),
              matching: find.byIcon(LucideIcons.headphones),
            ),
          )
          .color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t1'),
              matching: find.byIcon(LucideIcons.x),
            ),
          )
          .color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: _row('t1'),
              matching: find.byIcon(LucideIcons.grip_vertical),
            ),
          )
          .color,
      Colors.black,
    );

    // 墨水屏下排序面板同样仅黑白灰。
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    final sortSheet = find.byKey(const ValueKey('music-playlist-sort-sheet'));
    expect(sortSheet, findsOneWidget);
    expect(tester.widget<Material>(sortSheet).color, Colors.white);
    expect(
      tester
          .widget<Text>(
            find.descendant(of: sortSheet, matching: find.text('排序方式')),
          )
          .style
          ?.color,
      Colors.black,
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: sortSheet, matching: find.byIcon(Icons.check)),
          )
          .color,
      Colors.black,
    );
    await tester.tapAt(const Offset(10, 30));
    await tester.pumpAndSettle();
    expect(sortSheet, findsNothing);

    // 墨水屏下添加面板同样仅黑白灰且不使用动画帧。
    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('music-playlist-add-sheet'));
    expect(tester.widget<Material>(sheet).color, Colors.white);
    final tile = tester.widget<CheckboxListTile>(
      find.byKey(const ValueKey('music-playlist-add-track-t1')),
    );
    expect(tile.activeColor, Colors.black);
    expect(tile.checkColor, Colors.white);
    expect(
      tester
          .widget<Text>(find.descendant(of: sheet, matching: find.text('添加歌曲')))
          .style
          ?.color,
      Colors.black,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tapAt(const Offset(10, 30));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('含 ghost 曲目 id 时重排按完整 trackIds 映射索引且可见顺序正确', (tester) async {
    final f1 = audioFile('g_t1.mp3');
    final f2 = audioFile('g_t2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final cases =
        <
          ({
            List<String> full,
            int oldIndex,
            int newIndex,
            int expectedOld,
            int expectedNew,
          })
        >[
          (
            full: const ['ghost', 't1', 't2'],
            oldIndex: 0,
            newIndex: 2,
            expectedOld: 1,
            expectedNew: 3,
          ),
          (
            full: const ['t1', 'ghost', 't2'],
            oldIndex: 0,
            newIndex: 2,
            expectedOld: 0,
            expectedNew: 3,
          ),
          (
            full: const ['t1', 't2', 'ghost'],
            oldIndex: 0,
            newIndex: 2,
            expectedOld: 0,
            expectedNew: 2,
          ),
          (
            full: const ['ghost', 't1', 't2'],
            oldIndex: 1,
            newIndex: 0,
            expectedOld: 2,
            expectedNew: 1,
          ),
        ];
    for (final item in cases) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final store = _FakeStore(
        tracks: [t1, t2],
        playlists: [_playlist('pl_ghost', '幽灵', item.full)],
      );
      await mountPage(tester, store: store, playlistId: 'pl_ghost');
      expect(_row('ghost'), findsNothing);
      _expectRowOrder(tester, const ['t1', 't2']);
      final list = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      // ignore: deprecated_member_use
      final reorder = list.onReorder!;
      reorder(item.oldIndex, item.newIndex);
      await tester.pumpAndSettle();
      expect(store.reorderCalls, [
        (
          id: 'pl_ghost',
          oldIndex: item.expectedOld,
          newIndex: item.expectedNew,
        ),
      ], reason: 'full trackIds ${item.full}');
      _expectRowOrder(tester, const ['t2', 't1']);
      expect(_row('ghost'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('底部系统导航栏 inset：列表与空态预留底部安全间距', (tester) async {
    final f1 = audioFile('inset1.mp3');
    final f2 = audioFile('inset2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_inset', '通勤', const ['t1', 't2']),
        _playlist('pl_empty', '空歌单', const []),
      ],
    );
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_inset',
      bottomInset: 34,
    );
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    final padding = list.padding!;
    expect(padding.bottom, greaterThanOrEqualTo(58));
    expect(padding.bottom, closeTo(58, 0.01));
    expect(tester.takeException(), isNull);

    // 矮屏 + inset 下空态仍可滚动到添加按钮，且按钮不被底部导航栏遮挡。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_empty',
      size: const Size(390, 220),
      bottomInset: 34,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('music-playlist-empty-add')),
    );
    await tester.pumpAndSettle();
    final buttonRect = tester.getRect(
      find.byKey(const ValueKey('music-playlist-empty-add')),
    );
    expect(buttonRect.bottom, lessThanOrEqualTo(220 - 34 + 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('读取歌单或曲库异常时显示歌单不存在且不抛未捕获异常', (tester) async {
    final f1 = audioFile('err1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    for (final failTracks in const [false, true]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final store = _FakeStore(
        tracks: [t1],
        playlists: [
          _playlist('pl_1', '通勤', const ['t1']),
        ],
      );
      if (failTracks) {
        store.tracksError = StateError('tracks failed');
      } else {
        store.playlistByIdError = StateError('playlist failed');
      }
      await mountPage(tester, store: store, playlistId: 'pl_1');
      expect(
        find.byKey(const ValueKey('music-playlist-not-found')),
        findsOneWidget,
        reason: 'failTracks=$failTracks',
      );
      expect(find.text(_notFoundText), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(const ValueKey('music-playlist-add')), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('播放队列异常时提示操作失败', (tester) async {
    final f1 = audioFile('play1.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    final player = _FakePlayer()..playError = StateError('play');
    await mountPage(tester, store: store, playlistId: 'pl_1', player: player);

    await tester.tap(_row('t1'));
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: play'), findsOneWidget);
    expect(player.playCalls, hasLength(1));
    expect(player.current, isNull);
    await _dismissSnackBars(tester);

    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pumpAndSettle();
    expect(find.text('操作失败：Bad state: play'), findsOneWidget);
    expect(player.playCalls, hasLength(2));
    expect(
      player.playCalls.last.queue.map((track) => track.id).toList(),
      const ['t1'],
    );
    expect(player.playCalls.last.index, 0);
    expect(player.current, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加入的曲目未使歌单增长时提示已在歌单中', (tester) async {
    final f1 = audioFile('noop1.mp3');
    final f2 = audioFile('noop2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '曲一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '曲二', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '通勤', const ['t1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_1');
    await tester.tap(find.byKey(const ValueKey('music-playlist-add')));
    await tester.pumpAndSettle();
    store.addTracksNoop = true;
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-track-t2')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music-playlist-add-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('已在歌单中'), findsOneWidget);
    expect(find.textContaining('已加入'), findsNothing);
    expect(store.addTracksCalls, hasLength(1));
    expect(store.addTracksCalls.single.id, 'pl_1');
    expect(store.addTracksCalls.single.trackIds, const ['t2']);
    _expectRowOrder(tester, const ['t1']);
    expect(_row('t2'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('didUpdateWidget 在歌单、存储或播放器变化时重绑监听并刷新', (tester) async {
    final f1 = audioFile('u1.mp3');
    final f2 = audioFile('u2.mp3');
    final t1 = _track('t1', filePath: f1.path, title: '一', addedAt: 1);
    final t2 = _track('t2', filePath: f2.path, title: '二', addedAt: 2);
    final store1 = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '歌单一', const ['t1']),
      ],
    );
    final store2 = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_1', '改名单', const ['t1']),
        _playlist('pl_2', '歌单二', const ['t2'], createdAt: 2),
      ],
    );
    final player1 = _FakePlayer();
    final player2 = _FakePlayer();
    final phase = ValueNotifier<int>(0);
    addTearDown(phase.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<int>(
          valueListenable: phase,
          builder: (context, value, _) => MusicPlaylistPage(
            key: const ValueKey('playlist-page-under-test'),
            playlistId: value == 0 ? 'pl_1' : 'pl_2',
            store: value == 0 ? store1 : store2,
            player: value == 0 ? player1 : player2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_row('t1'), findsOneWidget);
    expect(_row('t2'), findsNothing);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('歌单一')),
      findsOneWidget,
    );

    phase.value = 1;
    await tester.pumpAndSettle();
    expect(_row('t1'), findsNothing);
    expect(_row('t2'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('歌单二')),
      findsOneWidget,
    );
    final palette = HomePalette.of(
      tester.element(find.byType(MusicPlaylistPage)),
    );
    expect(_trackTitle(tester, 't2', '二').style?.color, palette.ink);

    // 旧 store 变更不再触发重载；新 store 的变更仍会刷新。
    store1.changes.value++;
    await tester.pumpAndSettle();
    expect(_row('t2'), findsOneWidget);
    expect(_row('t1'), findsNothing);
    await store2.renamePlaylist('pl_2', '新名字');
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('新名字')),
      findsOneWidget,
    );

    // 旧 player 通知不再影响页面；新 player 切歌刷新高亮。
    player1.setCurrent(t2);
    await tester.pumpAndSettle();
    expect(_trackTitle(tester, 't2', '二').style?.color, palette.ink);
    player2.setCurrent(t2);
    await tester.pump();
    expect(_trackTitle(tester, 't2', '二').style?.color, palette.accentFill);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌单内搜索：中英文/多关键词、计数、清空与无结果空态', (tester) async {
    final f1 = audioFile('s1.mp3');
    final f2 = audioFile('s2.mp3');
    final f3 = audioFile('s3.mp3');
    final t1 = _track(
      's1',
      filePath: f1.path,
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      addedAt: 1,
    );
    final t2 = _track(
      's2',
      filePath: f2.path,
      title: 'Shape of You',
      artist: 'Ed Sheeran',
      album: 'Divide',
      addedAt: 2,
    );
    final t3 = _track(
      's3',
      filePath: f3.path,
      title: '稻香',
      artist: '周杰伦',
      album: '魔杰座',
      addedAt: 3,
    );
    final store = _FakeStore(
      tracks: [t1, t2, t3],
      playlists: [
        _playlist('pl_search', '搜索歌单', const ['s1', 's2', 's3']),
      ],
    );
    final player = await mountPage(
      tester,
      store: store,
      playlistId: 'pl_search',
    );
    final searchField = find.byKey(
      const ValueKey('music-playlist-search-field'),
    );
    expect(searchField, findsOneWidget);
    expect(find.text('搜索歌曲、歌手或专辑'), findsOneWidget);
    expect(find.byKey(const ValueKey('music-playlist-sort')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );
    expect(find.byType(ReorderableListView), findsOneWidget);
    _expectRowOrder(tester, ['s1', 's2', 's3']);

    // 中文标题/歌手、英文大小写与多关键词 AND 搜索。
    await tester.enterText(searchField, '晴天');
    await tester.pump();
    expect(_row('s1'), findsOneWidget);
    expect(_row('s2'), findsNothing);
    expect(_row('s3'), findsNothing);
    expect(find.text('找到 1 首歌曲'), findsOneWidget);
    expect(find.byType(ReorderableListView), findsNothing);
    expect(find.byIcon(LucideIcons.grip_vertical), findsNothing);
    expect(
      find.byKey(const ValueKey('music-playlist-search-clear')),
      findsOneWidget,
    );

    for (final query in const ['shape', 'SHAPE OF', 'ed sheeran', 'divide']) {
      await tester.enterText(searchField, query);
      await tester.pump();
      expect(_row('s2'), findsOneWidget, reason: query);
      expect(_row('s1'), findsNothing, reason: query);
      expect(_row('s3'), findsNothing, reason: query);
    }
    await tester.enterText(searchField, '周杰伦');
    await tester.pump();
    expect(_row('s1'), findsOneWidget);
    expect(_row('s2'), findsNothing);
    expect(_row('s3'), findsOneWidget);
    _expectRowOrder(tester, ['s1', 's3']);
    expect(find.text('找到 2 首歌曲'), findsOneWidget);

    await tester.enterText(searchField, '周杰伦 稻香');
    await tester.pump();
    expect(_row('s3'), findsOneWidget);
    expect(_row('s1'), findsNothing);
    expect(find.text('找到 1 首歌曲'), findsOneWidget);

    // 无结果空态与清空按钮恢复完整列表。
    await tester.enterText(searchField, '不存在');
    await tester.pump();
    expect(_row('s1'), findsNothing);
    expect(
      find.byKey(const ValueKey('music-playlist-search-empty')),
      findsOneWidget,
    );
    expect(find.text('没有找到匹配的歌曲'), findsOneWidget);
    expect(find.text('换个关键词试试，中英文均可搜索'), findsOneWidget);
    expect(find.text('找到 0 首歌曲'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-search-empty-clear')),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(searchField).controller?.text, isEmpty);
    expect(_row('s1'), findsOneWidget);
    expect(_row('s2'), findsOneWidget);
    expect(_row('s3'), findsOneWidget);
    _expectRowOrder(tester, ['s1', 's2', 's3']);
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byIcon(LucideIcons.grip_vertical), findsNWidgets(3));
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );

    // 搜索框清除按钮同样恢复全部；点击结果按过滤后的列表作为播放队列。
    await tester.enterText(searchField, '周杰伦');
    await tester.pump();
    await tester.tap(_row('s3'));
    await tester.pump();
    expect(player.playCalls.last.queue.map((t) => t.id).toList(), ['s1', 's3']);
    expect(player.playCalls.last.index, 1);

    await tester.tap(find.byKey(const ValueKey('music-playlist-search-clear')));
    await tester.pumpAndSettle();
    expect(_row('s2'), findsOneWidget);
    expect(find.text('找到 2 首歌曲'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌单排序：首字母/歌手/专辑/时长/最近添加与恢复歌单顺序', (tester) async {
    final files = <String, File>{
      for (final id in const ['a', 'z', 'd', 'u', 'q1', 'q2', 'y'])
        id: audioFile('$id.mp3'),
    };
    final tracks = <MusicTrack>[
      _track(
        'a',
        filePath: files['a']!.path,
        title: 'A-Lin 歌',
        artist: 'A-Lin',
        album: 'Z Album',
        durationMs: 200000,
        addedAt: 5,
      ),
      _track(
        'z',
        filePath: files['z']!.path,
        title: 'Shape of You',
        artist: 'Ed Sheeran',
        album: 'Divide',
        durationMs: 0,
        addedAt: 0,
      ),
      _track(
        'd',
        filePath: files['d']!.path,
        title: '稻香',
        artist: '周杰伦',
        album: '魔杰座',
        durationMs: 223000,
        addedAt: 3,
      ),
      _track(
        'u',
        filePath: files['u']!.path,
        title: '演员',
        artist: '薛之谦',
        album: '绅士',
        durationMs: 261000,
        addedAt: 6,
      ),
      _track(
        'q1',
        filePath: files['q1']!.path,
        title: '七里香',
        artist: '周杰伦',
        album: '七里香',
        durationMs: 299000,
        addedAt: 2,
      ),
      _track(
        'q2',
        filePath: files['q2']!.path,
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        durationMs: 269000,
        addedAt: 1,
      ),
      _track(
        'y',
        filePath: files['y']!.path,
        title: '夜曲',
        artist: '周杰伦',
        album: '十一月的萧邦',
        durationMs: 226000,
        addedAt: 4,
      ),
    ];
    const originalOrder = ['q2', 'z', 'd', 'u', 'a', 'q1', 'y'];
    final store = _FakeStore(
      tracks: tracks,
      playlists: [_playlist('pl_sort', '排序歌单', originalOrder)],
    );
    await mountPage(tester, store: store, playlistId: 'pl_sort');
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byIcon(LucideIcons.grip_vertical), findsNWidgets(7));
    _expectRowOrder(tester, originalOrder);

    Future<void> openSort() async {
      await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('music-playlist-sort-sheet')),
        findsOneWidget,
      );
      expect(find.text('排序方式'), findsOneWidget);
    }

    await openSort();
    for (final mode in const [
      'playlistOrder',
      'titleInitial',
      'artist',
      'album',
      'durationShort',
      'durationLong',
      'recentlyAdded',
    ]) {
      expect(
        find.byKey(ValueKey('music-playlist-sort-$mode')),
        findsOneWidget,
        reason: mode,
      );
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-playlist-sort-playlistOrder')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
        matching: find.byIcon(Icons.check),
      ),
      findsNothing,
    );

    final cases = <String, List<String>>{
      'titleInitial': ['a', 'd', 'q1', 'q2', 'z', 'u', 'y'],
      'artist': ['a', 'z', 'u', 'd', 'q1', 'q2', 'y'],
      'album': ['z', 'd', 'q1', 'u', 'y', 'q2', 'a'],
      'durationShort': ['a', 'd', 'y', 'u', 'q2', 'q1', 'z'],
      'durationLong': ['q1', 'q2', 'u', 'y', 'd', 'a', 'z'],
      'recentlyAdded': ['u', 'a', 'y', 'd', 'q1', 'q2', 'z'],
    };
    var sheetOpen = true;
    var currentMode = 'playlistOrder';
    for (final entry in cases.entries) {
      if (!sheetOpen) await openSort();
      expect(
        find.descendant(
          of: find.byKey(ValueKey('music-playlist-sort-$currentMode')),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
        reason: 'current $currentMode before ${entry.key}',
      );
      if (entry.key != currentMode) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('music-playlist-sort-${entry.key}')),
            matching: find.byIcon(Icons.check),
          ),
          findsNothing,
          reason: entry.key,
        );
      }
      await tester.tap(
        find.byKey(ValueKey('music-playlist-sort-${entry.key}')),
      );
      await tester.pumpAndSettle();
      sheetOpen = false;
      currentMode = entry.key;
      expect(
        find.byKey(const ValueKey('music-playlist-sort-sheet')),
        findsNothing,
      );
      _expectRowOrder(tester, entry.value);
      expect(find.byType(ReorderableListView), findsNothing, reason: entry.key);
      expect(find.byIcon(LucideIcons.grip_vertical), findsNothing);
      expect(
        find.byKey(const ValueKey('music-playlist-filter-summary')),
        findsOneWidget,
      );
      expect(store.reorderCalls, isEmpty);
    }

    // 工具提示显示当前排序，恢复歌单顺序后拖拽重排恢复。
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('music-playlist-sort')))
          .tooltip,
      '排序：最近添加（曲库）',
    );
    await openSort();
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-playlistOrder')),
    );
    await tester.pumpAndSettle();
    _expectRowOrder(tester, originalOrder);
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byIcon(LucideIcons.grip_vertical), findsNWidgets(7));
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('music-playlist-sort')))
          .tooltip,
      '排序：歌单顺序',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索与排序组合：结果按当前排序展示并作为播放队列，清空搜索保留排序', (tester) async {
    final files = <String, File>{
      for (final id in const ['d', 'q1', 'q2', 'y', 'a'])
        id: audioFile('$id.mp3'),
    };
    final tracks = <MusicTrack>[
      _track(
        'd',
        filePath: files['d']!.path,
        title: '稻香',
        artist: '周杰伦',
        album: '魔杰座',
      ),
      _track(
        'q1',
        filePath: files['q1']!.path,
        title: '七里香',
        artist: '周杰伦',
        album: '七里香',
      ),
      _track(
        'q2',
        filePath: files['q2']!.path,
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
      ),
      _track(
        'y',
        filePath: files['y']!.path,
        title: '夜曲',
        artist: '周杰伦',
        album: '十一月的萧邦',
      ),
      _track(
        'a',
        filePath: files['a']!.path,
        title: 'A-Lin 歌',
        artist: 'A-Lin',
        album: 'Z Album',
      ),
    ];
    final store = _FakeStore(
      tracks: tracks,
      playlists: [
        _playlist('pl_combo', '组合', const ['q2', 'd', 'q1', 'y', 'a']),
      ],
    );
    final player = await mountPage(
      tester,
      store: store,
      playlistId: 'pl_combo',
    );
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort-artist')));
    await tester.pumpAndSettle();
    _expectRowOrder(tester, ['a', 'd', 'q1', 'q2', 'y']);

    final searchField = find.byKey(
      const ValueKey('music-playlist-search-field'),
    );
    await tester.enterText(searchField, '周杰伦');
    await tester.pump();
    _expectRowOrder(tester, ['d', 'q1', 'q2', 'y']);
    expect(find.text('找到 4 首歌曲 · 排序：歌手 A–Z'), findsOneWidget);
    expect(find.byType(ReorderableListView), findsNothing);

    await tester.tap(_row('q1'));
    await tester.pump();
    expect(player.playCalls.last.queue.map((t) => t.id).toList(), [
      'd',
      'q1',
      'q2',
      'y',
    ]);
    expect(player.playCalls.last.index, 1);

    // 播放全部使用当前可见（过滤+排序）结果。
    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pump();
    expect(player.playCalls.last.queue.map((t) => t.id).toList(), [
      'd',
      'q1',
      'q2',
      'y',
    ]);
    expect(player.playCalls.last.index, 0);

    await tester.tap(find.byKey(const ValueKey('music-playlist-search-clear')));
    await tester.pumpAndSettle();
    _expectRowOrder(tester, ['a', 'd', 'q1', 'q2', 'y']);
    expect(find.text('排序：歌手 A–Z'), findsOneWidget);
    expect(find.text('找到 4 首歌曲 · 排序：歌手 A–Z'), findsNothing);
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp + 2.0 字号：搜索栏、无结果空态与排序面板不溢出', (tester) async {
    final f1 = audioFile('n1.mp3');
    final f2 = audioFile('n2.mp3');
    final t1 = _track(
      'n1',
      filePath: f1.path,
      title: '很长的中文歌曲标题' * 4,
      artist: '很长的歌手名' * 3,
      album: '很长的专辑名' * 3,
      durationMs: 60000,
    );
    final t2 = _track(
      'n2',
      filePath: f2.path,
      title: 'A Very Long English Song Title For Testing',
      artist: 'A Very Long English Artist Name',
      durationMs: 120000,
    );
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_narrow', '窄屏', const ['n1', 'n2']),
      ],
    );
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_narrow',
      size: const Size(320, 640),
      textScale: 2.0,
    );
    expect(
      find.byKey(const ValueKey('music-playlist-search-field')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-sort-sheet')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.byKey(const ValueKey('music-playlist-search-field')),
      '完全不存在的关键词',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music-playlist-search-empty')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('英文 320dp + 2.0 字号：搜索栏、排序面板与无结果空态不溢出', (tester) async {
    final f1 = audioFile('en1.mp3');
    final t1 = _track(
      'en1',
      filePath: f1.path,
      title: 'A Very Long English Song Title For Narrow Layout',
      artist: 'A Very Long English Artist Name',
      album: 'A Very Long English Album Name',
      durationMs: 60000,
    );
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_en', 'English Playlist', const ['en1']),
      ],
    );
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_en',
      size: const Size(320, 640),
      textScale: 2.0,
      locale: const Locale('en', 'US'),
    );
    final searchField = find.byKey(
      const ValueKey('music-playlist-search-field'),
    );
    expect(searchField, findsOneWidget);
    expect(find.text('Search songs, artists or albums'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-sort-sheet')),
      findsOneWidget,
    );
    expect(find.text('Sort by'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final recentlyAdded = find.byKey(
      const ValueKey('music-playlist-sort-recentlyAdded'),
    );
    await tester.ensureVisible(recentlyAdded);
    await tester.pumpAndSettle();
    await tester.tap(recentlyAdded);
    await tester.pumpAndSettle();
    expect(find.text('Sort: Recently added (library)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.enterText(searchField, 'no such song');
    await tester.pump();
    expect(find.text('No matching songs'), findsOneWidget);
    expect(
      find.text('Try another keyword in Chinese or English'),
      findsOneWidget,
    );
    expect(find.text('Clear search'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换歌单时重置搜索与排序', (tester) async {
    final f1 = audioFile('c1.mp3');
    final f2 = audioFile('c2.mp3');
    final t1 = _track('c1', filePath: f1.path, title: '晴天', artist: '周杰伦');
    final t2 = _track('c2', filePath: f2.path, title: '稻香', artist: '周杰伦');
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_a', '甲', const ['c1', 'c2']),
        _playlist('pl_b', '乙', const ['c2', 'c1'], createdAt: 2),
      ],
    );
    final currentId = ValueNotifier<String>('pl_a');
    addTearDown(currentId.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<String>(
          valueListenable: currentId,
          builder: (context, id, _) => MusicPlaylistPage(
            key: const ValueKey('playlist-switch'),
            playlistId: id,
            store: store,
            player: _FakePlayer(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
    );
    await tester.pumpAndSettle();
    _expectRowOrder(tester, ['c2', 'c1']); // 稻香(D) before 晴天(Q)
    await tester.enterText(
      find.byKey(const ValueKey('music-playlist-search-field')),
      '晴天',
    );
    await tester.pump();
    expect(_row('c1'), findsOneWidget);
    expect(_row('c2'), findsNothing);

    currentId.value = 'pl_b';
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('music-playlist-search-field')),
          )
          .controller
          ?.text,
      isEmpty,
    );
    expect(find.byType(ReorderableListView), findsOneWidget);
    _expectRowOrder(tester, ['c2', 'c1']); // 乙歌单原始顺序
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('空白/纯标点查询不触发过滤且保持拖拽重排', (tester) async {
    final f1 = audioFile('w1.mp3');
    final f2 = audioFile('w2.mp3');
    final t1 = _track('w1', filePath: f1.path, title: '晴天', addedAt: 1);
    final t2 = _track('w2', filePath: f2.path, title: '稻香', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_ws', '空白', const ['w1', 'w2']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_ws');
    final field = find.byKey(const ValueKey('music-playlist-search-field'));
    for (final query in const ['   ', '·', '，。']) {
      await tester.enterText(field, query);
      await tester.pump();
      expect(_row('w1'), findsOneWidget, reason: query);
      expect(_row('w2'), findsOneWidget, reason: query);
      expect(find.byType(ReorderableListView), findsOneWidget, reason: query);
      expect(
        find.byKey(const ValueKey('music-playlist-filter-summary')),
        findsNothing,
        reason: query,
      );
      expect(
        find.byKey(const ValueKey('music-playlist-search-clear')),
        findsNothing,
        reason: query,
      );
    }
    await tester.enterText(field, '晴天');
    await tester.pump();
    expect(_row('w1'), findsOneWidget);
    expect(_row('w2'), findsNothing);
    expect(
      find.byKey(const ValueKey('music-playlist-search-clear')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入法组词中不立即过滤，上屏后再应用搜索', (tester) async {
    final f1 = audioFile('ime1.mp3');
    final f2 = audioFile('ime2.mp3');
    final t1 = _track('ime1', filePath: f1.path, title: '晴天', addedAt: 1);
    final t2 = _track('ime2', filePath: f2.path, title: '稻香', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_ime', '输入法', const ['ime1', 'ime2']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_ime');
    final field = find.byKey(const ValueKey('music-playlist-search-field'));
    await tester.tap(field);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'qing',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump();
    // 组词中：保持完整列表，不闪烁无结果/计数。
    expect(_row('ime1'), findsOneWidget);
    expect(_row('ime2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music-playlist-search-empty')),
      findsNothing,
    );

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '晴天',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange.empty,
      ),
    );
    await tester.pump();
    expect(_row('ime1'), findsOneWidget);
    expect(_row('ime2'), findsNothing);
    expect(find.text('找到 1 首歌曲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('排序面板：输入法键盘弹出时收起焦点并抬升面板', (tester) async {
    final f1 = audioFile('kb1.mp3');
    final t1 = _track('kb1', filePath: f1.path, title: '晴天', addedAt: 1);
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_kb', '键盘', const ['kb1']),
      ],
    );
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_kb',
      viewInsetsBottom: 260,
    );
    final field = find.byKey(const ValueKey('music-playlist-search-field'));
    await tester.tap(field);
    await tester.pump(const Duration(milliseconds: 600));
    final editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    expect(editable.focusNode.hasFocus, isFalse);
    final sheet = find.byKey(const ValueKey('music-playlist-sort-sheet'));
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).bottom, lessThanOrEqualTo(844 - 260 + 0.5));
    expect(find.text('排序方式'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-sort-sheet')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('无结果空态预留底部系统安全区', (tester) async {
    final f1 = audioFile('bi1.mp3');
    final t1 = _track('bi1', filePath: f1.path, title: '晴天', addedAt: 1);
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_bi', '安全区', const ['bi1']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_bi', bottomInset: 48);
    await tester.enterText(
      find.byKey(const ValueKey('music-playlist-search-field')),
      '不存在',
    );
    await tester.pump();
    final clear = find.byKey(
      const ValueKey('music-playlist-search-empty-clear'),
    );
    expect(clear, findsOneWidget);
    expect(tester.getRect(clear).bottom, lessThanOrEqualTo(844 - 48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索栏与排序选项提供语义标签和选中状态', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      final f1 = audioFile('sm1.mp3');
      final t1 = _track('sm1', filePath: f1.path, title: '晴天', addedAt: 1);
      final store = _FakeStore(
        tracks: [t1],
        playlists: [
          _playlist('pl_sm', '语义', const ['sm1']),
        ],
      );
      await mountPage(tester, store: store, playlistId: 'pl_sm');
      final field = find.byKey(const ValueKey('music-playlist-search-field'));
      final fieldNode = tester.getSemantics(field);
      expect(fieldNode.label, contains('搜索歌曲、歌手或专辑'));

      await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
      await tester.pumpAndSettle();
      final titleNode = tester.getSemantics(
        find.byKey(const ValueKey('music-playlist-sort-title')),
      );
      expect(titleNode.flagsCollection.isHeader, isTrue);
      final playlistOrderNode = tester.getSemantics(
        find.byKey(const ValueKey('music-playlist-sort-playlistOrder')),
      );
      expect(playlistOrderNode.label, contains('歌单顺序'));
      expect(playlistOrderNode.flagsCollection.isSelected, Tristate.isTrue);
      final artistNode = tester.getSemantics(
        find.byKey(const ValueKey('music-playlist-sort-artist')),
      );
      expect(artistNode.label, contains('歌手 A–Z'));
      expect(artistNode.flagsCollection.isSelected, Tristate.isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets('搜索过滤后排除缺失文件并用可见队列播放', (tester) async {
    final f1 = audioFile('mv1.mp3');
    final f2 = audioFile('mv2.mp3');
    final t1 = _track('mv1', filePath: f1.path, title: '测试晴天', addedAt: 1);
    final missing = _track(
      'mv2',
      filePath: missingPath('mv2-missing.mp3'),
      title: '测试不可用',
      addedAt: 2,
    );
    final t3 = _track('mv3', filePath: f2.path, title: '测试稻香', addedAt: 3);
    final store = _FakeStore(
      tracks: [t1, missing, t3],
      playlists: [
        _playlist('pl_mv', '缺失过滤', const ['mv1', 'mv2', 'mv3']),
      ],
    );
    final player = await mountPage(tester, store: store, playlistId: 'pl_mv');
    final field = find.byKey(const ValueKey('music-playlist-search-field'));
    await tester.enterText(field, '测试');
    await tester.pump();
    expect(_row('mv1'), findsOneWidget);
    expect(_row('mv2'), findsOneWidget);
    expect(_row('mv3'), findsOneWidget);
    expect(
      find.descendant(of: _row('mv2'), matching: find.text(_unavailableText)),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('music-playlist-play-all')));
    await tester.pump();
    expect(player.playCalls.last.queue.map((t) => t.id).toList(), [
      'mv1',
      'mv3',
    ]);
    expect(player.playCalls.last.index, 0);

    await tester.tap(_row('mv3'));
    await tester.pump();
    expect(player.playCalls.last.queue.map((t) => t.id).toList(), [
      'mv1',
      'mv3',
    ]);
    expect(player.playCalls.last.index, 1);
    await tester.tap(_row('mv2'));
    await tester.pump();
    expect(player.playCalls, hasLength(2));

    await tester.enterText(field, '不可用');
    await tester.pump();
    expect(_row('mv2'), findsOneWidget);
    expect(_row('mv1'), findsNothing);
    expect(find.byKey(const ValueKey('music-playlist-play-all')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('store 变更刷新歌单时保留搜索与排序', (tester) async {
    final f1 = audioFile('st1.mp3');
    final f2 = audioFile('st2.mp3');
    final t1 = _track(
      'st1',
      filePath: f1.path,
      title: '晴天',
      artist: '周杰伦',
      addedAt: 1,
    );
    final t2 = _track(
      'st2',
      filePath: f2.path,
      title: '稻香',
      artist: '周杰伦',
      addedAt: 2,
    );
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_st', '旧名', const ['st1', 'st2']),
      ],
    );
    await mountPage(tester, store: store, playlistId: 'pl_st');
    final field = find.byKey(const ValueKey('music-playlist-search-field'));
    await tester.enterText(field, '周杰伦');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
    );
    await tester.pumpAndSettle();
    _expectRowOrder(tester, ['st2', 'st1']);

    await store.renamePlaylist('pl_st', '新名');
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('新名')),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(field).controller?.text, '周杰伦');
    expect(find.text('找到 2 首歌曲 · 排序：首字母 A–Z'), findsOneWidget);
    _expectRowOrder(tester, ['st2', 'st1']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('排序面板打开期间切换歌单会丢弃旧选择', (tester) async {
    final f1 = audioFile('sw1.mp3');
    final f2 = audioFile('sw2.mp3');
    final t1 = _track('sw1', filePath: f1.path, title: '晴天', addedAt: 1);
    final t2 = _track('sw2', filePath: f2.path, title: '稻香', addedAt: 2);
    final store = _FakeStore(
      tracks: [t1, t2],
      playlists: [
        _playlist('pl_sw1', '甲', const ['sw1', 'sw2']),
        _playlist('pl_sw2', '乙', const ['sw2', 'sw1'], createdAt: 2),
      ],
    );
    final currentId = ValueNotifier<String>('pl_sw1');
    addTearDown(currentId.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<String>(
          valueListenable: currentId,
          builder: (context, id, _) => MusicPlaylistPage(
            key: const ValueKey('playlist-sheet-switch'),
            playlistId: id,
            store: store,
            player: _FakePlayer(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    currentId.value = 'pl_sw2';
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('music-playlist-sort-sheet')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('music-playlist-sort-titleInitial')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReorderableListView), findsOneWidget);
    _expectRowOrder(tester, ['sw2', 'sw1']);
    expect(
      find.byKey(const ValueKey('music-playlist-filter-summary')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('短屏 320x360 + 3.0 字号：搜索、滚动排序面板与无结果均不溢出', (tester) async {
    final f1 = audioFile('tiny1.mp3');
    final t1 = _track(
      'tiny1',
      filePath: f1.path,
      title: '很长的歌曲标题' * 4,
      artist: '歌手' * 4,
      durationMs: 60000,
    );
    final store = _FakeStore(
      tracks: [t1],
      playlists: [
        _playlist('pl_tiny', '短屏', const ['tiny1']),
      ],
    );
    await mountPage(
      tester,
      store: store,
      playlistId: 'pl_tiny',
      size: const Size(320, 360),
      textScale: 3.0,
    );
    expect(
      find.byKey(const ValueKey('music-playlist-search-field')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('music-playlist-sort')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('music-playlist-sort-sheet'));
    expect(sheet, findsOneWidget);
    final recentlyAdded = find.byKey(
      const ValueKey('music-playlist-sort-recentlyAdded'),
    );
    await tester.ensureVisible(recentlyAdded);
    await tester.pumpAndSettle();
    await tester.tap(recentlyAdded);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.byKey(const ValueKey('music-playlist-search-field')),
      '不存在',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music-playlist-search-empty')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
