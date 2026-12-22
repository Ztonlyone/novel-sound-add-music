import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics_store.dart';

List<int> _synchsafe(int value) => [
  (value >> 21) & 0x7F,
  (value >> 14) & 0x7F,
  (value >> 7) & 0x7F,
  value & 0x7F,
];

List<int> _be32(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _le32(int value) => [
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

/// ID3v2.3 frame: 4-byte ASCII id + big-endian size + 2 flag bytes + payload.
List<int> _id3v23Frame(String id, List<int> payload) => [
  ...latin1.encode(id),
  ..._be32(payload.length),
  0,
  0,
  ...payload,
];

List<int> _textFrame(String id, String text) => _id3v23Frame(id, [
  3, // UTF-8
  ...utf8.encode(text),
]);

List<int> _apicFrame(String mime, List<int> image, {int pictureType = 3}) =>
    _id3v23Frame('APIC', [
      0, // Latin-1 description
      ...latin1.encode(mime),
      0,
      pictureType,
      0, // empty description terminator
      ...image,
    ]);

/// ID3v2.3 `USLT` payload: encoding(0/1/3) + language(3 bytes) +
/// NUL-terminated descriptor (UTF-16 uses 00 00) + lyrics text.
List<int> _usltPayload(
  String text, {
  int encoding = 3,
  String language = 'eng',
  String description = '',
}) {
  final out = <int>[encoding];
  final lang = latin1.encode(language);
  out.addAll(
    lang.length >= 3
        ? lang.sublist(0, 3)
        : [...lang, ...List<int>.filled(3 - lang.length, 0x20)],
  );
  switch (encoding) {
    case 1:
      // Descriptor terminator 00 00 (empty descriptor), then UTF-16LE + BOM.
      out
        ..add(0)
        ..add(0)
        ..addAll(const [0xFF, 0xFE]);
      for (final unit in text.codeUnits) {
        out
          ..add(unit & 0xFF)
          ..add((unit >> 8) & 0xFF);
      }
    case 0:
      out
        ..addAll(latin1.encode(description))
        ..add(0)
        ..addAll(latin1.encode(text));
    default:
      out
        ..addAll(utf8.encode(description))
        ..add(0)
        ..addAll(utf8.encode(text));
  }
  return out;
}

List<int> _usltFrame(
  String text, {
  int encoding = 3,
  String language = 'eng',
  String description = '',
}) => _id3v23Frame(
  'USLT',
  _usltPayload(
    text,
    encoding: encoding,
    language: language,
    description: description,
  ),
);

List<int> _mp3WithId3v23(List<List<int>> frames) {
  final body = <int>[for (final frame in frames) ...frame];
  return [
    0x49,
    0x44,
    0x33, // "ID3"
    3,
    0,
    0,
    ..._synchsafe(body.length),
    ...body,
    0xFF,
    0xFB,
    0x90,
    0x00,
  ];
}

List<int> _flacBlock(int type, List<int> data, {required bool last}) => [
  (last ? 0x80 : 0) | type,
  (data.length >> 16) & 0xFF,
  (data.length >> 8) & 0xFF,
  data.length & 0xFF,
  ...data,
];

List<int> _vorbisComment(List<String> entries) {
  final vendor = utf8.encode('fqapp-test');
  final out = <int>[
    ..._le32(vendor.length),
    ...vendor,
    ..._le32(entries.length),
  ];
  for (final entry in entries) {
    final bytes = utf8.encode(entry);
    out
      ..addAll(_le32(bytes.length))
      ..addAll(bytes);
  }
  return out;
}

List<int> _flacPicture({
  required String mime,
  required List<int> image,
  int pictureType = 3,
}) {
  final mimeBytes = latin1.encode(mime);
  return [
    ..._be32(pictureType),
    ..._be32(mimeBytes.length),
    ...mimeBytes,
    ..._be32(0), // empty description
    ..._be32(64),
    ..._be32(64),
    ..._be32(24),
    ..._be32(0),
    ..._be32(image.length),
    ...image,
  ];
}

List<int> _flacWithTags({
  required List<String> comments,
  required List<int> picture,
}) => [
  0x66,
  0x4C,
  0x61,
  0x43, // "fLaC"
  ..._flacBlock(4, _vorbisComment(comments), last: false),
  ..._flacBlock(6, picture, last: true),
];

final List<int> _jpegCover = <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  ...List.generate(60, (i) => i + 1),
];
final List<int> _pngCover = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  ...List.generate(48, (i) => i + 7),
];

