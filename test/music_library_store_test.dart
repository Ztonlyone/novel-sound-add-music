import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:characters/characters.dart';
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

  test(
    'state:playback_settings round-trips without bumping changes or schema',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final changesBefore = store.changes.value;
      final schemaBefore = box.get('meta:schemaVersion');
      final config = <String, dynamic>{
        'mode': 'shuffle',
        'songFadeEnabled': false,
        'volumeFadeEnabled': true,
        'volume': 0.4,
      };
      expect(store.playbackSettingsConfig(), isNull);

      await store.savePlaybackSettingsConfig(config);

      expect(box.get('state:playback_settings'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final read = store.playbackSettingsConfig()!;
      expect(read, config);
      read['mode'] = 'corrupt';
      expect(store.playbackSettingsConfig(), config);

      // Malformed stored values read as null (callers fall back to defaults).
      await box.put('state:playback_settings', 'corrupt');
      expect(store.playbackSettingsConfig(), isNull);
      await box.put('state:playback_settings', <dynamic, dynamic>{1: 'bad'});
      expect(store.playbackSettingsConfig(), isNull);
    },
  );

  test(
    'recentPlayedIds records newest first, dedupes and ignores repeats',
    () async {
      expect(store.recentPlayedIds(), isEmpty);
      expect(store.changes.value, 0);

      await store.recordRecentPlayed('a');
      await store.recordRecentPlayed('b');
      await store.recordRecentPlayed('a');
      await store.recordRecentPlayed('  ');
      expect(store.recentPlayedIds(), ['a', 'b']);
      expect(store.changes.value, 3);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(box.get('state:recent_played'), {
        'trackIds': ['a', 'b'],
      });

      // 已在最前：不改写记录也不 bump changes。
      await store.recordRecentPlayed('a');
      expect(store.recentPlayedIds(), ['a', 'b']);
      expect(store.changes.value, 3);

      await store.recordRecentPlayed('c');
      expect(store.recentPlayedIds(), ['c', 'a', 'b']);

      await Hive.close();
      final reopened = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await reopened.warmUp();
      expect(reopened.recentPlayedIds(), ['c', 'a', 'b']);
    },
  );

  test(
    'recentPlayedIds enforces the limit and tolerates corrupt records',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      for (var i = 0; i < 105; i++) {
        await store.recordRecentPlayed('id_$i');
      }
      final ids = store.recentPlayedIds();
      expect(ids, hasLength(MusicLibraryStore.recentPlayedLimit));
      expect(ids.first, 'id_104');
      expect(ids.last, 'id_5');
      expect(ids.toSet(), hasLength(ids.length));

      await box.put('state:recent_played', 'corrupt');
      expect(store.recentPlayedIds(), isEmpty);
      await box.put('state:recent_played', <Object?>[
        'x',
        42,
        '',
        '  ',
        'x',
        'y',
      ]);
      expect(store.recentPlayedIds(), ['x', 'y']);
      await box.put('state:recent_played', <String, dynamic>{
        'trackIds': List<Object?>.generate(130, (i) => 'm_$i'),
      });
      final capped = store.recentPlayedIds();
      expect(capped, hasLength(MusicLibraryStore.recentPlayedLimit));
      expect(capped.first, 'm_0');
      expect(capped.last, 'm_99');
      await box.put('state:recent_played', <String, dynamic>{'other': 1});
      expect(store.recentPlayedIds(), isEmpty);
    },
  );

  test(
    'clearRecentPlayed clears history and removing a track purges it',
    () async {
      final first = await importOne('01 - 最近A.mp3', [1, 2, 3, 4]);
      final second = await importOne('02 - 最近B.mp3', [5, 6, 7, 8]);
      await store.recordRecentPlayed(first.id);
      await store.recordRecentPlayed(second.id);
      expect(store.recentPlayedIds(), [second.id, first.id]);

      await store.remove(second);
      expect(store.recentPlayedIds(), [first.id]);

      final beforeClear = store.changes.value;
      await store.clearRecentPlayed();
      expect(store.recentPlayedIds(), isEmpty);
      expect(store.changes.value, beforeClear + 1);

      // 已空时再次清空不重复 bump。
      await store.clearRecentPlayed();
      expect(store.changes.value, beforeClear + 1);
    },
  );

  test(
    'state:playback_style round-trips without bumping changes or schema',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final changesBefore = store.changes.value;
      final schemaBefore = box.get('meta:schemaVersion');
      expect(store.playbackStyleConfig(), isNull);
      final config = <String, dynamic>{'style': 'classic'};
      await store.savePlaybackStyleConfig(config);
      expect(box.get('state:playback_style'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final read = store.playbackStyleConfig()!;
      expect(read, config);
      read['style'] = 'corrupt';
      expect(store.playbackStyleConfig(), config);
      await box.put('state:playback_style', 'corrupt');
      expect(store.playbackStyleConfig(), isNull);
    },
  );

  test(
    'remove tolerates recent purge failure and normalizes corrupt history',
    () async {
      final track = await importOne('01 - 历史失败.mp3', [1, 2, 3, 4]);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('state:recent_played', <String, dynamic>{
        'trackIds': <Object?>[
          track.id,
          42,
          '',
          '  ',
          'ghost',
          track.id,
          'ghost',
        ],
      });
      final failing = MusicLibraryStore(
        hive: _FailKeyPutHive('state:recent_played'),
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      final before = failing.changes.value;
      await failing.remove(track);
      expect(failing.trackById(track.id), isNull);
      expect(File(track.filePath).existsSync(), isFalse);
      expect(failing.changes.value, before + 1);
      // 清理失败被吞掉，原始记录暂时保留。
      expect(box.get('state:recent_played'), isNotNull);

      final second = await importOne('02 - 历史正常.mp3', [5, 6, 7, 8]);
      await box.put('state:recent_played', <String, dynamic>{
        'trackIds': <Object?>[
          second.id,
          42,
          '',
          '  ',
          'ghost',
          second.id,
          'ghost',
        ],
      });
      await store.remove(second);
      expect(store.trackById(second.id), isNull);
      expect(box.get('state:recent_played'), <String, dynamic>{
        'trackIds': ['ghost'],
      });
    },
  );

  test(
    'clearRecentPlayed returns true only when storage is available',
    () async {
      expect(await store.clearRecentPlayed(), isTrue);
      final unavailable = MusicLibraryStore(
        hive: _FailOpenHive(),
        directoryResolver: () async => temp,
      );
      expect(await unavailable.clearRecentPlayed(), isFalse);
      expect(unavailable.recentPlayedIds(), isEmpty);
    },
  );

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

  test(
    'MusicPlaylist model tolerates corrupt data and copies lists safely',
    () {
      expect(MusicPlaylist.fromMap(null), isNull);
      expect(MusicPlaylist.fromMap('nope'), isNull);
      expect(MusicPlaylist.fromMap(<Object>[1, 2]), isNull);
      expect(MusicPlaylist.fromMap(<String, dynamic>{}), isNull);
      expect(MusicPlaylist.fromMap({'id': ''}), isNull);
      expect(MusicPlaylist.fromMap({'id': '   '}), isNull);
      expect(MusicPlaylist.fromMap({'id': null, 'name': 'x'}), isNull);

      final defaults = MusicPlaylist.fromMap({'id': 'pl_defaults'})!;
      expect(defaults.id, 'pl_defaults');
      expect(defaults.name, '');
      expect(defaults.trackIds, isEmpty);
      expect(defaults.createdAt, 0);
      expect(defaults.updatedAt, 0);
      expect(defaults.builtIn, isFalse);
      expect(defaults.length, 0);
      expect(defaults.isEmpty, isTrue);

      final tolerant = MusicPlaylist.fromMap({
        'id': 42,
        'name': 123,
        'trackIds': 'not-a-list',
        'createdAt': 'bad',
        'updatedAt': double.nan,
        'builtIn': 'true',
      })!;
      expect(tolerant.id, '42');
      expect(tolerant.name, '');
      expect(tolerant.trackIds, isEmpty);
      expect(tolerant.createdAt, 0);
      expect(tolerant.updatedAt, 0);
      expect(tolerant.builtIn, isFalse);

      final mapTrackIds = MusicPlaylist.fromMap({
        'id': 'pl_map',
        'trackIds': {'a': 1},
        'builtIn': 1,
      })!;
      expect(mapTrackIds.trackIds, isEmpty);
      expect(mapTrackIds.builtIn, isFalse);

      final skippedNull = MusicPlaylist.fromMap({
        'id': 'pl_null',
        'trackIds': [null, 'a', '', 'a', 1],
      })!;
      expect(skippedNull.trackIds, ['a', '1']);

      final parsed = MusicPlaylist.fromMap({
        'id': 'pl_full',
        'name': '夜跑',
        'trackIds': ['m1', null, '', '   ', 'm2', 'm1', 99],
        'createdAt': 1234.9,
        'updatedAt': 'broken',
        'builtIn': true,
      })!;
      expect(parsed.id, 'pl_full');
      expect(parsed.name, '夜跑');
      expect(parsed.trackIds, ['m1', 'm2', '99']);
      expect(parsed.createdAt, 1234);
      expect(parsed.updatedAt, 0);
      expect(parsed.builtIn, isTrue);
      expect(parsed.length, 3);
      expect(parsed.isEmpty, isFalse);

      final copied = parsed.copyWith(
        name: '新名',
        trackIds: ['m2', 'm1'],
        updatedAt: 999,
      );
      expect(copied.id, 'pl_full');
      expect(copied.name, '新名');
      expect(copied.trackIds, ['m2', 'm1']);
      expect(copied.createdAt, 1234);
      expect(copied.updatedAt, 999);
      expect(copied.builtIn, isTrue);
      expect(parsed.name, '夜跑');
      expect(parsed.trackIds, ['m1', 'm2', '99']);
      expect(parsed.updatedAt, 0);

      final same = parsed.copyWith();
      expect(same.name, parsed.name);
      expect(same.trackIds, parsed.trackIds);
      expect(same.createdAt, parsed.createdAt);
      expect(same.updatedAt, parsed.updatedAt);
      expect(same.builtIn, parsed.builtIn);

      final sourceIds = ['m2'];
      final copiedFromInput = parsed.copyWith(trackIds: sourceIds);
      sourceIds.add('m3');
      expect(copiedFromInput.trackIds, ['m2']);

      final map = parsed.toMap();
      expect(map.keys.toSet(), {
        'id',
        'name',
        'trackIds',
        'createdAt',
        'updatedAt',
        'builtIn',
      });
      expect(map['id'], 'pl_full');
      expect(map['name'], '夜跑');
      expect(map['trackIds'], ['m1', 'm2', '99']);
      expect(map['createdAt'], 1234);
      expect(map['updatedAt'], 0);
      expect(map['builtIn'], isTrue);
      expect(map['trackIds'], isA<List<String>>());
      (map['trackIds'] as List<String>).add('mutated');
      expect(parsed.trackIds, ['m1', 'm2', '99']);
      final roundTrip = MusicPlaylist.fromMap(map)!;
      expect(roundTrip.id, parsed.id);
      expect(roundTrip.name, parsed.name);
      expect(roundTrip.trackIds, ['m1', 'm2', '99', 'mutated']);
      expect(roundTrip.createdAt, parsed.createdAt);
      expect(roundTrip.updatedAt, parsed.updatedAt);
      expect(roundTrip.builtIn, parsed.builtIn);
    },
  );

  test(
    'warmUp migrates a legacy box without touching tracks or playback state',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.delete('meta:schemaVersion');
      await box.delete('playlist:favorites');
      final trackMap = <String, dynamic>{
        'id': 'music_legacy',
        'title': '旧曲',
        'artist': '旧歌手',
        'album': '',
        'filePath': p.join(temp.path, 'music', 'music_legacy.mp3'),
        'sourceName': 'legacy.mp3',
        'sizeBytes': 4,
        'addedAt': 111,
        'durationMs': 222,
      };
      final stateMap = <String, dynamic>{
        'queueIds': ['music_legacy'],
        'index': 0,
        'positionMs': 42,
      };
      await box.putAll({
        'track:music_legacy': trackMap,
        'state:playback': stateMap,
      });
      expect(box.keys.toSet(), {'track:music_legacy', 'state:playback'});

      final migrated = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      expect(migrated.isReady, isFalse);
      await migrated.warmUp();
      expect(migrated.isReady, isTrue);
      expect(migrated.changes.value, 0);
      expect(box.get('meta:schemaVersion'), 2);
      expect(box.get('track:music_legacy'), trackMap);
      expect(box.get('state:playback'), stateMap);
      expect(box.keys.toSet(), {
        'track:music_legacy',
        'state:playback',
        'playlist:favorites',
        'meta:schemaVersion',
      });
      final favoritesRaw = box.get('playlist:favorites');
      expect(favoritesRaw, isA<Map>());
      final favorites = MusicPlaylist.fromMap(favoritesRaw)!;
      expect(favorites.id, 'favorites');
      expect(favorites.name, '');
      expect(favorites.trackIds, isEmpty);
      expect(favorites.builtIn, isTrue);
      expect(favorites.createdAt, greaterThan(0));
      expect(favorites.updatedAt, favorites.createdAt);
      expect(migrated.tracks().single.id, 'music_legacy');
      expect(migrated.playlists().map((playlist) => playlist.id), [
        'favorites',
      ]);
      final state = await migrated.playbackState();
      expect(state!.queueIds, ['music_legacy']);
      expect(state.index, 0);
      expect(state.positionMs, 42);
    },
  );

  test(
    'warmUp does not rewrite records when schema 2 and favorites exist',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final tamperedFavorites = <String, dynamic>{
        'id': 'favorites',
        'name': '篡改',
        'trackIds': ['t1'],
        'createdAt': 10,
        'updatedAt': 20,
        'builtIn': false,
      };
      await box.put('meta:schemaVersion', 2);
      await box.put('playlist:favorites', tamperedFavorites);
      final keysBefore = box.keys.toSet();
      final fresh = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await fresh.warmUp();
      expect(fresh.isReady, isTrue);
      expect(fresh.changes.value, 0);
      expect(box.get('meta:schemaVersion'), 2);
      expect(box.get('playlist:favorites'), tamperedFavorites);
      expect(box.keys.toSet(), keysBefore);

      final favorites = fresh.playlistById('favorites')!;
      expect(favorites.id, 'favorites');
      expect(favorites.name, '');
      expect(favorites.builtIn, isTrue);
      expect(favorites.trackIds, ['t1']);
      expect(favorites.createdAt, 10);
      expect(favorites.updatedAt, 20);
      expect(fresh.isFavorite('t1'), isTrue);
      expect(fresh.playlists().first.name, '');
      expect(box.get('playlist:favorites'), tamperedFavorites);
    },
  );

  test('warmUp repairs corrupt schemaVersion values to 2', () async {
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    final badVersions = <Object>[
      '2',
      'corrupt',
      -5,
      0,
      1,
      2.0,
      1e300,
      double.infinity,
      double.nan,
      true,
    ];
    for (final bad in badVersions) {
      await box.delete('meta:schemaVersion');
      await box.delete('playlist:favorites');
      await box.put('meta:schemaVersion', bad);
      final fresh = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      expect(fresh.isReady, isFalse, reason: 'bad=$bad');
      await fresh.warmUp();
      expect(fresh.isReady, isTrue, reason: 'bad=$bad');
      expect(box.get('meta:schemaVersion'), 2, reason: 'bad=$bad');
      final favoritesRaw = box.get('playlist:favorites');
      expect(favoritesRaw, isA<Map>(), reason: 'bad=$bad');
      final favorites = MusicPlaylist.fromMap(favoritesRaw)!;
      expect(favorites.id, 'favorites', reason: 'bad=$bad');
      expect(favorites.builtIn, isTrue, reason: 'bad=$bad');
      expect(fresh.playlists().single.id, 'favorites', reason: 'bad=$bad');
      expect(fresh.changes.value, 0, reason: 'bad=$bad');
    }

    // Version 2 with missing favorites only recreates the favorites record.
    await box.delete('meta:schemaVersion');
    await box.delete('playlist:favorites');
    await box.put('meta:schemaVersion', 2);
    final fresh = MusicLibraryStore(
      hive: Hive,
      directoryResolver: () async => temp,
    );
    await fresh.warmUp();
    expect(box.get('meta:schemaVersion'), 2);
    expect(box.get('playlist:favorites'), isA<Map>());
    expect(fresh.changes.value, 0);
    expect(fresh.playlistById('favorites')!.isEmpty, isTrue);
  });

  test('warmUp leaves future schema versions untouched', () async {
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    for (final future in <int>[3, 1 << 52]) {
      await box.delete('meta:schemaVersion');
      await box.delete('playlist:favorites');
      await box.put('meta:schemaVersion', future);
      final fresh = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      expect(fresh.isReady, isFalse, reason: 'future=$future');
      await fresh.warmUp();
      expect(fresh.isReady, isTrue, reason: 'future=$future');
      expect(box.get('meta:schemaVersion'), future, reason: 'future=$future');
      expect(box.get('playlist:favorites'), isNull, reason: 'future=$future');
      expect(fresh.changes.value, 0, reason: 'future=$future');
      expect(fresh.playlists().single.id, 'favorites');
      expect(fresh.playlists().single.isEmpty, isTrue);
      expect(box.get('playlist:favorites'), isNull, reason: 'future=$future');
    }

    // A future version with a corrupt favorites record is also left alone.
    await box.delete('meta:schemaVersion');
    await box.put('meta:schemaVersion', 3);
    await box.put('playlist:favorites', 'corrupt');
    final fresh = MusicLibraryStore(
      hive: Hive,
      directoryResolver: () async => temp,
    );
    await fresh.warmUp();
    expect(box.get('meta:schemaVersion'), 3);
    expect(box.get('playlist:favorites'), 'corrupt');
    expect(fresh.playlists().single.id, 'favorites');
    expect(fresh.playlists().single.isEmpty, isTrue);
  });

  test(
    'warmUp repairs corrupt favorites records without changing meta at schema 2',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final corruptFavorites = <Object>[
        'corrupt',
        <String, dynamic>{
          'trackIds': ['t1'],
        },
        <String, dynamic>{
          'id': 'other',
          'name': 'x',
          'trackIds': ['t1'],
        },
        <String, dynamic>{'id': '', 'name': 'x'},
        <Object>[1, 2],
      ];
      for (final corrupt in corruptFavorites) {
        await box.delete('playlist:favorites');
        await box.put('meta:schemaVersion', 2);
        await box.put('playlist:favorites', corrupt);
        final fresh = MusicLibraryStore(
          hive: Hive,
          directoryResolver: () async => temp,
        );
        await fresh.warmUp();
        expect(box.get('meta:schemaVersion'), 2, reason: '$corrupt');
        final repairedRaw = box.get('playlist:favorites');
        expect(repairedRaw, isA<Map>(), reason: '$corrupt');
        final repaired = MusicPlaylist.fromMap(repairedRaw)!;
        expect(repaired.id, 'favorites', reason: '$corrupt');
        expect(repaired.name, '', reason: '$corrupt');
        expect(repaired.trackIds, isEmpty, reason: '$corrupt');
        expect(repaired.builtIn, isTrue, reason: '$corrupt');
        expect(repaired.createdAt, greaterThan(0), reason: '$corrupt');
        expect(repaired.updatedAt, repaired.createdAt, reason: '$corrupt');
        expect(fresh.isFavorite('t1'), isFalse, reason: '$corrupt');
        expect(fresh.changes.value, 0, reason: '$corrupt');
      }

      // A legacy version with a corrupt favorites record repairs both.
      await box.delete('meta:schemaVersion');
      await box.put('meta:schemaVersion', 1);
      await box.put('playlist:favorites', 'corrupt');
      final fresh = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await fresh.warmUp();
      expect(box.get('meta:schemaVersion'), 2);
      final repaired = MusicPlaylist.fromMap(box.get('playlist:favorites'))!;
      expect(repaired.id, 'favorites');
      expect(repaired.name, '');
      expect(repaired.trackIds, isEmpty);
      expect(repaired.builtIn, isTrue);
      expect(repaired.createdAt, greaterThan(0));
    },
  );

  test('warmUp swallows migration write failures', () async {
    final rawBox = Hive.box<dynamic>(MusicLibraryStore.boxName);
    await rawBox.delete('meta:schemaVersion');
    await rawBox.delete('playlist:favorites');
    final hive = _FailPutHive()..failPut = true;
    final failing = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await failing.warmUp();
    expect(failing.isReady, isTrue);
    expect(failing.changes.value, 0);
    expect(rawBox.get('meta:schemaVersion'), isNull);
    expect(rawBox.get('playlist:favorites'), isNull);
    final playlists = failing.playlists();
    expect(playlists.single.id, 'favorites');
    expect(playlists.single.isEmpty, isTrue);
    expect(playlists.single.builtIn, isTrue);
    expect(failing.playlistById('favorites')!.id, 'favorites');
    expect(failing.isFavorite('music_x'), isFalse);

    hive.failPut = false;
    final created = await failing.createPlaylist('恢复');
    expect(created.name, '恢复');
    expect(created.id, startsWith('pl_'));
    expect(failing.playlistById(created.id)!.name, '恢复');
    expect(failing.changes.value, 1);
  });

  test(
    'playlist reads and writes degrade gracefully when storage is unavailable',
    () async {
      final broken = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      expect(broken.isReady, isFalse);
      expect(broken.playlists().map((playlist) => playlist.id), ['favorites']);
      final favorites = broken.playlists().single;
      expect(favorites.id, 'favorites');
      expect(favorites.name, '');
      expect(favorites.builtIn, isTrue);
      expect(favorites.isEmpty, isTrue);
      expect(favorites.createdAt, 0);
      expect(favorites.updatedAt, 0);
      expect(broken.playlistById('favorites')!.builtIn, isTrue);
      expect(broken.playlistById('pl_missing'), isNull);
      expect(broken.isFavorite('music_1'), isFalse);

      await broken.warmUp();
      expect(broken.isReady, isFalse);
      final writes = <Future<dynamic> Function()>[
        () => broken.createPlaylist('不可用'),
        () => broken.renamePlaylist('pl_x', '新名'),
        () => broken.deletePlaylist('pl_x'),
        () => broken.addTracksToPlaylist('pl_x', ['music_1']),
        () => broken.removeTrackFromPlaylist('pl_x', 'music_1'),
        () => broken.reorderPlaylist('pl_x', 0, 1),
        () => broken.toggleFavorite('music_1'),
      ];
      for (final write in writes) {
        await expectLater(
          write(),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '音乐库存储不可用',
            ),
          ),
        );
      }
    },
  );

  test(
    'playlists returns favorites first and sorts user playlists by createdAt then id',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(store.playlists().map((playlist) => playlist.id), ['favorites']);
      expect(store.playlists().single.name, '');
      expect(store.playlists().single.builtIn, isTrue);
      expect(store.playlists().single.isEmpty, isTrue);
      expect(store.playlistById('favorites')!.builtIn, isTrue);
      expect(store.playlistById('pl_missing'), isNull);
      expect(store.isFavorite('music_1'), isFalse);

      Future<void> putPlaylist(
        String id,
        String name,
        int createdAt, {
        List<String> trackIds = const [],
      }) => box.put(
        'playlist:$id',
        MusicPlaylist(
          id: id,
          name: name,
          trackIds: trackIds,
          createdAt: createdAt,
          updatedAt: createdAt,
        ).toMap(),
      );

      await putPlaylist('pl_c', 'C', 100);
      await putPlaylist('pl_b', 'B', 200);
      await putPlaylist('pl_a', 'A', 200);
      await putPlaylist('pl_d', 'D', 50, trackIds: const ['x']);
      await box.put('playlist:bad_string', 'corrupt');
      await box.put('playlist:bad_map', {'name': 'no id'});
      await box.put('playlist:bad_empty_id', {'id': '', 'name': 'x'});
      await box.put('playlist:bad_null_id', {'id': null, 'name': 'x'});

      final ordered = store.playlists();
      expect(ordered.map((playlist) => playlist.id).toList(), [
        'favorites',
        'pl_d',
        'pl_c',
        'pl_a',
        'pl_b',
      ]);
      expect(ordered.map((playlist) => playlist.name).toList(), [
        '',
        'D',
        'C',
        'A',
        'B',
      ]);
      expect(ordered.first.builtIn, isTrue);
      expect(ordered[1].trackIds, ['x']);
      expect(store.playlistById('pl_a')!.name, 'A');
      expect(store.playlistById('bad_map'), isNull);
      expect(store.playlistById('bad_string'), isNull);
      expect(box.get('playlist:bad_string'), 'corrupt');
    },
  );

  test(
    'favorites invariants are enforced on read and missing records are synthesized',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('playlist:favorites', {
        'id': 'evil',
        'name': '被篡改',
        'trackIds': ['t1', 't1', '', '  ', 't2', 3],
        'createdAt': 'bad',
        'updatedAt': 123.9,
        'builtIn': false,
      });
      final favorites = store.playlistById('favorites')!;
      expect(favorites.id, 'favorites');
      expect(favorites.name, '');
      expect(favorites.builtIn, isTrue);
      expect(favorites.trackIds, ['t1', 't2', '3']);
      expect(favorites.createdAt, 0);
      expect(favorites.updatedAt, 123);
      expect(favorites.length, 3);
      expect(favorites.isEmpty, isFalse);
      expect(store.isFavorite('t1'), isTrue);
      expect(store.isFavorite('t2'), isTrue);
      expect(store.isFavorite('missing'), isFalse);
      expect(store.isFavorite(''), isFalse);
      expect(store.playlists().first.id, 'favorites');
      expect(store.playlists().first.name, '');
      expect(store.playlists().first.builtIn, isTrue);
      expect(store.playlists().first.trackIds, ['t1', 't2', '3']);
      expect((box.get('playlist:favorites') as Map)['name'], '被篡改');
      expect((box.get('playlist:favorites') as Map)['builtIn'], isFalse);

      await box.delete('playlist:favorites');
      final synthesized = store.playlistById('favorites')!;
      expect(synthesized.id, 'favorites');
      expect(synthesized.name, '');
      expect(synthesized.builtIn, isTrue);
      expect(synthesized.trackIds, isEmpty);
      expect(synthesized.createdAt, 0);
      expect(synthesized.updatedAt, 0);
      expect(store.playlists().single.id, 'favorites');
      expect(store.isFavorite('t1'), isFalse);
      expect(box.get('playlist:favorites'), isNull);

      await box.put('playlist:favorites', 'corrupt');
      final corrupt = store.playlistById('favorites')!;
      expect(corrupt.id, 'favorites');
      expect(corrupt.builtIn, isTrue);
      expect(corrupt.isEmpty, isTrue);
      expect(store.playlists().single.id, 'favorites');
      expect(store.isFavorite('t1'), isFalse);
    },
  );

  test(
    'createPlaylist validates names, trims, and stores unique ids',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final baseline = store.changes.value;
      for (final invalid in ['', '   ', '\t\n', 'a' * 41, '歌' * 41]) {
        await expectLater(
          store.createPlaylist(invalid),
          throwsA(isA<ArgumentError>()),
          reason: 'name=$invalid',
        );
      }
      expect(store.changes.value, baseline);
      expect(store.playlists().map((playlist) => playlist.id), ['favorites']);

      final trimmed = await store.createPlaylist('  晨跑 🏃  ');
      expect(trimmed.name, '晨跑 🏃');
      expect(trimmed.id, startsWith('pl_'));
      expect(trimmed.builtIn, isFalse);
      expect(trimmed.trackIds, isEmpty);
      expect(trimmed.isEmpty, isTrue);
      expect(trimmed.createdAt, greaterThan(0));
      expect(trimmed.updatedAt, trimmed.createdAt);
      expect(store.changes.value, baseline + 1);
      expect(box.get('playlist:${trimmed.id}'), trimmed.toMap());
      expect(store.playlistById(trimmed.id)!.name, '晨跑 🏃');

      final maxLength = await store.createPlaylist('b' * 40);
      expect(maxLength.name, 'b' * 40);
      expect(maxLength.name.length, 40);
      expect(maxLength.id, isNot(trimmed.id));
      expect(maxLength.id, startsWith('pl_'));

      final chineseMax = await store.createPlaylist('歌' * 40);
      expect(chineseMax.name.length, 40);
      expect(chineseMax.name, '歌' * 40);

      final paddedMax = await store.createPlaylist('  ${'c' * 40}  ');
      expect(paddedMax.name, 'c' * 40);
      await expectLater(
        store.createPlaylist('${'d' * 40}  x'),
        throwsA(isA<ArgumentError>()),
      );
      expect(store.changes.value, baseline + 4);

      final second = await store.createPlaylist('第二个');
      expect(second.id, isNot(trimmed.id));
      expect(second.id, startsWith('pl_'));
      expect(store.changes.value, baseline + 5);
      expect(store.playlists().first.id, 'favorites');
      expect(store.playlists().map((playlist) => playlist.id).toSet(), {
        'favorites',
        trimmed.id,
        maxLength.id,
        chineseMax.id,
        paddedMax.id,
        second.id,
      });
      expect(store.playlists(), hasLength(6));
    },
  );

  test('playlist name limits count grapheme clusters', () async {
    final baseline = store.changes.value;
    final emoji40 = '🎵' * 40;
    final combining40 = 'e\u0301' * 40;
    expect(emoji40.length, 80);
    expect(combining40.length, 80);
    expect(emoji40.characters.length, 40);
    expect(combining40.characters.length, 40);

    final emojiPlaylist = await store.createPlaylist(emoji40);
    expect(emojiPlaylist.name, emoji40);
    expect(emojiPlaylist.name.characters.length, 40);
    final combiningPlaylist = await store.createPlaylist(combining40);
    expect(combiningPlaylist.name, combining40);
    expect(combiningPlaylist.name.characters.length, 40);
    expect(store.changes.value, baseline + 2);

    await expectLater(
      store.createPlaylist('🎵' * 41),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.createPlaylist('e\u0301' * 41),
      throwsA(isA<ArgumentError>()),
    );
    expect(store.changes.value, baseline + 2);

    // Rename shares the same grapheme-cluster limit.
    await store.renamePlaylist(emojiPlaylist.id, combining40);
    expect(store.playlistById(emojiPlaylist.id)!.name, combining40);
    expect(store.changes.value, baseline + 3);
    await expectLater(
      store.renamePlaylist(emojiPlaylist.id, '🎵' * 41),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      store.renamePlaylist(emojiPlaylist.id, 'e\u0301' * 41),
      throwsA(isA<ArgumentError>()),
    );
    expect(store.changes.value, baseline + 3);
    expect(store.playlistById(emojiPlaylist.id)!.name, combining40);
  });

  test(
    'renamePlaylist validates, preserves fields, and rejects missing or built-in',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final baseline = store.changes.value;
      await expectLater(
        store.renamePlaylist('favorites', '新名'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        store.renamePlaylist('pl_missing', '新名'),
        throwsA(isA<StateError>()),
      );
      final seeded = MusicPlaylist(
        id: 'pl_seed',
        name: '旧名',
        trackIds: const ['a', 'b'],
        createdAt: 111,
        updatedAt: 222,
        builtIn: true,
      );
      await box.put('playlist:pl_seed', seeded.toMap());
      await box.put('playlist:pl_corrupt', 'corrupt');
      await expectLater(
        store.renamePlaylist('pl_corrupt', '新名'),
        throwsA(isA<StateError>()),
      );
      for (final invalid in ['', '   ', 'x' * 41]) {
        await expectLater(
          store.renamePlaylist('pl_seed', invalid),
          throwsA(isA<ArgumentError>()),
          reason: 'name=$invalid',
        );
      }
      expect(store.changes.value, baseline);
      expect(box.get('playlist:pl_seed'), seeded.toMap());

      await store.renamePlaylist('pl_seed', '  新名字  ');
      expect(store.changes.value, baseline + 1);
      final updated = store.playlistById('pl_seed')!;
      expect(updated.id, 'pl_seed');
      expect(updated.name, '新名字');
      expect(updated.trackIds, ['a', 'b']);
      expect(updated.createdAt, 111);
      expect(updated.builtIn, isTrue);
      expect(updated.updatedAt, greaterThan(222));
      final raw = box.get('playlist:pl_seed') as Map;
      expect(raw['name'], '新名字');
      expect(raw['trackIds'], ['a', 'b']);
      expect(raw['createdAt'], 111);
      expect(raw['builtIn'], true);
      expect(raw['updatedAt'], updated.updatedAt);
      expect(
        store
            .playlists()
            .firstWhere((playlist) => playlist.id == 'pl_seed')
            .name,
        '新名字',
      );

      await store.renamePlaylist('pl_seed', ' ${'z' * 40} ');
      expect(store.playlistById('pl_seed')!.name, 'z' * 40);
      expect(store.changes.value, baseline + 2);
    },
  );

  test(
    'deletePlaylist removes user playlists, ignores missing, and rejects favorites',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final baseline = store.changes.value;
      await expectLater(
        store.deletePlaylist('favorites'),
        throwsA(isA<ArgumentError>()),
      );
      expect(box.get('playlist:favorites'), isNotNull);
      await store.deletePlaylist('pl_missing');
      expect(store.changes.value, baseline);
      expect(store.playlists().map((playlist) => playlist.id), ['favorites']);

      final created = await store.createPlaylist('临时');
      expect(store.changes.value, baseline + 1);
      expect(store.playlistById(created.id), isNotNull);
      await store.deletePlaylist(created.id);
      expect(store.changes.value, baseline + 2);
      expect(store.playlistById(created.id), isNull);
      expect(box.get('playlist:${created.id}'), isNull);
      expect(store.playlists().map((playlist) => playlist.id), ['favorites']);

      await store.deletePlaylist(created.id);
      expect(store.changes.value, baseline + 2);

      await box.put('playlist:pl_corrupt', 'corrupt');
      await store.deletePlaylist('pl_corrupt');
      expect(box.get('playlist:pl_corrupt'), isNull);
      expect(store.changes.value, baseline + 3);
      expect(store.playlists().map((playlist) => playlist.id), ['favorites']);
    },
  );

  test(
    'addTracksToPlaylist dedupes, keeps input order, and skips unknown or existing ids',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final t1 = await importOne('01 - A.mp3', [1, 2, 3, 4]);
      final t2 = await importOne('02 - B.mp3', [5, 6, 7, 8]);
      final t3 = await importOne('03 - C.mp3', [9, 10, 11, 12]);
      final playlist = await store.createPlaylist('顺序');
      final oldRaw = MusicPlaylist(
        id: playlist.id,
        name: '顺序',
        trackIds: const [],
        createdAt: 10,
        updatedAt: 20,
      ).toMap();
      await box.put('playlist:${playlist.id}', oldRaw);
      final baseline = store.changes.value;

      await expectLater(
        store.addTracksToPlaylist('pl_missing', [t1.id]),
        throwsA(isA<StateError>()),
      );
      expect(store.changes.value, baseline);

      final noop = await store.addTracksToPlaylist(playlist.id, [
        '',
        '   ',
        'music_missing',
      ]);
      expect(noop.id, playlist.id);
      expect(noop.trackIds, isEmpty);
      expect(noop.createdAt, 10);
      expect(noop.updatedAt, 20);
      expect(box.get('playlist:${playlist.id}'), oldRaw);
      expect(store.changes.value, baseline);

      final updated = await store.addTracksToPlaylist(playlist.id, [
        t2.id,
        t2.id,
        '',
        t1.id,
        'music_missing',
        t3.id,
        t1.id,
        '  ',
      ]);
      expect(updated.id, playlist.id);
      expect(updated.name, '顺序');
      expect(updated.trackIds, [t2.id, t1.id, t3.id]);
      expect(updated.createdAt, 10);
      expect(updated.updatedAt, greaterThan(20));
      expect(updated.builtIn, isFalse);
      expect(store.changes.value, baseline + 1);
      expect(store.playlistById(playlist.id)!.trackIds, [t2.id, t1.id, t3.id]);
      expect(store.playlistById(playlist.id)!.updatedAt, updated.updatedAt);
      final rawAfter = box.get('playlist:${playlist.id}') as Map;
      expect(rawAfter['createdAt'], 10);
      expect(rawAfter['trackIds'], [t2.id, t1.id, t3.id]);

      final sentinelRaw = MusicPlaylist(
        id: playlist.id,
        name: '顺序',
        trackIds: [t2.id, t1.id, t3.id],
        createdAt: 10,
        updatedAt: 33,
      ).toMap();
      await box.put('playlist:${playlist.id}', sentinelRaw);
      final again = await store.addTracksToPlaylist(playlist.id, [
        t1.id,
        '',
        'music_missing',
        t2.id,
      ]);
      expect(again.trackIds, [t2.id, t1.id, t3.id]);
      expect(again.updatedAt, 33);
      expect(box.get('playlist:${playlist.id}'), sentinelRaw);
      expect(store.changes.value, baseline + 1);

      final ordered = await store.createPlaylist('指定顺序');
      final second = await store.addTracksToPlaylist(ordered.id, [
        t3.id,
        t1.id,
      ]);
      expect(second.trackIds, [t3.id, t1.id]);

      final favBefore = store.changes.value;
      final favoritesUpdated = await store.addTracksToPlaylist(
        MusicLibraryStore.favoritesPlaylistId,
        [t2.id, t2.id, 'music_missing', t1.id],
      );
      expect(favoritesUpdated.id, 'favorites');
      expect(favoritesUpdated.name, '');
      expect(favoritesUpdated.builtIn, isTrue);
      expect(favoritesUpdated.trackIds, [t2.id, t1.id]);
      expect(store.isFavorite(t2.id), isTrue);
      expect(store.isFavorite(t1.id), isTrue);
      expect(store.changes.value, favBefore + 1);
      final rawFavorites = box.get('playlist:favorites') as Map;
      expect(rawFavorites['id'], 'favorites');
      expect(rawFavorites['name'], '');
      expect(rawFavorites['builtIn'], true);
      expect(rawFavorites['trackIds'], [t2.id, t1.id]);
      expect(rawFavorites['createdAt'], greaterThan(0));

      final favoritesRepeat = await store.addTracksToPlaylist(
        MusicLibraryStore.favoritesPlaylistId,
        [t2.id, t1.id, 'music_missing'],
      );
      expect(favoritesRepeat.trackIds, [t2.id, t1.id]);
      expect(store.changes.value, favBefore + 1);

      await box.delete('playlist:favorites');
      final restoredFavorites = await store.addTracksToPlaylist(
        MusicLibraryStore.favoritesPlaylistId,
        [t3.id],
      );
      expect(restoredFavorites.id, 'favorites');
      expect(restoredFavorites.name, '');
      expect(restoredFavorites.builtIn, isTrue);
      expect(restoredFavorites.trackIds, [t3.id]);
      expect(restoredFavorites.createdAt, greaterThan(0));
      expect(
        restoredFavorites.updatedAt,
        greaterThanOrEqualTo(restoredFavorites.createdAt),
      );
      expect(store.isFavorite(t3.id), isTrue);
      expect(box.get('playlist:favorites'), isA<Map>());
      expect(store.changes.value, favBefore + 2);
    },
  );

  test(
    'removeTrackFromPlaylist removes present tracks and no-ops otherwise',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final seeded = MusicPlaylist(
        id: 'pl_remove',
        name: '移除',
        trackIds: const ['a', 'b', 'c'],
        createdAt: 5,
        updatedAt: 6,
      );
      await box.put('playlist:pl_remove', seeded.toMap());
      final raw = seeded.toMap();
      final baseline = store.changes.value;

      await expectLater(
        store.removeTrackFromPlaylist('pl_missing', 'a'),
        throwsA(isA<StateError>()),
      );
      expect(store.changes.value, baseline);

      final notContained = await store.removeTrackFromPlaylist(
        'pl_remove',
        'missing',
      );
      expect(notContained.trackIds, ['a', 'b', 'c']);
      expect(notContained.updatedAt, 6);
      expect(box.get('playlist:pl_remove'), raw);
      expect(store.changes.value, baseline);

      final removed = await store.removeTrackFromPlaylist('pl_remove', 'b');
      expect(removed.id, 'pl_remove');
      expect(removed.name, '移除');
      expect(removed.trackIds, ['a', 'c']);
      expect(removed.createdAt, 5);
      expect(removed.updatedAt, greaterThan(6));
      expect(store.changes.value, baseline + 1);
      expect((box.get('playlist:pl_remove') as Map)['trackIds'], ['a', 'c']);
      expect(store.playlistById('pl_remove')!.trackIds, ['a', 'c']);

      await box.put(
        'playlist:favorites',
        MusicPlaylist(
          id: 'favorites',
          name: '',
          trackIds: const ['t1', 't2'],
          createdAt: 1,
          updatedAt: 2,
          builtIn: true,
        ).toMap(),
      );
      final favoritesRemoved = await store.removeTrackFromPlaylist(
        'favorites',
        't1',
      );
      expect(favoritesRemoved.id, 'favorites');
      expect(favoritesRemoved.name, '');
      expect(favoritesRemoved.builtIn, isTrue);
      expect(favoritesRemoved.trackIds, ['t2']);
      expect(store.isFavorite('t1'), isFalse);
      expect(store.isFavorite('t2'), isTrue);
      expect(store.changes.value, baseline + 2);
      final favoritesNoop = await store.removeTrackFromPlaylist(
        'favorites',
        't1',
      );
      expect(favoritesNoop.trackIds, ['t2']);
      expect(store.changes.value, baseline + 2);
    },
  );

  test(
    'reorderPlaylist follows ReorderableListView semantics with clamping and no-ops',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      MusicPlaylist seed(String id, List<String> ids) => MusicPlaylist(
        id: id,
        name: '排序',
        trackIds: ids,
        createdAt: 7,
        updatedAt: 8,
      );
      final raw = seed('pl_order', ['a', 'b', 'c']).toMap();
      await box.put('playlist:pl_order', raw);
      await box.put('playlist:pl_single', seed('pl_single', ['only']).toMap());
      await box.put('playlist:pl_empty', seed('pl_empty', const []).toMap());
      final baseline = store.changes.value;

      await expectLater(
        store.reorderPlaylist('pl_missing', 0, 1),
        throwsA(isA<StateError>()),
      );
      expect(store.changes.value, baseline);

      final single = await store.reorderPlaylist('pl_single', 0, 1);
      expect(single.trackIds, ['only']);
      expect(single.updatedAt, 8);
      final empty = await store.reorderPlaylist('pl_empty', 0, 1);
      expect(empty.trackIds, isEmpty);
      expect(
        box.get('playlist:pl_single'),
        seed('pl_single', ['only']).toMap(),
      );
      expect(box.get('playlist:pl_empty'), seed('pl_empty', const []).toMap());
      expect(store.changes.value, baseline);

      for (final args in [
        [1, 1],
        [0, 1],
        [-5, -3],
        [99, 99],
      ]) {
        final noop = await store.reorderPlaylist('pl_order', args[0], args[1]);
        expect(noop.trackIds, ['a', 'b', 'c'], reason: '$args');
        expect(noop.updatedAt, 8, reason: '$args');
        expect(box.get('playlist:pl_order'), raw, reason: '$args');
        expect(store.changes.value, baseline, reason: '$args');
      }

      var moved = await store.reorderPlaylist('pl_order', 0, 3);
      expect(moved.trackIds, ['b', 'c', 'a']);
      expect(moved.updatedAt, greaterThan(8));
      expect(moved.createdAt, 7);
      expect(moved.name, '排序');
      expect(store.changes.value, baseline + 1);
      expect((box.get('playlist:pl_order') as Map)['trackIds'], [
        'b',
        'c',
        'a',
      ]);

      moved = await store.reorderPlaylist('pl_order', 2, 0);
      expect(moved.trackIds, ['a', 'b', 'c']);
      expect(store.changes.value, baseline + 2);

      moved = await store.reorderPlaylist('pl_order', 1, 3);
      expect(moved.trackIds, ['a', 'c', 'b']);
      moved = await store.reorderPlaylist('pl_order', 2, 1);
      expect(moved.trackIds, ['a', 'b', 'c']);

      moved = await store.reorderPlaylist('pl_order', -5, 999);
      expect(moved.trackIds, ['b', 'c', 'a']);
      expect(moved.updatedAt, greaterThan(8));
      expect(store.changes.value, baseline + 5);

      await box.put(
        'playlist:favorites',
        MusicPlaylist(
          id: 'favorites',
          name: '',
          trackIds: const ['x', 'y'],
          createdAt: 1,
          updatedAt: 2,
          builtIn: true,
        ).toMap(),
      );
      final favoritesMoved = await store.reorderPlaylist('favorites', 0, 2);
      expect(favoritesMoved.id, 'favorites');
      expect(favoritesMoved.name, '');
      expect(favoritesMoved.builtIn, isTrue);
      expect(favoritesMoved.trackIds, ['y', 'x']);
      expect(store.changes.value, baseline + 6);
    },
  );

  test(
    'toggleFavorite toggles membership, ignores unknown tracks, and repairs missing favorites',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final t1 = await importOne('01 - 收藏.mp3', [1, 2, 3, 4]);
      final t2 = await importOne('02 - 收藏2.mp3', [5, 6, 7, 8]);
      final baseline = store.changes.value;
      expect(store.isFavorite(t1.id), isFalse);

      final on = await store.toggleFavorite(t1.id);
      expect(on, isTrue);
      expect(store.isFavorite(t1.id), isTrue);
      expect(store.changes.value, baseline + 1);
      final favoritesRaw = box.get('playlist:favorites') as Map;
      expect(favoritesRaw['id'], 'favorites');
      expect(favoritesRaw['name'], '');
      expect(favoritesRaw['trackIds'], [t1.id]);
      expect(favoritesRaw['builtIn'], true);
      expect(favoritesRaw['createdAt'], greaterThan(0));
      expect(favoritesRaw['updatedAt'], greaterThan(0));

      final sentinelRaw = MusicPlaylist(
        id: 'favorites',
        name: '',
        trackIds: [t1.id],
        createdAt: 10,
        updatedAt: 20,
        builtIn: true,
      ).toMap();
      await box.put('playlist:favorites', sentinelRaw);
      expect(await store.toggleFavorite('music_missing'), isFalse);
      expect(await store.toggleFavorite(''), isFalse);
      expect(await store.toggleFavorite('   '), isFalse);
      expect(box.get('playlist:favorites'), sentinelRaw);
      expect(store.changes.value, baseline + 1);

      final on2 = await store.toggleFavorite(t2.id);
      expect(on2, isTrue);
      expect(store.isFavorite(t1.id), isTrue);
      expect(store.isFavorite(t2.id), isTrue);
      expect(store.playlistById('favorites')!.trackIds, [t1.id, t2.id]);
      expect(store.changes.value, baseline + 2);

      final off = await store.toggleFavorite(t1.id);
      expect(off, isFalse);
      expect(store.isFavorite(t1.id), isFalse);
      expect(store.isFavorite(t2.id), isTrue);
      expect(store.playlistById('favorites')!.trackIds, [t2.id]);
      expect(store.changes.value, baseline + 3);

      await box.delete('playlist:favorites');
      expect(await store.toggleFavorite('music_missing'), isFalse);
      expect(box.get('playlist:favorites'), isNull);
      expect(store.changes.value, baseline + 3);

      final restored = await store.toggleFavorite(t1.id);
      expect(restored, isTrue);
      expect(box.get('playlist:favorites'), isA<Map>());
      final restoredRaw = box.get('playlist:favorites') as Map;
      expect(restoredRaw['id'], 'favorites');
      expect(restoredRaw['name'], '');
      expect(restoredRaw['builtIn'], true);
      expect(restoredRaw['trackIds'], [t1.id]);
      expect(restoredRaw['createdAt'], greaterThan(0));
      expect(restoredRaw['updatedAt'], greaterThan(0));
      expect(store.isFavorite(t1.id), isTrue);
      expect(store.changes.value, baseline + 4);

      await box.put('playlist:favorites', 'corrupt');
      final repaired = await store.toggleFavorite(t2.id);
      expect(repaired, isTrue);
      expect(store.playlistById('favorites')!.trackIds, [t2.id]);
      expect(store.changes.value, baseline + 5);
    },
  );

  test(
    'remove purges the track from favorites and every user playlist',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final t1 = await importOne('01 - 删除.mp3', [1, 2, 3, 4]);
      final t2 = await importOne('02 - 保留.mp3', [5, 6, 7, 8]);
      final t3 = await importOne('03 - 保留2.mp3', [9, 10, 11, 12]);
      expect(await store.toggleFavorite(t1.id), isTrue);
      expect(await store.toggleFavorite(t2.id), isTrue);
      final p1 = await store.createPlaylist('歌单一');
      final p2 = await store.createPlaylist('歌单二');
      final p3 = await store.createPlaylist('歌单三');
      await store.addTracksToPlaylist(p1.id, [t1.id, t2.id]);
      await store.addTracksToPlaylist(p2.id, [t3.id, t1.id]);
      await store.addTracksToPlaylist(p3.id, [t2.id]);
      await box.put('playlist:bad_corrupt', 'corrupt');
      await box.put('playlist:bad_map', {
        'name': 'no id',
        'trackIds': [t1.id],
      });
      Future<void> patchUpdatedAt(String key, int updatedAt) async {
        final raw = Map<String, dynamic>.from(box.get(key) as Map);
        raw['updatedAt'] = updatedAt;
        await box.put(key, raw);
      }

      await patchUpdatedAt('playlist:${p1.id}', 501);
      await patchUpdatedAt('playlist:${p2.id}', 502);
      await patchUpdatedAt('playlist:${p3.id}', 503);
      await patchUpdatedAt('playlist:favorites', 504);
      final baseline = store.changes.value;

      await store.remove(t1);
      expect(store.changes.value, baseline + 1);
      expect(store.trackById(t1.id), isNull);
      expect(File(t1.filePath).existsSync(), isFalse);
      expect(store.trackById(t2.id), isNotNull);
      expect(store.trackById(t3.id), isNotNull);

      final favoritesRaw = box.get('playlist:favorites') as Map;
      expect(favoritesRaw['id'], 'favorites');
      expect(favoritesRaw['name'], '');
      expect(favoritesRaw['builtIn'], true);
      expect(favoritesRaw['trackIds'], [t2.id]);
      expect(favoritesRaw['updatedAt'], greaterThan(504));
      expect(favoritesRaw['createdAt'], isA<int>());
      expect(store.isFavorite(t1.id), isFalse);
      expect(store.isFavorite(t2.id), isTrue);

      final p1Raw = box.get('playlist:${p1.id}') as Map;
      expect(p1Raw['trackIds'], [t2.id]);
      expect(p1Raw['updatedAt'], greaterThan(501));
      expect(p1Raw['name'], '歌单一');
      expect(p1Raw['builtIn'], false);
      final p2Raw = box.get('playlist:${p2.id}') as Map;
      expect(p2Raw['trackIds'], [t3.id]);
      expect(p2Raw['updatedAt'], greaterThan(502));
      final p3Raw = box.get('playlist:${p3.id}') as Map;
      expect(p3Raw['trackIds'], [t2.id]);
      expect(p3Raw['updatedAt'], 503);
      expect(box.get('playlist:bad_corrupt'), 'corrupt');
      expect(box.get('playlist:bad_map'), {
        'name': 'no id',
        'trackIds': [t1.id],
      });
      final remaining = store.playlists();
      expect(remaining, hasLength(4));
      expect(remaining.first.id, 'favorites');
      expect(remaining.skip(1).map((playlist) => playlist.id).toSet(), {
        p1.id,
        p2.id,
        p3.id,
      });
      expect(store.trackById(t2.id)!.filePath, t2.filePath);

      final beforeSecond = store.changes.value;
      await store.remove(t2);
      expect(store.changes.value, beforeSecond + 1);
      expect(box.get('playlist:favorites'), isA<Map>());
      expect(store.playlistById('favorites')!.trackIds, isEmpty);
      expect(box.get('playlist:${p1.id}'), isA<Map>());
      expect(store.playlistById(p1.id)!.trackIds, isEmpty);
      expect(box.get('playlist:${p2.id}'), isA<Map>());
      expect(store.playlistById(p2.id)!.trackIds, [t3.id]);
      expect(box.get('playlist:${p3.id}'), isA<Map>());
      expect(store.playlistById(p3.id)!.trackIds, isEmpty);
    },
  );

  test(
    'remove keeps playlist references when the music directory cannot be resolved',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final trackMap = <String, dynamic>{
        'id': 'music_x',
        'title': 'X',
        'filePath': p.join(temp.path, 'music', 'music_x.mp3'),
        'sourceName': 'x.mp3',
        'sizeBytes': 4,
        'addedAt': 1,
      };
      final favorites = MusicPlaylist(
        id: 'favorites',
        name: '',
        trackIds: const ['music_x'],
        createdAt: 1,
        updatedAt: 2,
        builtIn: true,
      );
      final user = MusicPlaylist(
        id: 'pl_keep',
        name: '保留',
        trackIds: const ['music_x'],
        createdAt: 3,
        updatedAt: 4,
      );
      await box.put('track:music_x', trackMap);
      await box.put('playlist:favorites', favorites.toMap());
      await box.put('playlist:pl_keep', user.toMap());
      final failing = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async =>
            throw const FileSystemException('unavailable'),
      );
      await failing.warmUp();
      expect(failing.isReady, isTrue);
      final track = MusicTrack.fromMap(trackMap)!;
      await expectLater(
        failing.remove(track),
        throwsA(isA<FileSystemException>()),
      );
      expect(failing.changes.value, 0);
      expect(box.get('track:music_x'), trackMap);
      expect(box.get('playlist:favorites'), favorites.toMap());
      expect(box.get('playlist:pl_keep'), user.toMap());
      expect(failing.isFavorite('music_x'), isTrue);
      expect(failing.playlistById('pl_keep')!.trackIds, ['music_x']);
    },
  );

  test(
    'remove does not purge playlists when audio file deletion fails',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final track = await importOne('01 - 锁定.mp3', [1, 2, 3, 4]);
      expect(await store.toggleFavorite(track.id), isTrue);
      final playlist = await store.createPlaylist('保留引用');
      await store.addTracksToPlaylist(playlist.id, [track.id]);
      final baseline = store.changes.value;
      final favoritesRawBefore = box.get('playlist:favorites');
      final playlistRawBefore = box.get('playlist:${playlist.id}');

      final lock = await _lockAudioFile(track.filePath);
      if (lock) {
        try {
          await expectLater(
            store.remove(track),
            throwsA(isA<FileSystemException>()),
          );
          expect(store.changes.value, baseline);
          expect(store.trackById(track.id), isNotNull);
          expect(File(track.filePath).existsSync(), isTrue);
          expect(box.get('playlist:favorites'), favoritesRawBefore);
          expect(box.get('playlist:${playlist.id}'), playlistRawBefore);
          expect(store.isFavorite(track.id), isTrue);
          expect(store.playlistById(playlist.id)!.trackIds, [track.id]);
        } finally {
          await _unlockAudioFile(track.filePath);
        }
        await store.remove(track);
        expect(store.changes.value, baseline + 1);
        expect(store.trackById(track.id), isNull);
        expect(store.isFavorite(track.id), isFalse);
        expect(store.playlistById(playlist.id)!.trackIds, isEmpty);
      }
    },
    skip: !Platform.isWindows ? '仅 Windows 用只读属性模拟删除失败' : false,
  );

  test('remove continues when purging one playlist fails', () async {
    final hive = _FailKeyPutHive('playlist:pl_fail');
    final failing = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await failing.warmUp();
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    final trackMap = <String, dynamic>{
      'id': 'music_fail',
      'title': '失败',
      'filePath': p.join(temp.path, 'music', 'music_fail.mp3'),
      'sourceName': 'fail.mp3',
      'sizeBytes': 4,
      'addedAt': 1,
    };
    await box.put('track:music_fail', trackMap);
    await box.put(
      'playlist:favorites',
      MusicPlaylist(
        id: 'favorites',
        name: '',
        trackIds: const ['music_fail'],
        createdAt: 1,
        updatedAt: 2,
        builtIn: true,
      ).toMap(),
    );
    await box.put(
      'playlist:pl_fail',
      MusicPlaylist(
        id: 'pl_fail',
        name: '失败歌单',
        trackIds: const ['music_fail'],
        createdAt: 3,
        updatedAt: 4,
      ).toMap(),
    );
    await box.put(
      'playlist:pl_ok',
      MusicPlaylist(
        id: 'pl_ok',
        name: '正常歌单',
        trackIds: const ['music_fail'],
        createdAt: 5,
        updatedAt: 6,
      ).toMap(),
    );
    final track = MusicTrack.fromMap(trackMap)!;
    await failing.remove(track);
    expect(failing.changes.value, 1);
    expect(box.get('track:music_fail'), isNull);
    expect(failing.isFavorite('music_fail'), isFalse);
    expect(failing.playlistById('pl_ok')!.trackIds, isEmpty);
    expect(failing.playlistById('pl_fail')!.trackIds, ['music_fail']);
    expect(failing.playlistById('pl_fail')!.updatedAt, 4);
  });

  test(
    'concurrent playlist writes and imports serialize without losing data',
    () async {
      final importFuture = store.importSources([
        source('01 - 并发A.mp3', [1, 2, 3, 4]),
        source('02 - 并发B.mp3', [5, 6, 7, 8]),
      ]);
      final aFuture = store.createPlaylist('并发 A');
      final bFuture = store.createPlaylist('并发 B');
      final cFuture = store.createPlaylist('并发 C');
      final results = await Future.wait<dynamic>([
        importFuture,
        aFuture,
        bFuture,
        cFuture,
      ]);
      final importResult = results[0] as MusicImportResult;
      final a = results[1] as MusicPlaylist;
      final b = results[2] as MusicPlaylist;
      final c = results[3] as MusicPlaylist;
      expect((importResult.imported, importResult.skipped), (2, 0));
      final ids = {a.id, b.id, c.id};
      expect(ids, hasLength(3));
      expect(ids.every((id) => id.startsWith('pl_')), isTrue);
      expect(store.changes.value, 4);
      expect(store.tracks(), hasLength(2));
      expect(store.playlists().map((playlist) => playlist.id).toSet(), {
        'favorites',
        ...ids,
      });

      final tracks = store.tracks();
      final t1 = tracks.first;
      final t2 = tracks.last;
      await store.addTracksToPlaylist(a.id, [t1.id]);
      final before = store.changes.value;
      final toggleFuture = store.toggleFavorite(t2.id);
      final addFuture = store.addTracksToPlaylist(a.id, [t2.id]);
      final renameFuture = store.renamePlaylist(a.id, '并发改名');
      final noopFuture = store.removeTrackFromPlaylist(b.id, 'missing');
      final createFuture = store.createPlaylist('并发 D');
      expect(await toggleFuture, isTrue);
      final updatedA = await addFuture;
      await renameFuture;
      await noopFuture;
      final d = await createFuture;
      expect(updatedA.trackIds, [t1.id, t2.id]);
      expect(store.changes.value, before + 4);
      final finalA = store.playlistById(a.id)!;
      expect(finalA.name, '并发改名');
      expect(finalA.trackIds, [t1.id, t2.id]);
      expect(store.isFavorite(t2.id), isTrue);
      expect(store.playlistById(b.id)!.name, '并发 B');
      expect(store.playlistById(c.id)!.name, '并发 C');
      expect(store.playlistById(d.id)!.name, '并发 D');
    },
  );

  test('playlist write failures propagate without bumping changes', () async {
    final hive = _FailPutHive();
    final failing = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await failing.warmUp();
    final imported = await failing.importSources([
      source('01 - 写失败.mp3', [1, 2, 3, 4]),
    ]);
    expect((imported.imported, imported.skipped), (1, 0));
    final track = failing.tracks().single;
    final before = failing.changes.value;
    hive.failPut = true;
    await expectLater(failing.createPlaylist('失败'), throwsA(isA<HiveError>()));
    await expectLater(
      failing.toggleFavorite(track.id),
      throwsA(isA<HiveError>()),
    );
    await expectLater(
      failing.addTracksToPlaylist(MusicLibraryStore.favoritesPlaylistId, [
        track.id,
      ]),
      throwsA(isA<HiveError>()),
    );
    expect(failing.changes.value, before);
    expect(failing.playlists().single.id, 'favorites');
    expect(failing.playlists().single.isEmpty, isTrue);
    expect(failing.isFavorite(track.id), isFalse);
    expect(failing.trackById(track.id), isNotNull);
    hive.failPut = false;
    final created = await failing.createPlaylist('恢复');
    expect(failing.playlistById(created.id)!.name, '恢复');
    expect(failing.changes.value, before + 1);
  });

  test(
    'state:equalizer round-trips without bumping changes or touching other records',
    () async {
      final track = await importOne('01 - 均衡.mp3');
      await store.savePlaybackState(
        const MusicPlaybackState(
          queueIds: ['music_a'],
          index: 2,
          positionMs: 1500,
        ),
      );
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [506, 48, 64, 460, 525],
      };

      await store.saveEqualizerConfig(config);

      expect(box.get('state:equalizer'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_a']);
      expect(playback?.index, 2);
      expect(playback?.positionMs, 1500);
      expect(store.trackById(track.id), isNotNull);
      expect(store.changes.value, changesBefore);

      final read = store.equalizerConfig();
      expect(read, config);
      read!['enabled'] = false;
      (read['levelsMb'] as List).add(999);
      expect(store.equalizerConfig(), config);
    },
  );

  test('equalizerConfig tolerates missing and corrupt records', () async {
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    expect(store.equalizerConfig(), isNull);
    for (final raw in <Object?>[
      'oops',
      42,
      [1, 2],
      true,
    ]) {
      await box.put('state:equalizer', raw);
      expect(store.equalizerConfig(), isNull, reason: '$raw');
    }
    await box.put('state:equalizer', {
      'enabled': true,
      'presetId': 'bass',
      'levelsMb': [1],
    });
    expect(store.equalizerConfig(), {
      'enabled': true,
      'presetId': 'bass',
      'levelsMb': [1],
    });
    await box.delete('state:equalizer');
    expect(store.equalizerConfig(), isNull);
  });

  test(
    'saveEqualizerConfig throws StateError when the box is unavailable',
    () async {
      final unavailable = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      expect(unavailable.equalizerConfig(), isNull);
      await expectLater(
        unavailable.saveEqualizerConfig({
          'enabled': true,
          'presetId': 'flat',
          'levelsMb': [],
        }),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '音乐库存储不可用',
          ),
        ),
      );
    },
  );

  test(
    'saveEqualizerConfig propagates put failures without bumping changes',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      await failing.saveEqualizerConfig({
        'enabled': false,
        'presetId': 'flat',
        'levelsMb': [],
      });
      expect(failing.changes.value, 0);
      hive.failPut = true;
      await expectLater(
        failing.saveEqualizerConfig({
          'enabled': true,
          'presetId': 'rock',
          'levelsMb': [1],
        }),
        throwsA(isA<HiveError>()),
      );
      expect(failing.changes.value, 0);
      expect(failing.equalizerConfig(), {
        'enabled': false,
        'presetId': 'flat',
        'levelsMb': [],
      });
      hive.failPut = false;
      await failing.saveEqualizerConfig({
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [1],
      });
      expect(failing.equalizerConfig(), {
        'enabled': true,
        'presetId': 'rock',
        'levelsMb': [1],
      });
    },
  );

  test(
    'state:lyrics_style round-trips without bumping changes or touching other records',
    () async {
      final track = await importOne('01 - 歌词样式.mp3');
      await store.savePlaybackState(
        const MusicPlaybackState(
          queueIds: ['music_a'],
          index: 1,
          positionMs: 2300,
        ),
      );
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{
        'fontSize': 'large',
        'baseColor': 'pink',
        'highlightColor': 'cyan',
        'karaokeGradient': false,
      };

      await store.saveLyricsStyleConfig(config);

      expect(box.get('state:lyrics_style'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_a']);
      expect(playback?.index, 1);
      expect(playback?.positionMs, 2300);
      expect(store.trackById(track.id), isNotNull);
      expect(box.get('state:player_background'), isNull);
      expect(store.changes.value, changesBefore);

      final read = store.lyricsStyleConfig();
      expect(read, config);
      read!['fontSize'] = 'small';
      expect(store.lyricsStyleConfig(), config);
    },
  );

  test(
    'state:player_background round-trips without bumping changes or touching other records',
    () async {
      final track = await importOne('01 - 播放背景.mp3');
      await store.savePlaybackState(
        const MusicPlaybackState(
          queueIds: ['music_b'],
          index: 0,
          positionMs: 400,
        ),
      );
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{
        'kind': 'custom',
        'presetId': 'aurora',
        'customPath': '/data/music/backgrounds/bg_1.png',
      };

      await store.savePlayerBackgroundConfig(config);

      expect(box.get('state:player_background'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_b']);
      expect(playback?.index, 0);
      expect(playback?.positionMs, 400);
      expect(store.trackById(track.id), isNotNull);
      expect(box.get('state:lyrics_style'), isNull);
      expect(store.changes.value, changesBefore);

      final read = store.playerBackgroundConfig();
      expect(read, config);
      read!['customPath'] = '/changed.png';
      expect(store.playerBackgroundConfig(), config);
    },
  );

  test(
    'state:desktop_lyrics round-trips without bumping changes or touching other records',
    () async {
      final track = await importOne('01 - 桌面歌词.mp3');
      await store.savePlaybackState(
        const MusicPlaybackState(
          queueIds: ['music_c'],
          index: 2,
          positionMs: 900,
        ),
      );
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{'enabled': true};

      await store.saveDesktopLyricsConfig(config);

      expect(box.get('state:desktop_lyrics'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_c']);
      expect(playback?.index, 2);
      expect(playback?.positionMs, 900);
      expect(store.trackById(track.id), isNotNull);
      expect(box.get('state:lyrics_style'), isNull);
      expect(box.get('state:player_background'), isNull);
      expect(store.changes.value, changesBefore);

      final read = store.desktopLyricsConfig();
      expect(read, config);
      read!['enabled'] = false;
      expect(store.desktopLyricsConfig(), config);
    },
  );

  test(
    'desktopLyricsConfig tolerates corrupt records and unavailable boxes',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(store.desktopLyricsConfig(), isNull);
      for (final raw in <Object?>[
        'oops',
        42,
        [1, 2],
        true,
      ]) {
        await box.put('state:desktop_lyrics', raw);
        expect(store.desktopLyricsConfig(), isNull, reason: '$raw');
      }
      await box.delete('state:desktop_lyrics');
      final unavailable = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      expect(unavailable.desktopLyricsConfig(), isNull);
      await expectLater(
        unavailable.saveDesktopLyricsConfig({'enabled': true}),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '音乐库存储不可用',
          ),
        ),
      );
    },
  );

  test(
    'appearance config getters tolerate missing and corrupt records and copy lists',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(store.lyricsStyleConfig(), isNull);
      expect(store.playerBackgroundConfig(), isNull);
      for (final key in const [
        'state:lyrics_style',
        'state:player_background',
      ]) {
        for (final raw in <Object?>[
          'oops',
          42,
          [1, 2],
          true,
        ]) {
          await box.put(key, raw);
          final read = key == 'state:lyrics_style'
              ? store.lyricsStyleConfig()
              : store.playerBackgroundConfig();
          expect(read, isNull, reason: '$key=$raw');
        }
        await box.delete(key);
        final read = key == 'state:lyrics_style'
            ? store.lyricsStyleConfig()
            : store.playerBackgroundConfig();
        expect(read, isNull, reason: '$key deleted');
      }

      await store.saveLyricsStyleConfig({
        'fontSize': 'small',
        'extra': [1, 2],
      });
      final style = store.lyricsStyleConfig()!;
      expect(style, {
        'fontSize': 'small',
        'extra': [1, 2],
      });
      (style['extra'] as List).add(3);
      style['fontSize'] = 'large';
      expect(store.lyricsStyleConfig(), {
        'fontSize': 'small',
        'extra': [1, 2],
      });

      await store.savePlayerBackgroundConfig({
        'kind': 'cover',
        'tags': ['a'],
      });
      final background = store.playerBackgroundConfig()!;
      expect(background, {
        'kind': 'cover',
        'tags': ['a'],
      });
      (background['tags'] as List).add('b');
      expect(store.playerBackgroundConfig(), {
        'kind': 'cover',
        'tags': ['a'],
      });
    },
  );

  test(
    'appearance configs return null and saves throw StateError when box is unavailable',
    () async {
      final unavailable = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      expect(unavailable.lyricsStyleConfig(), isNull);
      expect(unavailable.playerBackgroundConfig(), isNull);
      for (final save in <Future<void> Function(Map<String, dynamic>)>[
        unavailable.saveLyricsStyleConfig,
        unavailable.savePlayerBackgroundConfig,
      ]) {
        await expectLater(
          save({'kind': 'preset', 'presetId': 'aurora'}),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '音乐库存储不可用',
            ),
          ),
        );
      }
    },
  );

  test(
    'state:spectrum_style round-trips without bumping changes or touching other records',
    () async {
      final track = await importOne('01 - 频谱样式.mp3');
      await store.savePlaybackState(
        const MusicPlaybackState(
          queueIds: ['music_spectrum'],
          index: 1,
          positionMs: 1200,
        ),
      );
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      final config = <String, dynamic>{
        'form': 'radialAurora',
        'colorMode': 'cover',
        'tags': ['a', 'b'],
      };

      await store.saveSpectrumStyleConfig(config);

      expect(box.get('state:spectrum_style'), config);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      final playback = await store.playbackState();
      expect(playback?.queueIds, ['music_spectrum']);
      expect(playback?.index, 1);
      expect(playback?.positionMs, 1200);
      expect(store.trackById(track.id), isNotNull);
      expect(box.get('state:lyrics_style'), isNull);
      expect(box.get('state:player_background'), isNull);
      expect(box.get('state:desktop_lyrics'), isNull);
      expect(store.changes.value, changesBefore);

      final read = store.spectrumStyleConfig();
      expect(read, config);
      read!['form'] = 'neonBars';
      (read['tags'] as List).add('c');
      expect(store.spectrumStyleConfig(), config);
    },
  );

  test(
    'spectrumStyleConfig tolerates corrupt records and unavailable boxes',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      expect(store.spectrumStyleConfig(), isNull);
      for (final raw in <Object?>[
        'oops',
        42,
        [1, 2],
        true,
      ]) {
        await box.put('state:spectrum_style', raw);
        expect(store.spectrumStyleConfig(), isNull, reason: '$raw');
      }
      await box.put('state:spectrum_style', {
        'form': 'flowWave',
        'colorMode': 'aurora',
      });
      expect(store.spectrumStyleConfig(), {
        'form': 'flowWave',
        'colorMode': 'aurora',
      });
      await box.delete('state:spectrum_style');

      final unavailable = MusicLibraryStore(
        hive: _BrokenHive(),
        directoryResolver: () async => temp,
      );
      expect(unavailable.spectrumStyleConfig(), isNull);
      await expectLater(
        unavailable.saveSpectrumStyleConfig({
          'form': 'dotMatrix',
          'colorMode': 'theme',
        }),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '音乐库存储不可用',
          ),
        ),
      );

      final putHive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: putHive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      await failing.saveSpectrumStyleConfig({'form': 'flowWave'});
      expect(failing.changes.value, 0);
      putHive.failPut = true;
      await expectLater(
        failing.saveSpectrumStyleConfig({'form': 'neonBars'}),
        throwsA(isA<HiveError>()),
      );
      expect(failing.changes.value, 0);
      expect(failing.spectrumStyleConfig(), {'form': 'flowWave'});
    },
  );

  test(
    'saveLyricsStyleConfig propagates put failures without bumping changes',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      await failing.saveLyricsStyleConfig({'fontSize': 'small'});
      expect(failing.changes.value, 0);
      hive.failPut = true;
      await expectLater(
        failing.saveLyricsStyleConfig({'fontSize': 'large'}),
        throwsA(isA<HiveError>()),
      );
      expect(failing.changes.value, 0);
      expect(failing.lyricsStyleConfig(), {'fontSize': 'small'});
      hive.failPut = false;
      await failing.saveLyricsStyleConfig({'fontSize': 'large'});
      expect(failing.lyricsStyleConfig(), {'fontSize': 'large'});
      expect(failing.changes.value, 0);
    },
  );

  test(
    'savePlayerBackgroundConfig propagates put failures without bumping changes',
    () async {
      final hive = _FailPutHive();
      final failing = MusicLibraryStore(
        hive: hive,
        directoryResolver: () async => temp,
      );
      await failing.warmUp();
      await failing.savePlayerBackgroundConfig({
        'kind': 'preset',
        'presetId': 'aurora',
      });
      expect(failing.changes.value, 0);
      hive.failPut = true;
      await expectLater(
        failing.savePlayerBackgroundConfig({
          'kind': 'preset',
          'presetId': 'dusk',
        }),
        throwsA(isA<HiveError>()),
      );
      expect(failing.changes.value, 0);
      expect(failing.playerBackgroundConfig(), {
        'kind': 'preset',
        'presetId': 'aurora',
      });
      hive.failPut = false;
      await failing.savePlayerBackgroundConfig({
        'kind': 'preset',
        'presetId': 'dusk',
      });
      expect(failing.playerBackgroundConfig(), {
        'kind': 'preset',
        'presetId': 'dusk',
      });
      expect(failing.changes.value, 0);
    },
  );

  test('appearance config saves serialize behind earlier operations', () async {
    final hive = _PausingHive();
    final local = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await local.warmUp();
    final schemaBefore = Hive.box<dynamic>(
      MusicLibraryStore.boxName,
    ).get('meta:schemaVersion');
    hive.armPut();
    final first = local.saveLyricsStyleConfig({'fontSize': 'large'});
    await hive.started!.future.timeout(const Duration(seconds: 5));
    final second = local.savePlayerBackgroundConfig({
      'kind': 'preset',
      'presetId': 'ocean',
    });
    await Future<void>.delayed(Duration.zero);
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    expect(box.get('state:lyrics_style'), isNull);
    expect(box.get('state:player_background'), isNull);
    hive.release!.complete();
    await first.timeout(const Duration(seconds: 5));
    await second.timeout(const Duration(seconds: 5));
    expect(local.lyricsStyleConfig(), {'fontSize': 'large'});
    expect(local.playerBackgroundConfig(), {
      'kind': 'preset',
      'presetId': 'ocean',
    });
    expect(local.changes.value, 0);
    expect(box.get('meta:schemaVersion'), schemaBefore);
  });

  test(
    'saveBackgroundImage rejects extensions outside the whitelist',
    () async {
      final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
      for (final extension in const [
        '',
        'jpg ',
        'JPG',
        'PNG',
        'GIF',
        'BMP',
        'heic',
        'txt',
        '.jpg',
        'jpeg2',
      ]) {
        await expectLater(
          store.saveBackgroundImage(const [1, 2, 3], extension),
          throwsArgumentError,
          reason: extension,
        );
      }
      expect(backgrounds.existsSync(), isFalse);
      expect(store.changes.value, 0);
    },
  );

  test('saveBackgroundImage enforces the 1 byte..8 MiB bounds', () async {
    await expectLater(
      store.saveBackgroundImage(const <int>[], 'png'),
      throwsArgumentError,
    );
    await expectLater(
      store.saveBackgroundImage(
        List<int>.filled(8 * 1024 * 1024 + 1, 1),
        'png',
      ),
      throwsArgumentError,
    );
    final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
    expect(backgrounds.existsSync(), isFalse);

    final minPath = await store.saveBackgroundImage(const [7], 'png');
    expect(minPath, isNotNull);
    expect(File(minPath!).lengthSync(), 1);
    expect(File(minPath).readAsBytesSync(), [7]);

    final maxBytes = List<int>.filled(8 * 1024 * 1024, 5);
    final maxPath = await store.saveBackgroundImage(maxBytes, 'webp');
    expect(maxPath, isNotNull);
    expect(File(maxPath!).lengthSync(), 8 * 1024 * 1024);
    final read = File(maxPath).readAsBytesSync();
    expect(read.first, 5);
    expect(read.last, 5);
  });

  test(
    'saveBackgroundImage writes into music/backgrounds with the expected name',
    () async {
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      final schemaBefore = box.get('meta:schemaVersion');
      final changesBefore = store.changes.value;
      const bytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];

      final path = await store.saveBackgroundImage(bytes, 'jpeg');

      expect(path, isNotNull);
      expect(p.isAbsolute(path!), isTrue);
      final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
      expect(backgrounds.existsSync(), isTrue);
      expect(backgrounds.listSync().whereType<File>().single.path, path);
      expect(p.dirname(path), backgrounds.path);
      expect(p.basename(path), matches(RegExp(r'^bg_\d+_[0-9a-f]+\.jpeg$')));
      expect(File(path).readAsBytesSync(), bytes);
      expect(store.changes.value, changesBefore);
      expect(box.get('meta:schemaVersion'), schemaBefore);
      expect(box.get('state:player_background'), isNull);
    },
  );

  test(
    'saveBackgroundImage accepts all whitelisted extensions with unique names',
    () async {
      final paths = <String>{};
      for (final extension in const [
        'jpg',
        'jpeg',
        'png',
        'webp',
        'gif',
        'bmp',
      ]) {
        final bytes = <int>[extension.length, 9, 8];
        final first = await store.saveBackgroundImage(bytes, extension);
        final second = await store.saveBackgroundImage(bytes, extension);
        expect(first, isNotNull);
        expect(second, isNotNull);
        expect(first, isNot(second));
        expect(p.extension(first!), '.$extension');
        expect(p.extension(second!), '.$extension');
        expect(File(first).readAsBytesSync(), bytes);
        expect(File(second).readAsBytesSync(), bytes);
        paths
          ..add(first)
          ..add(second);
      }
      expect(paths.length, 12);
      final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
      expect(backgrounds.listSync().whereType<File>().length, 12);
    },
  );

  test('saveBackgroundImage serializes behind earlier operations', () async {
    final hive = _PausingHive();
    final local = MusicLibraryStore(
      hive: hive,
      directoryResolver: () async => temp,
    );
    await local.warmUp();
    final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
    final schemaBefore = box.get('meta:schemaVersion');
    hive.armPut();
    final first = local.saveLyricsStyleConfig({'fontSize': 'large'});
    await hive.started!.future.timeout(const Duration(seconds: 5));
    final imageFuture = local.saveBackgroundImage(const [1, 2, 3], 'png');
    await Future<void>.delayed(Duration.zero);
    final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
    expect(backgrounds.existsSync(), isFalse);
    hive.release!.complete();
    await first.timeout(const Duration(seconds: 5));
    final path = await imageFuture.timeout(const Duration(seconds: 5));
    expect(path, isNotNull);
    expect(File(path!).readAsBytesSync(), const [1, 2, 3]);
    expect(local.changes.value, 0);
    expect(local.lyricsStyleConfig(), {'fontSize': 'large'});
    expect(box.get('meta:schemaVersion'), schemaBefore);
  });

  test(
    'deleteBackgroundImage deletes only managed files inside music/backgrounds',
    () async {
      final backgrounds = Directory(p.join(temp.path, 'music', 'backgrounds'));
      final managed = await store.saveBackgroundImage(const [1, 2, 3], 'png');
      expect(managed, isNotNull);
      final managedFile = File(managed!);
      expect(await store.deleteBackgroundImage(managed), isTrue);
      expect(managedFile.existsSync(), isFalse);
      expect(await store.deleteBackgroundImage(managed), isFalse);

      backgrounds.createSync(recursive: true);
      final plain = File(p.join(backgrounds.path, 'cover.png'))
        ..writeAsBytesSync(const [1]);
      expect(await store.deleteBackgroundImage(plain.path), isFalse);
      expect(plain.existsSync(), isTrue);

      final outside = File(p.join(temp.path, 'bg_outside.png'))
        ..writeAsBytesSync(const [1]);
      expect(await store.deleteBackgroundImage(outside.path), isFalse);
      expect(outside.existsSync(), isTrue);

      final siblingDir = Directory(p.join(temp.path, 'music', 'other'))
        ..createSync(recursive: true);
      final sibling = File(p.join(siblingDir.path, 'bg_sibling.png'))
        ..writeAsBytesSync(const [1]);
      expect(await store.deleteBackgroundImage(sibling.path), isFalse);
      expect(sibling.existsSync(), isTrue);

      final traversal = p.join(backgrounds.path, '..', 'bg_traversal.png');
      final traversalFile = File(p.normalize(traversal))
        ..writeAsBytesSync(const [1]);
      expect(await store.deleteBackgroundImage(traversal), isFalse);
      expect(traversalFile.existsSync(), isTrue);

      expect(await store.deleteBackgroundImage(''), isFalse);
      expect(
        await store.deleteBackgroundImage(
          p.join('music', 'backgrounds', 'bg_1.png'),
        ),
        isFalse,
      );
    },
  );

  test(
    'deleteBackgroundImage never throws when the directory is unavailable',
    () async {
      final failing = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async =>
            throw const FileSystemException('missing directory'),
      );
      await failing.warmUp();
      final candidate = p.join(temp.path, 'music', 'backgrounds', 'bg_1.png');
      expect(await failing.deleteBackgroundImage(candidate), isFalse);
    },
  );

  test('saveBackgroundImage rethrows directory failures unchanged', () async {
    final sentinel = FileSystemException('resolver failed');
    final failing = MusicLibraryStore(
      hive: Hive,
      directoryResolver: () async => throw sentinel,
    );
    await expectLater(
      failing.saveBackgroundImage(const [1, 2, 3], 'png'),
      throwsA(same(sentinel)),
    );

    // `music` 路径被同名文件占用时目录创建失败，异常原样抛出。
    File(p.join(temp.path, 'music')).writeAsStringSync('blocked');
    await expectLater(
      store.saveBackgroundImage(const [1, 2, 3], 'png'),
      throwsA(isA<FileSystemException>()),
    );
  });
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

/// Hive double whose openBox always fails, simulating unavailable storage.
class _FailOpenHive extends Fake implements HiveInterface {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      return Future<Box<dynamic>>.error(HiveError('box unavailable'));
    }
    return super.noSuchMethod(invocation);
  }
}

/// Delegates to the real Hive box, but fails `put` for one specific key.
class _FailKeyPutHive extends Fake implements HiveInterface {
  _FailKeyPutHive(this.failKey);

  final String failKey;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #openBox) {
      final name = invocation.positionalArguments.first as String;
      return Hive.openBox<dynamic>(
        name,
      ).then((inner) => _FailKeyPutBox(inner, failKey));
    }
    return super.noSuchMethod(invocation);
  }
}

class _FailKeyPutBox extends Fake implements Box<dynamic> {
  _FailKeyPutBox(this._inner, this._failKey);

  final Box<dynamic> _inner;
  final String _failKey;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<void> put(dynamic key, dynamic value) {
    if (key == _failKey) {
      return Future<void>.error(HiveError('simulated put failure'));
    }
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);
}
