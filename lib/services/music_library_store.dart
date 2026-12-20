import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_log.dart';

/// One imported local audio file.
@immutable
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.filePath,
    required this.sourceName,
    required this.sizeBytes,
    required this.addedAt,
    this.durationMs = 0,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String filePath;
  final String sourceName;
  final int sizeBytes;
  final int addedAt;
  final int durationMs;

  String get subtitle =>
      [artist, album].where((v) => v.trim().isNotEmpty).join(' · ');

  MusicTrack copyWith({int? durationMs}) => MusicTrack(
    id: id,
    title: title,
    artist: artist,
    album: album,
    filePath: filePath,
    sourceName: sourceName,
    sizeBytes: sizeBytes,
    addedAt: addedAt,
    durationMs: durationMs ?? this.durationMs,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'filePath': filePath,
    'sourceName': sourceName,
    'sizeBytes': sizeBytes,
    'addedAt': addedAt,
    'durationMs': durationMs,
  };

  static MusicTrack? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    final filePath = raw['filePath']?.toString() ?? '';
    if (id.isEmpty || filePath.isEmpty) return null;
    return MusicTrack(
      id: id,
      title: raw['title']?.toString() ?? p.basenameWithoutExtension(filePath),
      artist: raw['artist']?.toString() ?? '',
      album: raw['album']?.toString() ?? '',
      filePath: filePath,
      sourceName: raw['sourceName']?.toString() ?? p.basename(filePath),
      sizeBytes: (raw['sizeBytes'] as num?)?.toInt() ?? 0,
      addedAt: (raw['addedAt'] as num?)?.toInt() ?? 0,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// A picked file waiting to be copied into the private music directory.
@immutable
class MusicImportSource {
  const MusicImportSource({required this.path, required this.name});

  final String path;
  final String name;
}

/// Last playback session, restored after a cold start.
@immutable
class MusicPlaybackState {
  const MusicPlaybackState({
    required this.queueIds,
    required this.index,
    required this.positionMs,
  });

  final List<String> queueIds;
  final int index;
  final int positionMs;
}


/// Local music library. Audio files are copied into the app support directory;
/// the box only holds plain maps, matching the other stores in this repo.
class MusicLibraryStore {
  MusicLibraryStore._();

  static final MusicLibraryStore instance = MusicLibraryStore._();

  static const boxName = 'music_library_v1';
  static const _keyPrefix = 'track:';
  static const _stateKey = 'state:playback';
  static const _directoryName = 'music';

  Box<dynamic>? _box;
  Future<Directory>? _directoryFuture;
  final Random _random = Random();

  /// Bumped after every mutation so pages can rebuild without polling.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  bool get isReady => _box?.isOpen ?? false;

  /// Optional data: a failed open only degrades the music page.
  Future<void> warmUp() async {
    if (isReady) return;
    try {
      _box = await Hive.openBox<dynamic>(boxName);
    } catch (error) {
      AppLog.w('music', '音乐库不可用: $error');
    }
  }

  Future<Box<dynamic>?> _ready() async {
    if (!isReady) await warmUp();
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  List<MusicTrack> tracks() {
    final box = _box;
    if (box == null || !box.isOpen) return const <MusicTrack>[];
    final rows = <MusicTrack>[
      for (final key in box.keys)
        if (key is String && key.startsWith(_keyPrefix))
          ?MusicTrack.fromMap(box.get(key)),
    ];
    rows.sort((a, b) {
      final byAdded = a.addedAt.compareTo(b.addedAt);
      return byAdded != 0 ? byAdded : a.title.compareTo(b.title);
    });
    return rows;
  }

  MusicTrack? trackById(String id) {
    final box = _box;
    if (box == null || !box.isOpen) return null;
    return MusicTrack.fromMap(box.get('$_keyPrefix$id'));
  }

  Future<Directory> _musicDirectory() => _directoryFuture ??= () async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory(p.join(root.path, _directoryName));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }();

  /// Copies picked files into the private music directory. Files already
  /// imported (same name and size) are skipped.
  Future<({int imported, int skipped})> importSources(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
  }) async {
    final box = await _ready();
    if (box == null) throw StateError('音乐库存储不可用');
    final known = <String>{
      for (final track in tracks()) '${track.sourceName}|${track.sizeBytes}',
    };
    final directory = await _musicDirectory();
    var imported = 0;
    var skipped = 0;
    for (var i = 0; i < sources.length; i++) {
      final source = sources[i];
      try {
        final file = File(source.path);
        if (!await file.exists()) {
          skipped++;
        } else {
          final sizeBytes = await file.length();
          if (!known.add('${source.name}|$sizeBytes')) {
            skipped++;
          } else {
            final id = _newId();
            final extension = p.extension(source.name).toLowerCase();
            final target = File(p.join(directory.path, '$id$extension'));
            await file.copy(target.path);
            final track = MusicTrack(
              id: id,
              title: _titleFromName(source.name),
              artist: '',
              album: '',
              filePath: target.path,
              sourceName: source.name,
              sizeBytes: sizeBytes,
              addedAt: DateTime.now().millisecondsSinceEpoch,
            );
            await box.put('$_keyPrefix$id', track.toMap());
            imported++;
          }
        }
      } catch (error) {
        AppLog.w('music', '导入失败 ${source.name}: $error');
        skipped++;
      }
      onProgress?.call(i + 1, sources.length);
    }
    if (imported > 0) changes.value++;
    return (imported: imported, skipped: skipped);
  }

  Future<void> remove(MusicTrack track) async {
    final box = await _ready();
    if (box != null) await box.delete('$_keyPrefix${track.id}');
    try {
      final file = File(track.filePath);
      if (await file.exists()) await file.delete();
    } catch (error) {
      AppLog.w('music', '删除文件失败 ${track.filePath}: $error');
    }
    changes.value++;
  }

  /// Playback reports the real duration once the decoder knows it.
  Future<void> updateDuration(String id, int durationMs) async {
    final box = await _ready();
    if (box == null || durationMs <= 0) return;
    final track = trackById(id);
    if (track == null || track.durationMs == durationMs) return;
    await box.put(
      '$_keyPrefix$id',
      track.copyWith(durationMs: durationMs).toMap(),
    );
    changes.value++;
  }

  Future<MusicPlaybackState?> playbackState() async {
    final box = await _ready();
    final raw = box?.get(_stateKey);
    if (raw is! Map) return null;
    final ids = raw['queueIds'];
    return MusicPlaybackState(
      queueIds: [if (ids is List) for (final id in ids) id.toString()],
      index: (raw['index'] as num?)?.toInt() ?? 0,
      positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> savePlaybackState(MusicPlaybackState state) async {
    final box = await _ready();
    if (box == null) return;
    await box.put(_stateKey, {
      'queueIds': state.queueIds,
      'index': state.index,
      'positionMs': state.positionMs,
    });
  }

  String _newId() =>
      'music_${DateTime.now().microsecondsSinceEpoch}_'
      '${_random.nextInt(1 << 20).toRadixString(16)}';

  static String _titleFromName(String name) {
    final base = p.basenameWithoutExtension(name).trim();
    final stripped = base
        .replaceFirst(RegExp(r'^\s*\d{1,3}[\s._-]+'), '')
        .replaceAll('_', ' ')
        .trim();
    return stripped.isEmpty ? base : stripped;
  }
}