void main() {
  late Directory temp;
  late Directory sources;
  late MusicLibraryStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-music-store-');
    Hive.init(temp.path);
    sources = Directory(p.join(temp.path, 'sources'))
      ..createSync(recursive: true);
    store = MusicLibraryStore(hive: Hive, directoryResolver: () async => temp);
    await store.warmUp();
  });

  tearDown(() async {
    await Hive.close();
    try {
      await Hive.deleteBoxFromDisk('music_library_v1');
    } catch (_) {}
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  MusicImportSource source(
    String name, [
    List<int> bytes = const [1, 2, 3, 4],
  ]) {
    final file = File(p.join(sources.path, name));
    file.writeAsBytesSync(bytes);
    return MusicImportSource(path: file.path, name: name);
  }

  Future<MusicTrack> importOne(
    String name, [
    List<int> bytes = const [1, 2, 3, 4],
  ]) async {
    final result = await store.importSources([source(name, bytes)]);
    expect(result.imported, 1);
    expect(result.skipped, 0);
    return store.tracks().firstWhere((track) => track.sourceName == name);
  }

  List<File> musicFiles() {
    final dir = Directory(p.join(temp.path, 'music'));
    if (!dir.existsSync()) return const <File>[];
    return dir.listSync().whereType<File>().toList();
  }

  List<File> lyricsFiles() {
    final dir = Directory(p.join(temp.path, 'music'));
    if (!dir.existsSync()) return const <File>[];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.lrc'))
        .toList();
  }

  test('importSources copies the file and records the track', () async {
    final payload = List<int>.generate(64, (i) => i);
    final src = source('01 - 晴天.mp3', payload);
    final progress = <(int, int)>[];
    final before = DateTime.now().millisecondsSinceEpoch;
    final result = await store.importSources([
      src,
    ], onProgress: (done, total) => progress.add((done, total)));
    final after = DateTime.now().millisecondsSinceEpoch;

    expect(result.imported, 1);
    expect(result.skipped, 0);
    expect(progress, [(1, 1)]);
    expect(store.changes.value, 1);
    expect(store.isReady, isTrue);

    final track = store.tracks().single;
    expect(track.id, startsWith('music_'));
    expect(track.title, '晴天');
    expect(track.artist, '');
    expect(track.album, '');
    expect(track.subtitle, '');
    expect(track.sourceName, '01 - 晴天.mp3');
    expect(track.sizeBytes, payload.length);
    expect(track.addedAt, inInclusiveRange(before, after));
    expect(track.durationMs, 0);
    expect(track.coverPath, '');
    expect(p.isWithin(p.join(temp.path, 'music'), track.filePath), isTrue);
    expect(p.basename(track.filePath), '${track.id}.mp3');

    final copied = File(track.filePath);
    expect(copied.existsSync(), isTrue);
    expect(copied.readAsBytesSync(), payload);
    expect(File(src.path).existsSync(), isTrue);

    final stored = store.trackById(track.id);
    expect(stored, isNotNull);
    expect(stored!.toMap(), track.toMap());

    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    final raw = box.get('track:${track.id}');
    expect(raw, isA<Map>());
    expect((raw as Map).cast<String, dynamic>(), {
      'id': track.id,
      'title': '晴天',
      'artist': '',
      'album': '',
      'filePath': track.filePath,
      'sourceName': '01 - 晴天.mp3',
      'sizeBytes': payload.length,
      'addedAt': track.addedAt,
      'durationMs': 0,
      'coverPath': '',
      'lyricsPath': '',
    });
  });

  test('importSources with no sources imports nothing', () async {
    final progress = <(int, int)>[];
    final result = await store.importSources(
      const [],
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(result.imported, 0);
    expect(result.skipped, 0);
    expect(progress, isEmpty);
    expect(store.changes.value, 0);
    expect(store.tracks(), isEmpty);
    // Existing behavior: even an empty batch resolves and creates the dir.
    expect(Directory(p.join(temp.path, 'music')).existsSync(), isTrue);
  });

  test('importSources skips duplicates by source name and byte size', () async {
    final first = await store.importSources([
      source('same.mp3', [1, 2, 3, 4]),
    ]);
    expect((first.imported, first.skipped), (1, 0));
    expect(store.tracks(), hasLength(1));
    expect(musicFiles(), hasLength(1));
    expect(store.changes.value, 1);

    final againProgress = <(int, int)>[];
    final again = await store.importSources([
      source('same.mp3', [9, 9, 9, 9]),
    ], onProgress: (done, total) => againProgress.add((done, total)));
    expect((again.imported, again.skipped), (0, 1));
    expect(againProgress, [(1, 1)]);
    expect(store.tracks(), hasLength(1));
    expect(musicFiles(), hasLength(1));
    // A skipped-only batch does not bump changes.
    expect(store.changes.value, 1);

    // Same name with a different size is a new track.
    final differentSize = await store.importSources([
      source('same.mp3', [1, 2, 3, 4, 5]),
    ]);
    expect((differentSize.imported, differentSize.skipped), (1, 0));
    expect(store.tracks(), hasLength(2));
    expect(musicFiles(), hasLength(2));
    expect(store.changes.value, 2);

    // Different name with the same size is a new track too.
    final differentName = await store.importSources([
      source('other.mp3', [1, 2, 3, 4, 5]),
    ]);
    expect((differentName.imported, differentName.skipped), (1, 0));
    expect(store.tracks(), hasLength(3));
    expect(musicFiles(), hasLength(3));
    expect(store.changes.value, 3);

    final sameTracks = store
        .tracks()
        .where((track) => track.sourceName == 'same.mp3')
        .map((track) => track.sizeBytes)
        .toSet();
    expect(sameTracks, {4, 5});
    final other = store.tracks().singleWhere(
      (track) => track.sourceName == 'other.mp3',
    );
    expect(other.sizeBytes, 5);
  });

  test('importSources skips missing files and batch duplicates', () async {
    final missingProgress = <(int, int)>[];
    final missing = MusicImportSource(
      path: p.join(sources.path, 'ghost.mp3'),
      name: 'ghost.mp3',
    );
    final missingResult = await store.importSources([
      missing,
    ], onProgress: (done, total) => missingProgress.add((done, total)));
    expect((missingResult.imported, missingResult.skipped), (0, 1));
    expect(missingProgress, [(1, 1)]);
    expect(store.changes.value, 0);
    expect(store.tracks(), isEmpty);

    final first = source('dup.mp3', [1, 2, 3, 4]);
    final secondPath = p.join(sources.path, 'dup_copy.mp3');
    File(secondPath).writeAsBytesSync([5, 6, 7, 8]);
    final batchProgress = <(int, int)>[];
    final batch = await store.importSources([
      first,
      MusicImportSource(path: secondPath, name: 'dup.mp3'),
    ], onProgress: (done, total) => batchProgress.add((done, total)));
    expect((batch.imported, batch.skipped), (1, 1));
    expect(batchProgress, [(1, 2), (2, 2)]);
    expect(store.changes.value, 1);
    expect(store.tracks(), hasLength(1));
    expect(store.tracks().single.sourceName, 'dup.mp3');
    expect(store.tracks().single.sizeBytes, 4);
    expect(musicFiles(), hasLength(1));
  });

  test('importSources derives titles from source names', () async {
    final cases = <String, String>{
      '01 - 晴天.mp3': '晴天',
      '02.歌名.mp3': '歌名',
      '03_my_song.mp3': 'my song',
      '12 空格分隔.mp3': '空格分隔',
      // 2024 is 4 digits: \d{1,3} does not match, so nothing is stripped.
      '2024-01-01 演出.mp3': '2024-01-01 演出',
      '100 - 三数.mp3': '三数',
      // Pure digits have no separator after the digits, so they stay.
      '123.mp3': '123',
      // The whole base is stripped; existing rule falls back to base.
      '05-.mp3': '05-',
      // The old no-extension cases still exercise base stripping after the
      // format whitelist started rejecting extensionless files.
      '晴天.mp3': '晴天',
      '01 - 无扩展名.mp3': '无扩展名',
      // Only the last extension is removed; inner dots remain.
      '01 - 晴天.live.mp3': '晴天.live',
      'song.flac.mp3': 'song.flac',
      // Uppercase extension is stored lowercased in the target file.
      '04 - 大写.MP3': '大写',
    };
    final names = cases.keys.toList();
    final items = [
      for (var i = 0; i < names.length; i++)
        source(names[i], List<int>.filled(16, i + 1)),
    ];
    final result = await store.importSources(items);

    expect((result.imported, result.skipped), (items.length, 0));
    expect(result.failures, isEmpty);
    expect(store.changes.value, 1);
    final byName = {
      for (final track in store.tracks()) track.sourceName: track.title,
    };
    for (final entry in cases.entries) {
      expect(byName[entry.key], entry.value, reason: entry.key);
    }

    final yesterday = store.tracks().singleWhere(
      (track) => track.sourceName == '晴天.mp3',
    );
    expect(p.basename(yesterday.filePath), '${yesterday.id}.mp3');
    expect(File(yesterday.filePath).existsSync(), isTrue);

    final upper = store.tracks().singleWhere(
      (track) => track.sourceName == '04 - 大写.MP3',
    );
    expect(p.basename(upper.filePath), '${upper.id}.mp3');
    expect(File(upper.filePath).existsSync(), isTrue);
  });

  test('remove deletes the record and file and tolerates repetition', () async {
    final track = await importOne('01 - 晴天.mp3', [1, 2, 3, 4]);
    expect(store.changes.value, 1);
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    expect(box.get('track:${track.id}'), isNotNull);
    expect(File(track.filePath).existsSync(), isTrue);

    await store.remove(track);
    expect(store.tracks(), isEmpty);
    expect(store.trackById(track.id), isNull);
    expect(box.get('track:${track.id}'), isNull);
    expect(File(track.filePath).existsSync(), isFalse);
    expect(store.changes.value, 2);

    // Removing again neither throws nor finds anything; changes still bumps.
    await store.remove(track);
    expect(store.tracks(), isEmpty);
    expect(store.changes.value, 3);

    // A file deleted manually beforehand is tolerated too.
    final second = await importOne('02 - 下一首.mp3', [5, 6, 7, 8]);
    expect(store.changes.value, 4);
    await File(second.filePath).delete();
    expect(File(second.filePath).existsSync(), isFalse);
    await store.remove(second);
    expect(store.trackById(second.id), isNull);
    expect(store.tracks(), isEmpty);
    expect(store.changes.value, 5);
  });

  test(
    'updateDuration persists positive values and ignores invalid ones',
    () async {
      final track = await importOne('01 - 晴天.mp3', [1, 2, 3, 4]);
      expect(track.durationMs, 0);
      expect(store.changes.value, 1);

      await store.updateDuration(track.id, 123456);
      expect(store.trackById(track.id)!.durationMs, 123456);
      expect(store.tracks().single.durationMs, 123456);
      expect(store.changes.value, 2);

      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final raw = box.get('track:${track.id}') as Map;
      expect(raw['durationMs'], 123456);
      expect(raw['title'], '晴天');
      expect(raw['sizeBytes'], 4);

      // Same value: no write, no extra changes bump.
      await store.updateDuration(track.id, 123456);
      expect(store.changes.value, 2);
      // Non-positive durations and unknown ids are ignored.
      await store.updateDuration(track.id, 0);
      await store.updateDuration(track.id, -100);
      await store.updateDuration('music_missing', 999);
      expect(store.trackById(track.id)!.durationMs, 123456);
      expect(store.trackById('music_missing'), isNull);
      expect(store.changes.value, 2);

      // Close the box and read the value back with a fresh store instance.
      await Hive.close();
      final reopened = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await reopened.warmUp();
      expect(reopened.trackById(track.id)!.durationMs, 123456);
      expect(reopened.tracks().single.durationMs, 123456);
    },
  );

  test(
    'playbackState is null initially and round-trips via state:playback',
    () async {
      expect(await store.playbackState(), isNull);
      expect(store.changes.value, 0);

      const state = MusicPlaybackState(
        queueIds: ['music_1', 'music_2'],
        index: 1,
        positionMs: 5000,
      );
      await store.savePlaybackState(state);

      final restored = await store.playbackState();
      expect(restored, isNotNull);
      expect(restored!.queueIds, ['music_1', 'music_2']);
      expect(restored.index, 1);
      expect(restored.positionMs, 5000);
      // Saving playback state does not bump changes (existing behavior).
      expect(store.changes.value, 0);

      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final raw = box.get('state:playback');
      expect(raw, isA<Map>());
      final map = raw as Map;
      expect(map.keys.toSet(), {'queueIds', 'index', 'positionMs'});
      expect(map['queueIds'], ['music_1', 'music_2']);
      expect(map['index'], 1);
      expect(map['positionMs'], 5000);
      // The state key is not exposed as a track.
      expect(store.tracks(), isEmpty);

      // Survives a close + fresh store warmUp.
      await Hive.close();
      final reopened = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await reopened.warmUp();
      final reloaded = await reopened.playbackState();
      expect(reloaded, isNotNull);
      expect(reloaded!.queueIds, ['music_1', 'music_2']);
      expect(reloaded.index, 1);
      expect(reloaded.positionMs, 5000);
    },
  );

  test('playbackState tolerates a malformed stored value', () async {
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await box.put('state:playback', 'corrupt');
    expect(await store.playbackState(), isNull);

    await box.put('state:playback', {
      'queueIds': ['a', 2],
    });
    final state = await store.playbackState();
    expect(state, isNotNull);
    expect(state!.queueIds, ['a', '2']);
    expect(state.index, 0);
    expect(state.positionMs, 0);
  });

  test('tracks skips malformed records and fromMap applies defaults', () async {
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await box.putAll({
      'track:bad_string': 'not a map',
      'track:bad_list': [1, 2, 3],
      'track:bad_no_id': {'filePath': '/music/x.mp3', 'title': 'x'},
      'track:bad_empty_id': {'id': '', 'filePath': '/music/x.mp3'},
      'track:bad_no_path': {'id': 'bad3', 'title': 'x'},
      'track:bad_empty_path': {'id': 'bad4', 'filePath': ''},
      'track:ok1': {'id': 'ok1', 'filePath': '/music/Artist - Song.mp3'},
      'track:ok2': {
        'id': 'ok2',
        'title': 'Z歌',
        'artist': '歌手',
        'album': '专辑',
        'filePath': '/music/z.mp3',
        'sourceName': 'z.mp3',
        'sizeBytes': 2048,
        'addedAt': 200,
        'durationMs': 180000,
      },
      'track:ok3': {
        'id': 'ok3',
        'title': 'A歌',
        'filePath': '/music/a.mp3',
        'addedAt': 200,
      },
      'other:entry': {'id': 'x', 'filePath': '/x.mp3'},
      'track': {'id': 'x', 'filePath': '/x.mp3'},
    });

    // Sorted by addedAt, then title; malformed entries are skipped.
    final tracks = store.tracks();
    expect(tracks.map((track) => track.id).toList(), ['ok1', 'ok3', 'ok2']);

    final fallback = tracks.first;
    expect(fallback.title, 'Artist - Song');
    expect(fallback.artist, '');
    expect(fallback.album, '');
    expect(fallback.subtitle, '');
    expect(fallback.sourceName, 'Artist - Song.mp3');
    expect(fallback.filePath, '/music/Artist - Song.mp3');
    expect(fallback.sizeBytes, 0);
    expect(fallback.addedAt, 0);
    expect(fallback.durationMs, 0);
    expect(fallback.coverPath, '');

    final full = store.trackById('ok2')!;
    expect(full.title, 'Z歌');
    expect(full.artist, '歌手');
    expect(full.album, '专辑');
    expect(full.subtitle, '歌手 · 专辑');
    expect(full.sizeBytes, 2048);
    expect(full.addedAt, 200);
    expect(full.durationMs, 180000);
    expect(full.coverPath, '');

    expect(store.trackById('bad_no_id'), isNull);
    expect(store.trackById('bad_no_path'), isNull);
    expect(store.trackById('bad_string'), isNull);
    expect(store.trackById('missing'), isNull);

    expect(MusicTrack.fromMap(null), isNull);
    expect(MusicTrack.fromMap('nope'), isNull);
    expect(MusicTrack.fromMap([1, 2]), isNull);
    expect(MusicTrack.fromMap({'filePath': '/a.mp3'}), isNull);
    expect(MusicTrack.fromMap({'id': 'a'}), isNull);
    expect(MusicTrack.fromMap({'id': '', 'filePath': '/a.mp3'}), isNull);
    expect(MusicTrack.fromMap({'id': 'a', 'filePath': ''}), isNull);

    final parsed = MusicTrack.fromMap({
      'id': 42,
      'filePath': '/music/Track Name.flac',
      'sizeBytes': 12,
      'addedAt': 1700000000000,
      'durationMs': 61000,
    })!;
    expect(parsed.id, '42');
    expect(parsed.title, 'Track Name');
    expect(parsed.artist, '');
    expect(parsed.album, '');
    expect(parsed.sourceName, 'Track Name.flac');
    expect(parsed.sizeBytes, 12);
    expect(parsed.addedAt, 1700000000000);
    expect(parsed.durationMs, 61000);
  });

  test(
    'an unwarmed store is not ready and importSources warms up lazily',
    () async {
      var directoryCalls = 0;
      final lazy = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async {
          directoryCalls++;
          return temp;
        },
      );
      expect(MusicLibraryStore.instance, isA<MusicLibraryStore>());
      expect(lazy.isReady, isFalse);
      expect(lazy.tracks(), isEmpty);
      expect(lazy.trackById('music_any'), isNull);
      expect(directoryCalls, 0);

      final first = await lazy.importSources([
        source('01 - 晴天.mp3', [1, 2, 3, 4]),
      ]);
      expect((first.imported, first.skipped), (1, 0));
      expect(lazy.isReady, isTrue);
      expect(lazy.tracks(), hasLength(1));
      expect(directoryCalls, 1);

      final second = await lazy.importSources([
        source('02 - 下一首.mp3', [5, 6, 7, 8]),
      ]);
      expect((second.imported, second.skipped), (1, 0));
      expect(lazy.tracks(), hasLength(2));
      // _directoryFuture caches the resolved directory.
      expect(directoryCalls, 1);
    },
  );

  test('warmUp failure degrades gracefully and can be retried', () async {
    final hive = _FlakyHive();
    final flaky = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await flaky.warmUp();
    expect(hive.openAttempts, 1);
    expect(flaky.isReady, isFalse);
    expect(flaky.tracks(), isEmpty);

    // importSources retries warmUp and succeeds on the second attempt.
    final result = await flaky.importSources([
      source('01 - 晴天.mp3', [1, 2, 3, 4]),
    ]);
    expect(hive.openAttempts, 2);
    expect((result.imported, result.skipped), (1, 0));
    expect(flaky.isReady, isTrue);
    expect(flaky.tracks().single.title, '晴天');
  });

  test('importSources reads ID3v2.3 tags and saves the cover art', () async {
    final bytes = _mp3WithId3v23([
      _textFrame('TIT2', '夜曲'),
      _textFrame('TPE1', '周杰伦'),
      _textFrame('TALB', '十一月的萧邦'),
      _apicFrame('image/jpeg', _jpegCover),
    ]);
    final track = await importOne('01 - 原始文件名.mp3', bytes);

    expect(track.title, '夜曲');
    expect(track.artist, '周杰伦');
    expect(track.album, '十一月的萧邦');
    expect(track.subtitle, '周杰伦 · 十一月的萧邦');
    expect(store.changes.value, 1);
    expect(File(track.filePath).readAsBytesSync(), bytes);

    final coversDir = p.join(temp.path, 'music', 'covers');
    expect(track.coverPath, isNotEmpty);
    expect(p.isAbsolute(track.coverPath), isTrue);
    expect(p.isWithin(coversDir, track.coverPath), isTrue);
    expect(p.basename(track.coverPath), '${track.id}.jpg');
    final coverFile = File(track.coverPath);
    expect(coverFile.existsSync(), isTrue);
    expect(coverFile.readAsBytesSync(), _jpegCover);

    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    final raw = box.get('track:${track.id}') as Map;
    expect(raw['coverPath'], track.coverPath);

    // copyWith keeps coverPath and updateDuration does not drop it.
    expect(track.copyWith().coverPath, track.coverPath);
    expect(track.copyWith(durationMs: 12345).coverPath, track.coverPath);
    expect(track.copyWith(coverPath: '/other.jpg').coverPath, '/other.jpg');
    await store.updateDuration(track.id, 200000);
    final updated = store.trackById(track.id)!;
    expect(updated.durationMs, 200000);
    expect(updated.coverPath, track.coverPath);

    // Survives reopening the box with a fresh store.
    await Hive.close();
    final reopened = MusicLibraryStore(
      hive: Hive,
      directoryResolver: () async => temp,
    );
    await reopened.warmUp();
    expect(reopened.trackById(track.id)!.coverPath, track.coverPath);
  });

  test('cover extension follows MIME first and magic bytes second', () async {
    final png = await importOne(
      '01 - png.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', 'PNG 封面'),
        _apicFrame('image/png', _pngCover),
      ]),
    );
    expect(p.basename(png.coverPath), '${png.id}.png');
    expect(File(png.coverPath).readAsBytesSync(), _pngCover);

    // An unfamiliar MIME with JPEG magic bytes still gets .jpg.
    final sniffed = await importOne(
      '02 - sniffed.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', '魔数嗅探'),
        _apicFrame('application/octet-stream', _jpegCover),
      ]),
    );
    expect(p.basename(sniffed.coverPath), '${sniffed.id}.jpg');
    expect(File(sniffed.coverPath).readAsBytesSync(), _jpegCover);

    // Empty MIME: parser sniffs jpeg, store gets .jpg too.
    final emptyMime = await importOne(
      '03 - empty-mime.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', '空 MIME'),
        _apicFrame('', _jpegCover),
      ]),
    );
    expect(p.basename(emptyMime.coverPath), '${emptyMime.id}.jpg');

    // Unknown MIME and non-image bytes fall back to .bin.
    final binBytes = <int>[1, 2, 3, 4, 5, 6, 7, 8];
    final bin = await importOne(
      '04 - bin.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', '未知封面'),
        _apicFrame('application/octet-stream', binBytes),
      ]),
    );
    expect(p.basename(bin.coverPath), '${bin.id}.bin');
    expect(File(bin.coverPath).readAsBytesSync(), binBytes);
  });

  test(
    'importSources falls back to the file name when tags are absent',
    () async {
      final track = await importOne('03 - 无标签.mp3', [
        0xFF,
        0xFB,
        0x90,
        0x00,
        1,
        2,
        3,
        4,
      ]);
      expect(track.title, '无标签');
      expect(track.artist, '');
      expect(track.album, '');
      expect(track.subtitle, '');
      expect(track.coverPath, '');
      expect(
        Directory(p.join(temp.path, 'music', 'covers')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'blank tag fields fall back to file name and empty artist/album',
    () async {
      final blankTitle = await importOne(
        '05 - 回退标题.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '   '),
          _textFrame('TPE1', '  '),
          _textFrame('TALB', '  十一月的萧邦  '),
        ]),
      );
      expect(blankTitle.title, '回退标题');
      expect(blankTitle.artist, '');
      expect(blankTitle.album, '十一月的萧邦');
      expect(blankTitle.subtitle, '十一月的萧邦');
      expect(blankTitle.coverPath, '');

      final artistOnly = await importOne(
        '06 - 只有歌手.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '\t'),
          _textFrame('TPE1', '  周杰伦 '),
          _textFrame('TALB', ' '),
        ]),
      );
      expect(artistOnly.title, '只有歌手');
      expect(artistOnly.artist, '周杰伦');
      expect(artistOnly.album, '');
      expect(artistOnly.subtitle, '周杰伦');
    },
  );

  test('importSources reads FLAC Vorbis comments and PICTURE blocks', () async {
    final bytes = _flacWithTags(
      comments: ['TITLE=FLAC 标题', 'ARTIST=FLAC 歌手', 'ALBUM=FLAC 专辑'],
      picture: _flacPicture(mime: 'image/png', image: _pngCover),
    );
    final track = await importOne('flac-song.flac', bytes);

    expect(track.title, 'FLAC 标题');
    expect(track.artist, 'FLAC 歌手');
    expect(track.album, 'FLAC 专辑');
    expect(track.subtitle, 'FLAC 歌手 · FLAC 专辑');
    expect(p.basename(track.coverPath), '${track.id}.png');
    expect(
      p.isWithin(p.join(temp.path, 'music', 'covers'), track.coverPath),
      isTrue,
    );
    expect(File(track.coverPath).readAsBytesSync(), _pngCover);
    expect(File(track.filePath).readAsBytesSync(), bytes);
  });

  test(
    'oversized embedded covers are skipped without failing import',
    () async {
      final huge = List<int>.filled(5 * 1024 * 1024 + 1, 0x41);
      final bytes = _mp3WithId3v23([
        _textFrame('TIT2', '超大封面'),
        _apicFrame('image/jpeg', huge),
      ]);
      final track = await importOne('huge.mp3', bytes);

      expect(track.title, '超大封面');
      expect(track.coverPath, '');
      expect(File(track.filePath).existsSync(), isTrue);
      expect(
        Directory(p.join(temp.path, 'music', 'covers')).existsSync(),
        isFalse,
      );
    },
  );

  test('cover write failure logs and leaves coverPath empty', () async {
    final musicDir = Directory(p.join(temp.path, 'music'))
      ..createSync(recursive: true);
    // A regular file at the covers path makes directory creation fail.
    File(p.join(musicDir.path, 'covers')).writeAsStringSync('blocker');

    final result = await store.importSources([
      source(
        '01 - 写封面失败.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '写封面失败'),
          _textFrame('TPE1', '歌手'),
          _apicFrame('image/jpeg', _jpegCover),
        ]),
      ),
    ]);
    expect((result.imported, result.skipped), (1, 0));
    expect(store.changes.value, 1);
    final track = store.tracks().single;
    expect(track.title, '写封面失败');
    expect(track.artist, '歌手');
    expect(track.coverPath, '');
    expect(File(track.filePath).existsSync(), isTrue);
  });

  test(
    'corrupt or truncated files still import with fallback metadata',
    () async {
      final randomBytes = List<int>.generate(300, (i) => (i * 37 + 11) % 256);
      final truncatedId3 = <int>[
        0x49,
        0x44,
        0x33,
        3,
        0,
        0,
        ..._synchsafe(200),
        ...List<int>.filled(8, 0),
        0xFF,
        0xFB,
        0x90,
        0x00,
      ];
      final result = await store.importSources([
        source('07 - 随机字节.mp3', randomBytes),
        source('08 - 截断标签.mp3', truncatedId3),
      ]);
      expect((result.imported, result.skipped), (2, 0));
      expect(store.changes.value, 1);
      final byName = {
        for (final track in store.tracks()) track.sourceName: track,
      };

      final randomTrack = byName['07 - 随机字节.mp3']!;
      expect(randomTrack.title, '随机字节');
      expect(randomTrack.artist, '');
      expect(randomTrack.album, '');
      expect(randomTrack.subtitle, '');
      expect(randomTrack.coverPath, '');

      final truncatedTrack = byName['08 - 截断标签.mp3']!;
      expect(truncatedTrack.title, '截断标签');
      expect(truncatedTrack.artist, '');
      expect(truncatedTrack.album, '');
      expect(truncatedTrack.coverPath, '');
    },
  );

  test('remove deletes the stored cover alongside the track', () async {
    final tagged = await importOne(
      '01 - 有封面.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', '有封面'),
        _apicFrame('image/jpeg', _jpegCover),
      ]),
    );
    expect(tagged.coverPath, isNotEmpty);
    expect(File(tagged.coverPath).existsSync(), isTrue);
    expect(File(tagged.filePath).existsSync(), isTrue);

    await store.remove(tagged);
    expect(store.tracks(), isEmpty);
    expect(store.trackById(tagged.id), isNull);
    expect(File(tagged.filePath).existsSync(), isFalse);
    expect(File(tagged.coverPath).existsSync(), isFalse);
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    expect(box.get('track:${tagged.id}'), isNull);

    // A cover deleted manually beforehand is tolerated.
    final second = await importOne(
      '02 - 封面已删除.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', '封面已删除'),
        _apicFrame('image/jpeg', _jpegCover),
      ]),
    );
    await File(second.coverPath).delete();
    await store.remove(second);
    expect(store.trackById(second.id), isNull);
    expect(File(second.filePath).existsSync(), isFalse);

    // A track without cover removes normally.
    final plain = await importOne('03 - 无封面.mp3', [1, 2, 3, 4]);
    expect(plain.coverPath, '');
    await store.remove(plain);
    expect(store.tracks(), isEmpty);
  });

  test(
    'remove refuses to delete cover paths outside the covers directory',
    () async {
      final musicDir = Directory(p.join(temp.path, 'music'))
        ..createSync(recursive: true);
      final outside = File(p.join(temp.path, 'outside.jpg'))
        ..writeAsStringSync('keep me');
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:evil', {
        'id': 'evil',
        'title': 'evil',
        'artist': '',
        'album': '',
        'filePath': p.join(musicDir.path, 'evil.mp3'),
        'sourceName': 'evil.mp3',
        'sizeBytes': 1,
        'addedAt': 1,
        'durationMs': 0,
        'coverPath': outside.path,
      });
      final evil = store.trackById('evil')!;
      expect(evil.coverPath, outside.path);
      await store.remove(evil);
      expect(store.trackById('evil'), isNull);
      expect(outside.existsSync(), isTrue);
      expect(outside.readAsStringSync(), 'keep me');

      // A sibling directory that merely shares the "covers" prefix is outside.
      final siblingDir = Directory(p.join(musicDir.path, 'covers_extra'))
        ..createSync(recursive: true);
      final siblingFile = File(p.join(siblingDir.path, 'keep.jpg'))
        ..writeAsStringSync('keep');
      await box.put('track:evil2', {
        'id': 'evil2',
        'filePath': p.join(musicDir.path, 'evil2.mp3'),
        'coverPath': siblingFile.path,
      });
      await store.remove(store.trackById('evil2')!);
      expect(siblingFile.existsSync(), isTrue);
    },
  );

  test(
    'legacy records without coverPath read back with an empty string',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:legacy', {
        'id': 'legacy',
        'title': '老歌',
        'artist': '老歌手',
        'album': '老专辑',
        'filePath': p.join(temp.path, 'music', 'legacy.mp3'),
        'sourceName': 'legacy.mp3',
        'sizeBytes': 10,
        'addedAt': 5,
        'durationMs': 0,
      });
      final fromStore = store.trackById('legacy')!;
      expect(fromStore.coverPath, '');
      expect(fromStore.subtitle, '老歌手 · 老专辑');
      expect(store.tracks().single.coverPath, '');

      final parsed = MusicTrack.fromMap({
        'id': 'legacy2',
        'filePath': '/music/x.mp3',
        'coverPath': null,
      })!;
      expect(parsed.coverPath, '');

      final withCover = MusicTrack.fromMap({
        'id': 'with_cover',
        'filePath': '/music/c.mp3',
        'coverPath': '/music/covers/c.jpg',
      })!;
      expect(withCover.coverPath, '/music/covers/c.jpg');
    },
  );

  test(
    'importSources cleans up copied audio and cover when box.put fails',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();

      final old = await failing.importSources([
        source('01 - 旧歌.mp3', [1, 2, 3, 4]),
      ]);
      expect((old.imported, old.skipped), (1, 0));
      final oldTrack = failing.tracks().single;
      expect(File(oldTrack.filePath).existsSync(), isTrue);
      expect(failing.changes.value, 1);

      hive.failPut = true;
      final progress = <(int, int)>[];
      final result = await failing.importSources([
        source(
          '02 - 新歌.mp3',
          _mp3WithId3v23([
            _textFrame('TIT2', '新歌'),
            _apicFrame('image/jpeg', _jpegCover),
          ]),
        ),
      ], onProgress: (done, total) => progress.add((done, total)));

      expect((result.imported, result.skipped), (0, 1));
      expect(progress, [(1, 1)]);
      expect(failing.changes.value, 1);
      expect(failing.tracks().map((t) => t.id), [oldTrack.id]);
      expect(failing.trackById(oldTrack.id), isNotNull, reason: '旧记录保持完好');
      expect(File(oldTrack.filePath).existsSync(), isTrue);
      // 本次失败导入的音频与封面都被清理，没有孤儿文件。
      expect(musicFiles().map((f) => p.basename(f.path)), [
        p.basename(oldTrack.filePath),
      ]);
      final coversDir = Directory(p.join(temp.path, 'music', 'covers'));
      final coverFiles = coversDir.existsSync()
          ? coversDir.listSync().whereType<File>().toList()
          : const <File>[];
      expect(coverFiles, isEmpty);
    },
  );

  test(
    'remove throws StateError and keeps files when the box is unavailable',
    () async {
      final musicDir = Directory(p.join(temp.path, 'music'))
        ..createSync(recursive: true);
      final audio = File(p.join(musicDir.path, 'orphan.mp3'))
        ..writeAsBytesSync([1, 2, 3]);
      final broken = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      await broken.warmUp();
      expect(broken.isReady, isFalse);

      final track = MusicTrack(
        id: 'orphan',
        title: 'orphan',
        artist: '',
        album: '',
        filePath: audio.path,
        sourceName: 'orphan.mp3',
        sizeBytes: 3,
        addedAt: 1,
      );
      await expectLater(broken.remove(track), throwsA(isA<StateError>()));
      expect(audio.existsSync(), isTrue);
      expect(broken.changes.value, 0);

      // Once the box is available again the same remove succeeds.
      final ok = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await ok.warmUp();
      await ok.remove(track);
      expect(audio.existsSync(), isFalse);
      expect(ok.changes.value, 1);
    },
  );

  test(
    'remove refuses to delete audio paths outside the music directory',
    () async {
      final musicDir = Directory(p.join(temp.path, 'music'))
        ..createSync(recursive: true);
      final outside = File(p.join(temp.path, 'outside.mp3'))
        ..writeAsBytesSync([1, 2, 3, 4]);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:escape', {
        'id': 'escape',
        'title': 'escape',
        'filePath': outside.path,
        'sourceName': 'outside.mp3',
        'sizeBytes': 4,
        'addedAt': 1,
      });
      await box.put('track:relative', {
        'id': 'relative',
        'title': 'relative',
        'filePath': p.join('music', 'rel.mp3'),
        'sourceName': 'rel.mp3',
        'sizeBytes': 4,
        'addedAt': 2,
      });
      final escape = store.trackById('escape')!;
      expect(p.isWithin(musicDir.path, escape.filePath), isFalse);
      await store.remove(escape);
      expect(store.trackById('escape'), isNull);
      expect(outside.existsSync(), isTrue);
      expect(outside.readAsBytesSync(), [1, 2, 3, 4]);

      await store.remove(store.trackById('relative')!);
      expect(store.trackById('relative'), isNull);
    },
  );

  test(
    'remove keeps the record and rethrows when audio deletion fails',
    () async {
      var resolverCalls = 0;
      final local = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async {
          resolverCalls++;
          return temp;
        },
      );
      await local.warmUp();
      final result = await local.importSources([
        source('01 - 删不掉.mp3', [5, 6, 7, 8]),
      ]);
      expect((result.imported, result.skipped), (1, 0));
      final track = local.tracks().single;
      expect(local.changes.value, 1);
      expect(resolverCalls, 1);

      final lock = await _lockAudioFile(track.filePath);
      if (lock) {
        try {
          await expectLater(
            local.remove(track),
            throwsA(isA<FileSystemException>()),
          );
          expect(local.trackById(track.id), isNotNull);
          expect(File(track.filePath).existsSync(), isTrue);
          expect(local.changes.value, 1);
        } finally {
          await _unlockAudioFile(track.filePath);
        }
        // FileSystemException resets the cached directory future so the
        // next operation re-resolves (and can rebuild) the directory.
        await local.remove(track);
        expect(local.trackById(track.id), isNull);
        expect(File(track.filePath).existsSync(), isFalse);
        expect(local.changes.value, 2);
        expect(resolverCalls, 2);
      }
    },
    skip: !Platform.isWindows ? '仅 Windows 用只读属性模拟删除失败' : false,
  );

  test(
    '_musicDirectory does not cache a failed directory resolution',
    () async {
      var calls = 0;
      final flaky = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async {
          calls++;
          if (calls == 1) {
            throw const FileSystemException('support directory unavailable');
          }
          return temp;
        },
      );
      await flaky.warmUp();

      await expectLater(
        flaky.importSources([
          source('01 - 重试.mp3', [1, 2, 3, 4]),
        ]),
        throwsA(isA<FileSystemException>()),
      );
      expect(calls, 1);
      expect(flaky.tracks(), isEmpty);

      final result = await flaky.importSources([
        source('01 - 重试.mp3', [1, 2, 3, 4]),
      ]);
      expect(calls, 2);
      expect((result.imported, result.skipped), (1, 0));
      expect(flaky.tracks().single.title, '重试');
    },
  );

  test(
    'importSources rebuilds the music directory after it disappears',
    () async {
      var calls = 0;
      final local = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async {
          calls++;
          return temp;
        },
      );
      await local.warmUp();
      final first = await local.importSources([
        source('01 - 旧.mp3', [1, 2, 3, 4]),
      ]);
      expect((first.imported, first.skipped), (1, 0));
      expect(calls, 1);
      final musicDir = Directory(p.join(temp.path, 'music'));
      expect(musicDir.existsSync(), isTrue);

      // Simulate the private directory being deleted while the app runs.
      musicDir.deleteSync(recursive: true);
      expect(musicDir.existsSync(), isFalse);

      final progress = <(int, int)>[];
      final second = await local.importSources([
        source('02 - 重建中.mp3', [5, 6, 7, 8]),
        source('03 - 重建后.mp3', [9, 10, 11, 12]),
      ], onProgress: (done, total) => progress.add((done, total)));

      // The source copied into the stale directory fails and is skipped;
      // the directory is rebuilt so the following source imports normally.
      expect((second.imported, second.skipped), (1, 1));
      expect(second.failures.map((f) => (f.name, f.reason)).toList(), [
        ('02 - 重建中.mp3', 'read_failed'),
      ]);
      expect(progress, [(1, 2), (2, 2)]);
      expect(calls, 2);
      expect(musicDir.existsSync(), isTrue);
      expect(local.tracks().map((t) => t.sourceName).toSet(), {
        '01 - 旧.mp3',
        '03 - 重建后.mp3',
      });
      expect(musicFiles(), hasLength(1));
    },
  );

  test(
    'fromMap and playbackState tolerate non-numeric corrupt fields',
    () async {
      final parsed = MusicTrack.fromMap({
        'id': 'corrupt',
        'filePath': '/music/corr.mp3',
        'sizeBytes': '128',
        'addedAt': true,
        'durationMs': '300',
      })!;
      expect(parsed.sizeBytes, 0);
      expect(parsed.addedAt, 0);
      expect(parsed.durationMs, 0);

      final mixed = MusicTrack.fromMap({
        'id': 'mixed',
        'filePath': '/music/mixed.mp3',
        'sizeBytes': 12.9,
        'addedAt': double.infinity,
        'durationMs': double.nan,
      })!;
      expect(mixed.sizeBytes, 12);
      expect(mixed.addedAt, 0);
      expect(mixed.durationMs, 0);

      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.putAll({
        'track:corrupt': {
          'id': 'corrupt',
          'filePath': '/music/corr.mp3',
          'sizeBytes': '128',
          'addedAt': false,
          'durationMs': [],
        },
        'track:bad': 42,
      });
      final tracks = store.tracks();
      expect(tracks.map((t) => t.id), ['corrupt']);
      expect(tracks.single.sizeBytes, 0);
      expect(tracks.single.addedAt, 0);
      expect(tracks.single.durationMs, 0);

      for (final raw in [
        {'queueIds': 'not-a-list', 'index': '2', 'positionMs': true},
        {
          'queueIds': <Object?>[],
          'index': double.infinity,
          'positionMs': double.nan,
        },
      ]) {
        await box.put('state:playback', raw);
        final state = await store.playbackState();
        expect(state, isNotNull);
        expect(state!.queueIds, isEmpty);
        expect(state.index, 0);
        expect(state.positionMs, 0);
      }

      await box.put('state:playback', {
        'queueIds': ['a'],
        'index': 3.9,
        'positionMs': 1500,
      });
      final valid = await store.playbackState();
      expect(valid!.index, 3);
      expect(valid.positionMs, 1500);
    },
  );

  test('concurrent importSources calls are serialized', () async {
    final src = source('01 - 并发.mp3', [1, 2, 3, 4]);
    final results = await Future.wait([
      store.importSources([src]),
      store.importSources([src]),
      store.importSources([src]),
    ]);

    expect(
      results.fold<int>(0, (sum, r) => sum + r.imported),
      1,
      reason: '同一文件只导入一次',
    );
    expect(results.fold<int>(0, (sum, r) => sum + r.skipped), 2);
    expect(store.changes.value, 1);
    expect(store.tracks(), hasLength(1));
    expect(store.tracks().single.sourceName, '01 - 并发.mp3');
    expect(musicFiles(), hasLength(1));
  });

  test(
    'importSources rejects unsupported extensions without copying',
    () async {
      final ape = source('song.ape', [1, 2, 3]);
      final wma = source('voice.wma', [4, 5, 6]);
      final noExt = source('plain', [7, 8]);
      final aiff = source('track.aiff', [9, 10]);
      final ok = source('good.mp3', [11, 12]);
      final progress = <(int, int)>[];
      final result = await store.importSources([
        ape,
        wma,
        noExt,
        aiff,
        ok,
      ], onProgress: (done, total) => progress.add((done, total)));

      expect((result.imported, result.skipped), (1, 4));
      expect(progress, [(1, 5), (2, 5), (3, 5), (4, 5), (5, 5)]);
      expect(result.failures.map((f) => (f.name, f.reason)).toList(), [
        ('song.ape', 'unsupported'),
        ('voice.wma', 'unsupported'),
        ('plain', 'unsupported'),
        ('track.aiff', 'unsupported'),
      ]);
      expect(store.changes.value, 1);
      expect(store.tracks().single.sourceName, 'good.mp3');
      expect(musicFiles(), hasLength(1));
      expect(
        p.basename(musicFiles().single.path),
        '${store.tracks().single.id}.mp3',
      );
      // Rejected sources are never modified or deleted by the store.
      for (final rejected in [ape, wma, noExt, aiff]) {
        expect(File(rejected.path).existsSync(), isTrue, reason: rejected.name);
      }
      expect(File(ape.path).readAsBytesSync(), [1, 2, 3]);
    },
  );

  test(
    'importSources stores .oga sources with the canonical .ogg extension',
    () async {
      final result = await store.importSources([
        source('Voice.OGA', [1, 2, 3, 4]),
      ]);

      expect((result.imported, result.skipped), (1, 0));
      expect(result.failures, isEmpty);
      final track = store.tracks().single;
      expect(track.sourceName, 'Voice.OGA');
      expect(p.basename(track.filePath), '${track.id}.ogg');
      expect(File(track.filePath).readAsBytesSync(), [1, 2, 3, 4]);
    },
  );

  test(
    'importSources reports monotonic byte progress for large files',
    () async {
      const sizeBytes = 8 * 1024 * 1024 + 12345;
      final large = File(p.join(sources.path, 'large.flac'));
      final handle = await large.open(mode: FileMode.write);
      final block = List<int>.filled(64 * 1024, 7);
      var remaining = sizeBytes;
      while (remaining > 0) {
        final chunk = remaining < block.length ? remaining : block.length;
        await handle.writeFrom(block, 0, chunk);
        remaining -= chunk;
      }
      await handle.close();

      final events = <(String, int, int)>[];
      final progress = <(int, int)>[];
      final result = await store.importSources(
        [MusicImportSource(path: large.path, name: 'large.flac')],
        onProgress: (done, total) => progress.add((done, total)),
        onFileProgress: (name, copied, total) =>
            events.add((name, copied, total)),
      );

      expect((result.imported, result.skipped), (1, 0));
      expect(progress, [(1, 1)]);
      expect(events.length, greaterThanOrEqualTo(2));
      expect(events.every((e) => e.$1 == 'large.flac'), isTrue);
      for (var i = 1; i < events.length; i++) {
        expect(
          events[i].$2,
          greaterThanOrEqualTo(events[i - 1].$2),
          reason: 'copied bytes must be monotonic',
        );
        expect(events[i].$2, lessThanOrEqualTo(events[i].$3));
      }
      expect(events.last.$2, sizeBytes);
      expect(events.last.$3, sizeBytes);
      // Final event after completion carries copied == total.
      expect(events.last.$2, events.last.$3);

      final track = store.tracks().single;
      expect(track.sizeBytes, sizeBytes);
      expect(p.basename(track.filePath), '${track.id}.flac');
      expect(File(track.filePath).lengthSync(), sizeBytes);
      final copied = File(track.filePath).openRead();
      var totalRead = 0;
      await for (final chunk in copied) {
        totalRead += chunk.length;
      }
      expect(totalRead, sizeBytes);
    },
  );

  test(
    'importSources reports a final byte progress callback for small files',
    () async {
      final events = <(String, int, int)>[];
      final result = await store.importSources(
        [
          source('small.mp3', [1, 2, 3, 4]),
        ],
        onFileProgress: (name, copied, total) =>
            events.add((name, copied, total)),
      );

      expect((result.imported, result.skipped), (1, 0));
      expect(events, [('small.mp3', 4, 4)]);
    },
  );

  test(
    'importSources writes embedded USLT lyrics to music/lyrics/<id>.lrc',
    () async {
      const lyrics = '[ti:晴天]\n[00:01.00]故事的小黄花\n[00:05.50]从出生那年就飘着\n';
      final bytes = _mp3WithId3v23([
        _textFrame('TIT2', '晴天'),
        _textFrame('TPE1', '周杰伦'),
        _usltFrame(lyrics),
      ]);
      final track = await importOne('01 - 晴天.mp3', bytes);

      expect(track.title, '晴天');
      final lyricsDir = p.join(temp.path, 'music', 'lyrics');
      expect(track.lyricsPath, isNotEmpty);
      expect(p.isAbsolute(track.lyricsPath), isTrue);
      expect(p.isWithin(lyricsDir, track.lyricsPath), isTrue);
      expect(p.basename(track.lyricsPath), '${track.id}.lrc');

      final file = File(track.lyricsPath);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), lyrics);
      expect(file.readAsBytesSync(), utf8.encode(lyrics));

      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final raw = box.get('track:${track.id}') as Map;
      expect(raw['lyricsPath'], track.lyricsPath);
      expect(store.trackById(track.id)!.lyricsPath, track.lyricsPath);
      expect(store.tracks().single.lyricsPath, track.lyricsPath);
      expect(track.toMap()['lyricsPath'], track.lyricsPath);

      // Duration updates and copyWith preserve lyricsPath.
      expect(track.copyWith().lyricsPath, track.lyricsPath);
      expect(track.copyWith(durationMs: 12345).lyricsPath, track.lyricsPath);
      expect(track.copyWith(lyricsPath: '/other.lrc').lyricsPath, '/other.lrc');
      await store.updateDuration(track.id, 269000);
      final updated = store.trackById(track.id)!;
      expect(updated.durationMs, 269000);
      expect(updated.lyricsPath, track.lyricsPath);
    },
  );

  test('importSources accepts UTF-16 and Latin-1 USLT lyrics', () async {
    const utf16Lyrics = '[00:01.00]UTF16 歌词\n[00:03.00]第二行';
    final utf16 = await importOne(
      '01 - utf16.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', 'UTF16'),
        _usltFrame(utf16Lyrics, encoding: 1),
      ]),
    );
    expect(File(utf16.lyricsPath).readAsStringSync(), utf16Lyrics);

    const latinLyrics = '[00:01.00]latin lyrics';
    final latin = await importOne(
      '02 - latin.mp3',
      _mp3WithId3v23([
        _textFrame('TIT2', 'Latin'),
        _usltFrame(latinLyrics, encoding: 0),
      ]),
    );
    expect(File(latin.lyricsPath).readAsStringSync(), latinLyrics);
  });

  test('blank or missing USLT lyrics do not create a lyrics file', () async {
    final blank = await importOne(
      '01 - 空白歌词.mp3',
      _mp3WithId3v23([_textFrame('TIT2', '空白歌词'), _usltFrame('   \n\t ')]),
    );
    expect(blank.lyricsPath, '');

    final noLyrics = await importOne(
      '02 - 无歌词.mp3',
      _mp3WithId3v23([_textFrame('TIT2', '无歌词')]),
    );
    expect(noLyrics.lyricsPath, '');
    final lyricsDir = Directory(p.join(temp.path, 'music', 'lyrics'));
    expect(lyricsDir.existsSync(), isFalse);
    expect(lyricsFiles(), isEmpty);
  });

  test('lyrics write failure logs and leaves lyricsPath empty', () async {
    final musicDir = Directory(p.join(temp.path, 'music'))
      ..createSync(recursive: true);
    // A regular file at the lyrics directory path makes creation fail.
    File(p.join(musicDir.path, 'lyrics')).writeAsStringSync('blocker');

    final result = await store.importSources([
      source(
        '01 - 写歌词失败.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '写歌词失败'),
          _usltFrame('[00:01.00]歌词'),
        ]),
      ),
    ]);
    expect((result.imported, result.skipped), (1, 0));
    expect(result.failures, isEmpty);
    expect(store.changes.value, 1);
    final track = store.tracks().single;
    expect(track.title, '写歌词失败');
    expect(track.lyricsPath, '');
    expect(File(track.filePath).existsSync(), isTrue);
  });

  test(
    'remove deletes the stored lyrics alongside the track and cover',
    () async {
      final track = await importOne(
        '01 - 有歌词.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '有歌词'),
          _usltFrame('[00:01.00]有歌词'),
          _apicFrame('image/jpeg', _jpegCover),
        ]),
      );
      expect(track.lyricsPath, isNotEmpty);
      expect(track.coverPath, isNotEmpty);
      expect(File(track.lyricsPath).existsSync(), isTrue);

      await store.remove(track);
      expect(store.tracks(), isEmpty);
      expect(store.trackById(track.id), isNull);
      expect(File(track.filePath).existsSync(), isFalse);
      expect(File(track.coverPath).existsSync(), isFalse);
      expect(File(track.lyricsPath).existsSync(), isFalse);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(box.get('track:${track.id}'), isNull);

      // A lyrics file deleted manually beforehand is tolerated.
      final second = await importOne(
        '02 - 歌词已删除.mp3',
        _mp3WithId3v23([
          _textFrame('TIT2', '歌词已删除'),
          _usltFrame('[00:01.00]歌词'),
        ]),
      );
      await File(second.lyricsPath).delete();
      await store.remove(second);
      expect(store.trackById(second.id), isNull);
      expect(File(second.filePath).existsSync(), isFalse);
    },
  );

  test(
    'remove refuses to delete lyrics paths outside the lyrics directory',
    () async {
      final musicDir = Directory(p.join(temp.path, 'music'))
        ..createSync(recursive: true);
      final outside = File(p.join(temp.path, 'outside.lrc'))
        ..writeAsStringSync('keep lyrics');
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:evil_lyrics', {
        'id': 'evil_lyrics',
        'title': 'evil',
        'artist': '',
        'album': '',
        'filePath': p.join(musicDir.path, 'evil_lyrics.mp3'),
        'sourceName': 'evil_lyrics.mp3',
        'sizeBytes': 1,
        'addedAt': 1,
        'durationMs': 0,
        'coverPath': '',
        'lyricsPath': outside.path,
      });
      final evil = store.trackById('evil_lyrics')!;
      expect(evil.lyricsPath, outside.path);
      await store.remove(evil);
      expect(store.trackById('evil_lyrics'), isNull);
      expect(outside.existsSync(), isTrue);
      expect(outside.readAsStringSync(), 'keep lyrics');

      // A sibling directory sharing the "lyrics" prefix is outside.
      final siblingDir = Directory(p.join(musicDir.path, 'lyrics_extra'))
        ..createSync(recursive: true);
      final sibling = File(p.join(siblingDir.path, 'keep.lrc'))
        ..writeAsStringSync('keep');
      await box.put('track:evil_lyrics2', {
        'id': 'evil_lyrics2',
        'filePath': p.join(musicDir.path, 'evil_lyrics2.mp3'),
        'lyricsPath': sibling.path,
      });
      await store.remove(store.trackById('evil_lyrics2')!);
      expect(store.trackById('evil_lyrics2'), isNull);
      expect(sibling.existsSync(), isTrue);

      // Relative paths are ignored too.
      await box.put('track:relative_lyrics', {
        'id': 'relative_lyrics',
        'filePath': p.join(musicDir.path, 'relative_lyrics.mp3'),
        'lyricsPath': p.join('music', 'lyrics', 'relative.lrc'),
      });
      await store.remove(store.trackById('relative_lyrics')!);
      expect(store.trackById('relative_lyrics'), isNull);
    },
  );

  test(
    'legacy records without lyricsPath read back with an empty string',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:legacy_lyrics', {
        'id': 'legacy_lyrics',
        'title': '老歌词',
        'filePath': p.join(temp.path, 'music', 'legacy_lyrics.mp3'),
        'sourceName': 'legacy_lyrics.mp3',
        'sizeBytes': 10,
        'addedAt': 5,
        'durationMs': 0,
      });
      final fromStore = store.trackById('legacy_lyrics')!;
      expect(fromStore.lyricsPath, '');
      expect(store.tracks().single.lyricsPath, '');

      for (final raw in <Object?>[
        null,
        123,
        true,
        <Object?>['x'],
        {'x': 1},
      ]) {
        final parsed = MusicTrack.fromMap({
          'filePath': '/music/x.mp3',
          'id': 'legacy_lyrics2',
          'lyricsPath': raw,
        })!;
        expect(parsed.lyricsPath, '', reason: 'lyricsPath=$raw');
      }
      final missing = MusicTrack.fromMap({
        'filePath': '/music/y.mp3',
        'id': 'legacy_lyrics3',
      })!;
      expect(missing.lyricsPath, '');

      final withLyrics = MusicTrack.fromMap({
        'filePath': '/music/l.mp3',
        'id': 'with_lyrics',
        'lyricsPath': '/music/lyrics/with_lyrics.lrc',
      })!;
      expect(withLyrics.lyricsPath, '/music/lyrics/with_lyrics.lrc');
      expect(withLyrics.toMap()['lyricsPath'], '/music/lyrics/with_lyrics.lrc');
    },
  );

  test(
    'importSources cleans up audio, cover and lyrics when box.put fails',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();

      final old = await failing.importSources([
        source('01 - 旧歌.mp3', [1, 2, 3, 4]),
      ]);
      expect((old.imported, old.skipped), (1, 0));
      final oldTrack = failing.tracks().single;
      expect(failing.changes.value, 1);

      hive.failPut = true;
      final result = await failing.importSources([
        source(
          '02 - 新歌.mp3',
          _mp3WithId3v23([
            _textFrame('TIT2', '新歌'),
            _usltFrame('[00:01.00]新歌歌词'),
            _apicFrame('image/jpeg', _jpegCover),
          ]),
        ),
      ]);
      expect((result.imported, result.skipped), (0, 1));
      expect(result.failures.map((f) => (f.name, f.reason)).toList(), [
        ('02 - 新歌.mp3', 'read_failed'),
      ]);
      expect(failing.changes.value, 1);
      expect(failing.tracks().map((t) => t.id), [oldTrack.id]);
      expect(failing.trackById(oldTrack.id), isNotNull);
      expect(File(oldTrack.filePath).existsSync(), isTrue);
      // 本次失败导入的音频、封面与歌词全部清理，没有孤儿文件。
      expect(musicFiles().map((f) => p.basename(f.path)), [
        p.basename(oldTrack.filePath),
      ]);
      expect(lyricsFiles(), isEmpty);
      final coversDir = Directory(p.join(temp.path, 'music', 'covers'));
      final coverFiles = coversDir.existsSync()
          ? coversDir.listSync().whereType<File>().toList()
          : const <File>[];
      expect(coverFiles, isEmpty);
    },
  );

  test(
    'attachLyricsText writes UTF-8 lyrics, overwrites and updates the record',
    () async {
      final track = await importOne('01 - 挂歌词.mp3', [1, 2, 3, 4]);
      expect(track.lyricsPath, '');
      expect(store.changes.value, 1);

      const content = '[00:01.00]第一行\n[00:03.50]第二行';
      final updated = await store.attachLyricsText(track.id, content);
      expect(updated, isNotNull);
      final lyricsDir = p.join(temp.path, 'music', 'lyrics');
      final expectedPath = p.join(lyricsDir, '${track.id}.lrc');
      expect(updated!.id, track.id);
      expect(updated.filePath, track.filePath);
      expect(updated.lyricsPath, expectedPath);
      expect(p.isAbsolute(updated.lyricsPath), isTrue);
      expect(File(expectedPath).existsSync(), isTrue);
      expect(File(expectedPath).readAsStringSync(), content);
      expect(File(expectedPath).readAsBytesSync(), utf8.encode(content));
      expect(store.changes.value, 2);
      expect(store.trackById(track.id)!.lyricsPath, expectedPath);
      expect(store.tracks().single.lyricsPath, expectedPath);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect((box.get('track:${track.id}') as Map)['lyricsPath'], expectedPath);

      // Overwrites an existing lyrics file in place.
      const replacement = '[00:02.00]新的歌词';
      final updatedAgain = await store.attachLyricsText(track.id, replacement);
      expect(updatedAgain!.lyricsPath, expectedPath);
      expect(File(expectedPath).readAsStringSync(), replacement);
      expect(store.changes.value, 3);

      // A second track gets its own lyrics file; whitespace is preserved.
      final other = await importOne('02 - 另一首.mp3', [5, 6, 7, 8]);
      const spaced = '  纯文本歌词\n第二行  ';
      final otherUpdated = await store.attachLyricsText(other.id, spaced);
      expect(otherUpdated!.lyricsPath, p.join(lyricsDir, '${other.id}.lrc'));
      expect(File(otherUpdated.lyricsPath).readAsStringSync(), spaced);
      expect(File(expectedPath).readAsStringSync(), replacement);
      expect(store.changes.value, 5);
    },
  );

  test(
    'attachLyricsText validates id, content, limits and missing track',
    () async {
      final track = await importOne('01 - 校验.mp3', [1, 2, 3, 4]);
      final before = store.changes.value;
      final lyricsDir = Directory(p.join(temp.path, 'music', 'lyrics'));

      // Missing track: null, no file, no notification.
      expect(
        await store.attachLyricsText('music_missing', '[00:01.00]歌词'),
        isNull,
      );
      expect(store.trackById('music_missing'), isNull);
      expect(store.changes.value, before);
      expect(lyricsDir.existsSync(), isFalse);

      // Invalid ids.
      for (final id in ['', '.', '..', 'a/b', 'a\\b', '../escape']) {
        await expectLater(
          store.attachLyricsText(id, '[00:01.00]歌词'),
          throwsA(isA<ArgumentError>()),
          reason: 'trackId=$id',
        );
      }
      expect(store.changes.value, before);
      expect(lyricsFiles(), isEmpty);

      // Blank content.
      for (final blank in ['', '   ', '\n\t\r\n', '\u3000']) {
        await expectLater(
          store.attachLyricsText(track.id, blank),
          throwsA(isA<ArgumentError>()),
          reason: 'content=$blank',
        );
      }

      // Oversized UTF-8 content.
      await expectLater(
        store.attachLyricsText(track.id, 'a' * (512 * 1024 + 1)),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.attachLyricsText(track.id, '中' * ((512 * 1024) ~/ 3 + 1)),
        throwsA(isA<ArgumentError>()),
      );
      expect(store.changes.value, before);
      expect(lyricsFiles(), isEmpty);
      expect(store.trackById(track.id)!.lyricsPath, '');

      // Exactly 512 KiB UTF-8 is allowed.
      final exact = 'a' * (512 * 1024);
      final updated = await store.attachLyricsText(track.id, exact);
      expect(updated, isNotNull);
      expect(File(updated!.lyricsPath).lengthSync(), 512 * 1024);
      expect(store.changes.value, before + 1);
    },
  );

  test(
    'attachLyricsText throws StateError when the library is unavailable',
    () async {
      final broken = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      await broken.warmUp();
      expect(broken.isReady, isFalse);
      await expectLater(
        broken.attachLyricsText('music_any', '[00:01.00]歌词'),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'attachLyricsText rethrows write failures without leaving a file',
    () async {
      final track = await importOne('01 - 写失败.mp3', [1, 2, 3, 4]);
      final musicDir = Directory(p.join(temp.path, 'music'));
      File(p.join(musicDir.path, 'lyrics')).writeAsStringSync('blocker');
      final before = store.changes.value;

      await expectLater(
        store.attachLyricsText(track.id, '[00:01.00]歌词'),
        throwsA(isA<FileSystemException>()),
      );
      expect(store.trackById(track.id)!.lyricsPath, '');
      expect(store.changes.value, before);
      expect(lyricsFiles(), isEmpty);
    },
  );

  test(
    'attachLyricsText removes the new lyrics file when box.put fails',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      final imported = await failing.importSources([
        source('01 - put失败.mp3', [1, 2, 3, 4]),
      ]);
      expect((imported.imported, imported.skipped), (1, 0));
      final track = failing.tracks().single;
      expect(failing.changes.value, 1);

      hive.failPut = true;
      await expectLater(
        failing.attachLyricsText(track.id, '[00:01.00]无法保存'),
        throwsA(isA<HiveError>()),
      );
      expect(failing.trackById(track.id)!.lyricsPath, '');
      expect(failing.changes.value, 1);
      expect(lyricsFiles(), isEmpty);
      expect(File(track.filePath).existsSync(), isTrue);
    },
  );

  test(
    'attachLyricsText restores old lyrics when box.put fails on overwrite',
    () async {
      final hive = _FailPutHive();
      final local = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await local.warmUp();
      final imported = await local.importSources([
        source(
          '01 - 覆盖失败.mp3',
          _mp3WithId3v23([
            _textFrame('TIT2', '覆盖失败'),
            _usltFrame('[00:01.00]旧歌词'),
          ]),
        ),
      ]);
      expect((imported.imported, imported.skipped), (1, 0));
      final track = local.tracks().single;
      final originalPath = track.lyricsPath;
      expect(originalPath, isNotEmpty);
      expect(File(originalPath).readAsStringSync(), '[00:01.00]旧歌词');
      expect(local.changes.value, 1);

      hive.failPut = true;
      await expectLater(
        local.attachLyricsText(track.id, '[00:02.00]新歌词'),
        throwsA(isA<HiveError>()),
      );
      expect(local.changes.value, 1);
      final latest = local.trackById(track.id)!;
      expect(latest.lyricsPath, originalPath);
      expect(File(originalPath).existsSync(), isTrue);
      expect(File(originalPath).readAsStringSync(), '[00:01.00]旧歌词');
      // No temp or backup leftovers in the lyrics directory.
      final lyricsDir = Directory(p.join(temp.path, 'music', 'lyrics'));
      final names =
          lyricsDir
              .listSync()
              .whereType<File>()
              .map((file) => p.basename(file.path))
              .toList()
            ..sort();
      expect(names, ['${track.id}.lrc']);
      final lyricsStore = MusicLyricsStore(library: local);
      addTearDown(lyricsStore.dispose);
      final doc = await lyricsStore.load(latest);
      expect(doc!.lines.single.text, '旧歌词');
    },
  );

  test(
    'attachLyricsText queued before remove leaves no ghost or orphan lyrics',
    () async {
      final hive = _PausingHive();
      final local = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await local.warmUp();
      final imported = await local.importSources([
        source(
          '01 - 交错.mp3',
          _mp3WithId3v23([
            _textFrame('TIT2', '交错'),
            _apicFrame('image/jpeg', _jpegCover),
          ]),
        ),
      ]);
      expect((imported.imported, imported.skipped), (1, 0));
      final stale = local.tracks().single;
      expect(stale.lyricsPath, '');
      expect(stale.coverPath, isNotEmpty);

      hive.armPut();
      final attachFuture = local.attachLyricsText(stale.id, '[00:01.00]交错歌词');
      await hive.started!.future.timeout(const Duration(seconds: 5));
      final removeFuture = local.remove(stale);
      hive.release!.complete();

      final updated = await attachFuture.timeout(const Duration(seconds: 5));
      expect(updated, isNotNull);
      expect(updated!.lyricsPath, isNotEmpty);
      await removeFuture.timeout(const Duration(seconds: 5));

      expect(local.trackById(stale.id), isNull);
      expect(local.tracks(), isEmpty);
      expect(File(stale.filePath).existsSync(), isFalse);
      expect(File(stale.coverPath).existsSync(), isFalse);
      expect(File(updated.lyricsPath).existsSync(), isFalse);
      expect(lyricsFiles(), isEmpty);
      expect(local.changes.value, 3);
    },
  );

  test(
    'remove queued before attachLyricsText makes the attach return null',
    () async {
      final hive = _PausingHive();
      final local = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await local.warmUp();
      await local.importSources([
        source('01 - 先删.mp3', [1, 2, 3, 4]),
      ]);
      final track = local.tracks().single;

      hive.armDelete();
      final removeFuture = local.remove(track);
      await hive.started!.future.timeout(const Duration(seconds: 5));
      final attachFuture = local.attachLyricsText(track.id, '[00:01.00]迟到歌词');
      hive.release!.complete();

      await removeFuture.timeout(const Duration(seconds: 5));
      final attached = await attachFuture.timeout(const Duration(seconds: 5));
      expect(attached, isNull);
      expect(local.trackById(track.id), isNull);
      expect(File(track.filePath).existsSync(), isFalse);
      expect(lyricsFiles(), isEmpty);
      expect(local.changes.value, 2);
    },
  );

  test(
    'attachLyricsText and updateDuration serialize without losing fields',
    () async {
      final hive = _PausingHive();
      final local = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await local.warmUp();
      await local.importSources([
        source('01 - 并发更新.mp3', [1, 2, 3, 4]),
      ]);
      final track = local.tracks().single;

      hive.armPut();
      final attachFuture = local.attachLyricsText(track.id, '[00:01.00]并发歌词');
      await hive.started!.future.timeout(const Duration(seconds: 5));
      final durationFuture = local.updateDuration(track.id, 42000);
      hive.release!.complete();

      final updated = await attachFuture.timeout(const Duration(seconds: 5));
      await durationFuture.timeout(const Duration(seconds: 5));
      final latest = local.trackById(track.id)!;
      expect(latest.durationMs, 42000);
      expect(latest.lyricsPath, updated!.lyricsPath);
      expect(File(latest.lyricsPath).existsSync(), isTrue);
      final lyricsStore = MusicLyricsStore(library: local);
      addTearDown(lyricsStore.dispose);
      final doc = await lyricsStore.load(latest);
      expect(doc!.lines.single.text, '并发歌词');
      expect(local.changes.value, 3);
    },
  );

  test(
    'updateDuration queued before attachLyricsText preserves both changes',
    () async {
      final hive = _PausingHive();
      final local = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await local.warmUp();
      await local.importSources([
        source('01 - 先时长后歌词.mp3', [1, 2, 3, 4]),
      ]);
      final track = local.tracks().single;

      hive.armPut();
      final durationFuture = local.updateDuration(track.id, 33000);
      await hive.started!.future.timeout(const Duration(seconds: 5));
      final attachFuture = local.attachLyricsText(track.id, '[00:01.00]后到歌词');
      hive.release!.complete();

      await durationFuture.timeout(const Duration(seconds: 5));
      final updated = await attachFuture.timeout(const Duration(seconds: 5));
      expect(updated, isNotNull);
      final latest = local.trackById(track.id)!;
      expect(latest.durationMs, 33000);
      expect(latest.lyricsPath, updated!.lyricsPath);
      expect(File(latest.lyricsPath).readAsStringSync(), '[00:01.00]后到歌词');
      expect(local.changes.value, 3);
    },
  );

  test(
    'embedded-lyrics fixtures import as UTF-8 synced .lrc sidecars',
    () async {
      const expectedLyrics = '''
[ti:测试歌曲]
[ar:测试歌手]
[00:00.00]清晨的风吹过窗台
[00:02.50]我把音乐装进口袋
[00:05.00]一步一步走向未来
[00:07.50]心跳跟着节拍摇摆
[00:10.00][00:15.00]副歌在这里重复一遍
[00:12.50]钢琴声在耳边盛开
[00:17.50]Seventh line in English
[00:19.50]最后一行慢慢收尾''';
      const fixtureNames = [
        'flac_lyrics.flac',
        'id3v23_lyrics.mp3',
        'm4a_lyrics.m4a',
      ];
      final sources = <MusicImportSource>[];
      for (final name in fixtureNames) {
        final file = File('test/fixtures/music/$name');
        expect(file.existsSync(), isTrue, reason: name);
        sources.add(
          MusicImportSource(path: file.path, name: p.basename(file.path)),
        );
      }
      final result = await store.importSources(sources);
      expect((result.imported, result.skipped), (3, 0));
      expect(result.failures, isEmpty);
      expect(store.tracks(), hasLength(3));

      final lyricsStore = MusicLyricsStore(library: store);
      addTearDown(lyricsStore.dispose);
      final byName = {
        for (final track in store.tracks()) track.sourceName: track,
      };
      const expectedTexts = [
        '清晨的风吹过窗台',
        '我把音乐装进口袋',
        '一步一步走向未来',
        '心跳跟着节拍摇摆',
        '副歌在这里重复一遍',
        '钢琴声在耳边盛开',
        '副歌在这里重复一遍',
        'Seventh line in English',
        '最后一行慢慢收尾',
      ];
      for (final name in fixtureNames) {
        final track = byName[name]!;
        expect(track.lyricsPath, isNotEmpty, reason: name);
        expect(p.isAbsolute(track.lyricsPath), isTrue, reason: name);
        expect(p.basename(track.lyricsPath), '${track.id}.lrc', reason: name);
        expect(
          p.isWithin(p.join(temp.path, 'music', 'lyrics'), track.lyricsPath),
          isTrue,
          reason: name,
        );
        final lyricsFile = File(track.lyricsPath);
        expect(lyricsFile.existsSync(), isTrue, reason: name);
        final text = utf8.decode(lyricsFile.readAsBytesSync());
        expect(text, expectedLyrics, reason: name);
        for (final needle in [
          '[ti:测试歌曲]',
          '清晨的风吹过窗台',
          '[00:10.00][00:15.00]副歌在这里重复一遍',
          'Seventh line in English',
          '最后一行慢慢收尾',
        ]) {
          expect(text, contains(needle), reason: '$name: $needle');
        }
        final doc = await lyricsStore.load(track);
        expect(doc, isNotNull, reason: name);
        expect(doc!.synced, isTrue, reason: name);
        expect(doc.title, '测试歌曲', reason: name);
        expect(doc.lines, hasLength(9), reason: name);
        expect(doc.lines.every((line) => !line.isBlank), isTrue, reason: name);
        expect(
          doc.lines.map((line) => line.text).toList(),
          expectedTexts,
          reason: name,
        );
      }
      expect(lyricsFiles(), hasLength(3));
    },
  );
}

Future<bool> _lockAudioFile(String path) async {
  try {
    final result = await Process.run('attrib', ['+R', path]);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<void> _unlockAudioFile(String path) async {
  try {
    await Process.run('attrib', ['-R', path]);
  } catch (_) {}
}

class _FlakyHive extends Fake implements HiveInterface {
  int openAttempts = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      openAttempts++;
      if (openAttempts == 1) {
        return Future<Box<dynamic>>.error(StateError('box unavailable'));
      }
      final name = invocation.positionalArguments.first as String;
      return Hive.openBox<dynamic>(name);
    }
    return super.noSuchMethod(invocation);
  }
}

class _BrokenHive extends Fake implements HiveInterface {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      return Future<Box<dynamic>>.error(StateError('box unavailable'));
    }
    return super.noSuchMethod(invocation);
  }
}

/// Delegates to the real Hive box, but fails `put` while [failPut] is true.
class _FailPutHive extends Fake implements HiveInterface {
  bool failPut = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      final name = invocation.positionalArguments.first as String;
      return Hive.openBox<dynamic>(
        name,
      ).then((inner) => _FailPutBox(inner, this));
    }
    return super.noSuchMethod(invocation);
  }
}

class _FailPutBox extends Fake implements Box<dynamic> {
  _FailPutBox(this._inner, this._hive);

  final Box<dynamic> _inner;
  final _FailPutHive _hive;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) {
    if (_hive.failPut) {
      return Future<void>.error(HiveError('simulated put failure'));
    }
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);
}

/// Delegates to the real Hive box, but can pause the next `put` or `delete`
/// until the test completes [release]; [started] fires once paused.
class _PausingHive extends Fake implements HiveInterface {
  bool _pausePut = false;
  bool _pauseDelete = false;
  Completer<void>? started;
  Completer<void>? release;

  void armPut() {
    _pausePut = true;
    started = Completer<void>();
    release = Completer<void>();
  }

  void armDelete() {
    _pauseDelete = true;
    started = Completer<void>();
    release = Completer<void>();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      final name = invocation.positionalArguments.first as String;
      return Hive.openBox<dynamic>(
        name,
      ).then((inner) => _PausingBox(inner, this));
    }
    return super.noSuchMethod(invocation);
  }

  Future<void> _maybePause({required bool isPut}) async {
    final shouldPause = isPut ? _pausePut : _pauseDelete;
    if (!shouldPause) return;
    if (isPut) {
      _pausePut = false;
    } else {
      _pauseDelete = false;
    }
    final gate = release!;
    started!.complete();
    await gate.future;
  }
}

class _PausingBox extends Fake implements Box<dynamic> {
  _PausingBox(this._inner, this._hive);

  final Box<dynamic> _inner;
  final _PausingHive _hive;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) async {
    await _hive._maybePause(isPut: true);
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) async {
    await _hive._maybePause(isPut: false);
    return _inner.delete(key);
  }
}
