import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_lyrics_store.dart';

const String _sampleLrc = '[ti:晴天]\n[00:01.00]故事的小黄花\n[00:05.50]从出生那年就飘着\n';

void main() {
  late Directory temp;
  late MusicLibraryStore library;
  late MusicLyricsStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-music-lyrics-store-');
    Hive.init(temp.path);
    library = MusicLibraryStore(
      hive: Hive,
      directoryResolver: () async => temp,
    );
    await library.warmUp();
    store = MusicLyricsStore(library: library);
  });

  tearDown(() async {
    store.dispose();
    await Hive.close();
    try {
      await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
    } catch (_) {}
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  Future<MusicTrack> importTrack(String name) async {
    final sources = Directory(p.join(temp.path, 'sources'))
      ..createSync(recursive: true);
    final file = File(p.join(sources.path, name))
      ..writeAsBytesSync(const [1, 2, 3, 4]);
    final result = await library.importSources([
      MusicImportSource(path: file.path, name: name),
    ]);
    expect(result.imported, 1);
    return library.tracks().singleWhere((track) => track.sourceName == name);
  }

  Future<MusicTrack> trackWithLyricsFile(String name, String content) async {
    final track = await importTrack(name);
    final updated = await library.attachLyricsText(track.id, 'placeholder');
    File(updated!.lyricsPath).writeAsStringSync(content);
    return updated;
  }

  group('normalizeLyricsMatchKey', () {
    test('strips directories, extension, case and separators', () {
      expect(normalizeLyricsMatchKey('01 - 晴天.lrc'), '晴天');
      expect(normalizeLyricsMatchKey('/music/lyrics/02.歌名.lrc'), '歌名');
      expect(
        normalizeLyricsMatchKey(r'C:\Music\lyrics\03_My Song.LRC'),
        'mysong',
      );
      expect(normalizeLyricsMatchKey('04、下一首.flac'), '下一首');
      expect(normalizeLyricsMatchKey(' 05 _ 空白 .lrc '), '空白');
      expect(normalizeLyricsMatchKey(' 晴天 .LRC'), '晴天');
      expect(normalizeLyricsMatchKey('[06] 夜曲.lrc'), '夜曲');
      expect(normalizeLyricsMatchKey('(07) 稻香.lrc'), '稻香');
      expect(normalizeLyricsMatchKey('08·晴天.mp3'), '晴天');
      expect(normalizeLyricsMatchKey('01晴天.lrc'), '晴天');
      expect(normalizeLyricsMatchKey('Über Song.lrc'), 'übersong');
      expect(normalizeLyricsMatchKey('晴天（Live）.lrc'), '晴天live');
    });

    test('keeps pure-digit names but strips numbering before text', () {
      expect(normalizeLyricsMatchKey('123.lrc'), '123');
      expect(normalizeLyricsMatchKey('123'), '123');
      expect(normalizeLyricsMatchKey('(123).lrc'), '123');
      expect(normalizeLyricsMatchKey('01 - '), '01');
      expect(normalizeLyricsMatchKey('01 - Song.lrc'), 'song');
      expect(normalizeLyricsMatchKey('01.Song.lrc'), 'song');
      expect(normalizeLyricsMatchKey('[02]Song.lrc'), 'song');
    });

    test('returns empty for blank or punctuation-only names', () {
      expect(normalizeLyricsMatchKey(''), '');
      expect(normalizeLyricsMatchKey('   '), '');
      expect(normalizeLyricsMatchKey('.lrc'), '');
      expect(normalizeLyricsMatchKey('!!!.lrc'), '');
      expect(normalizeLyricsMatchKey('🎵.lrc'), '');
    });
  });

  group('matchLyricsTracks', () {
    test('prefers normalized file-name matches over title matches', () {
      final byTitle = _track(id: 'title', title: '晴天', sourceName: 'other.mp3');
      final byName = _track(id: 'name', title: '夜曲', sourceName: '01 - 晴天.mp3');
      expect(matchLyricsTracks('晴天.lrc', [byTitle, byName]).map((t) => t.id), [
        'name',
      ]);
    });

    test('returns all file-name matches in input order', () {
      final first = _track(id: 'a', sourceName: '01 - 晴天.mp3');
      final other = _track(id: 'b', title: '晴天', sourceName: '夜曲.flac');
      final second = _track(id: 'c', sourceName: '晴天.mp3');
      final matches = matchLyricsTracks('/lyrics/晴天.lrc', [
        first,
        other,
        second,
      ]);
      expect(matches.map((t) => t.id), ['a', 'c']);
    });

    test('falls back to title matches when no file name matches', () {
      final a = _track(id: 'a', title: '晴天', sourceName: 'track_a.mp3');
      final b = _track(id: 'b', title: '夜曲', sourceName: 'track_b.mp3');
      final c = _track(id: 'c', title: '晴天', sourceName: 'track_c.mp3');
      expect(matchLyricsTracks('晴天.lrc', [a, b, c]).map((t) => t.id), [
        'a',
        'c',
      ]);
      expect(matchLyricsTracks('晴天 (Live).lrc', [a, b, c]), isEmpty);
    });

    test('matches names with stem dots, numbering and windows paths', () {
      final numberedDot = _track(id: 'dot', sourceName: '01.晴天.mp3');
      expect(matchLyricsTracks('晴天.lrc', [numberedDot]).map((t) => t.id), [
        'dot',
      ]);
      final windows = _track(id: 'win', sourceName: '02 - My Song.flac');
      expect(
        matchLyricsTracks(r'C:\Lyrics\02 - My Song.lrc', [
          windows,
        ]).map((t) => t.id),
        ['win'],
      );
      final titleWithDot = _track(
        id: 'mr',
        title: 'Mr. Blue',
        sourceName: 'x.mp3',
      );
      expect(
        matchLyricsTracks('Mr. Blue.lrc', [titleWithDot]).map((t) => t.id),
        ['mr'],
      );
    });

    test('does not over-normalize titles or numbered stems', () {
      final drTitle = _track(
        id: 'dr',
        title: 'Dr. Dre',
        sourceName: 'track_dr.mp3',
      );
      expect(matchLyricsTracks('Dr.lrc', [drTitle]), isEmpty);

      final numberedStem = _track(
        id: 'num',
        title: '别曲',
        sourceName: '01.晴天.mp3',
      );
      expect(matchLyricsTracks('01.lrc', [numberedStem]), isEmpty);

      final acdcTitle = _track(
        id: 'acdc',
        title: 'AC/DC',
        sourceName: 'track_acdc.mp3',
      );
      expect(matchLyricsTracks('DC.lrc', [acdcTitle]), isEmpty);
      expect(matchLyricsTracks('AC-DC.lrc', [acdcTitle]).map((t) => t.id), [
        'acdc',
      ]);
    });

    test(
      'matches dotted titles and numbered stems without extra normalization',
      () {
        final bySourceName = _track(id: 'src', sourceName: 'Mr. Blue.mp3');
        expect(
          matchLyricsTracks('Mr. Blue.lrc', [bySourceName]).map((t) => t.id),
          ['src'],
        );
        final byTitle = _track(
          id: 'title',
          title: 'Mr. Blue',
          sourceName: 'other.mp3',
        );
        expect(matchLyricsTracks('Mr. Blue.lrc', [byTitle]).map((t) => t.id), [
          'title',
        ]);
        final numbered = _track(id: 'numbered', sourceName: '01.晴天.mp3');
        expect(matchLyricsTracks('01.晴天.lrc', [numbered]).map((t) => t.id), [
          'numbered',
        ]);
      },
    );

    test('returns empty for empty keys and no matches', () {
      final a = _track(id: 'a', title: '晴天', sourceName: '晴天.mp3');
      expect(matchLyricsTracks('!!!.lrc', [a]), isEmpty);
      expect(matchLyricsTracks('', [a]), isEmpty);
      expect(matchLyricsTracks('夜曲.lrc', [a]), isEmpty);
      expect(matchLyricsTracks('晴天.lrc', const <MusicTrack>[]), isEmpty);
    });
  });

  group('load', () {
    test(
      'parses attached lyrics and returns null when lyrics are absent',
      () async {
        final plain = await importTrack('01 - 无歌词.mp3');
        expect(await store.load(plain), isNull);

        final track = await importTrack('02 - 有歌词.mp3');
        final updated = await store.attachText(track, _sampleLrc);
        expect(updated, isNotNull);
        final doc = await store.load(updated!);
        expect(doc, isNotNull);
        expect(doc!.synced, isTrue);
        expect(doc.lines.map((l) => l.text).toList(), ['故事的小黄花', '从出生那年就飘着']);
        expect(doc.lines.first.timestamp, const Duration(seconds: 1));
        expect(doc.title, '晴天');
        expect(store.changes.value, 1);
      },
    );

    test(
      'returns null for missing, empty or metadata-only lyric files',
      () async {
        final missing = trackWithLyricsFile('01 - 缺失文件.mp3', '');
        final missingRecord = await missing;
        File(missingRecord.lyricsPath).deleteSync();
        expect(await store.load(missingRecord), isNull);

        final emptyFile = await trackWithLyricsFile('02 - 空文件.mp3', '');
        expect(await store.load(emptyFile), isNull);

        final whitespace = await trackWithLyricsFile('03 - 空白.mp3', '  \n\t ');
        expect(await store.load(whitespace), isNull);

        final metadataOnly = await trackWithLyricsFile(
          '04 - 仅元数据.mp3',
          '[ti:只有标题]\n[ar:歌手]',
        );
        expect(await store.load(metadataOnly), isNull);

        final dirPath = _track(id: 'dir', lyricsPath: temp.path);
        expect(await store.load(dirPath), isNull);
      },
    );

    test('never throws even when the library throws', () async {
      final fake = _FakeLibrary()..trackByIdError = StateError('boom');
      final throwingStore = MusicLyricsStore(library: fake);
      addTearDown(throwingStore.dispose);
      final track = _track(
        id: 'boom',
        lyricsPath: p.join(temp.path, 'missing.lrc'),
      );
      expect(await throwingStore.load(track), isNull);
    });

    test('prefers the latest library record over a stale track', () async {
      final track = await importTrack('01 - 陈旧曲目.mp3');
      final updated = await library.attachLyricsText(track.id, _sampleLrc);
      expect(track.lyricsPath, '');
      expect(updated!.lyricsPath, isNotEmpty);

      final doc = await store.load(track);
      expect(doc, isNotNull);
      expect(doc!.lines, hasLength(2));

      final staleOther = track.copyWith(
        lyricsPath: p.join(temp.path, 'stale_missing.lrc'),
      );
      expect((await store.load(staleOther))!.lines, hasLength(2));

      // If the latest record has no lyricsPath, the stale path is ignored.
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.put('track:${track.id}', track.toMap());
      expect(await store.load(staleOther), isNull);
    });

    test(
      'caches per track id and invalidate drops the cached document',
      () async {
        final track = await importTrack('01 - 缓存.mp3');
        final updated = (await library.attachLyricsText(track.id, _sampleLrc))!;
        final doc = await store.load(updated);
        expect(doc, isNotNull);

        // Even if the file disappears, a cached load returns the same document.
        File(updated.lyricsPath).deleteSync();
        final cached = await store.load(updated);
        expect(cached, same(doc));
        expect(store.changes.value, 0);

        store.invalidate(updated.id);
        expect(store.changes.value, 1);
        expect(await store.load(updated), isNull);
      },
    );

    test('reloads after invalidate when file content changes', () async {
      final track = await importTrack('01 - 重载.mp3');
      final updated = (await library.attachLyricsText(
        track.id,
        '[00:01.00]旧歌词',
      ))!;
      final first = await store.load(updated);
      expect(first!.lines.single.text, '旧歌词');

      File(updated.lyricsPath).writeAsStringSync('[00:01.00]新歌词');
      // Still cached until invalidated.
      expect((await store.load(updated))!.lines.single.text, '旧歌词');
      store.invalidate(updated.id);
      expect((await store.load(updated))!.lines.single.text, '新歌词');
    });

    test('reloads when the library record changes for the same path', () async {
      final track = await importTrack('01 - 记录变化.mp3');
      final updated = (await library.attachLyricsText(track.id, _sampleLrc))!;
      final first = await store.load(updated);
      expect(first, isNotNull);
      File(updated.lyricsPath).deleteSync();
      expect(await store.load(updated), same(first));

      await library.updateDuration(updated.id, 5000);
      final latest = library.trackById(updated.id)!;
      expect(latest.durationMs, 5000);
      expect(latest.lyricsPath, updated.lyricsPath);
      // Record changed → cache reloads → file is gone now.
      expect(await store.load(latest), isNull);
    });

    test('LRU cache keeps the most recent 8 tracks', () async {
      expect(MusicLyricsStore.maxCacheEntries, 8);
      final fake = _FakeLibrary();
      final lru = MusicLyricsStore(library: fake);
      addTearDown(lru.dispose);
      final records = <String, MusicTrack>{};
      for (var i = 1; i <= 9; i++) {
        final id = 't$i';
        final file = File(p.join(temp.path, 'lru_$id.lrc'))
          ..writeAsStringSync('[00:01.00]第$i首');
        final track = _track(
          id: id,
          sourceName: '$id.mp3',
          lyricsPath: file.path,
        );
        records[id] = track;
        fake.records[id] = track;
      }

      // Fill the cache with 1..8 (oldest = 1).
      for (var i = 1; i <= 8; i++) {
        expect((await lru.load(records['t$i']!))!.lines.single.text, '第$i首');
      }
      // Touch 1 so 2 becomes the oldest, then load 9 to evict 2.
      expect((await lru.load(records['t1']!))!.lines.single.text, '第1首');
      expect((await lru.load(records['t9']!))!.lines.single.text, '第9首');

      // t3 was not evicted: deleting its file still yields the cached doc.
      File(p.join(temp.path, 'lru_t3.lrc')).deleteSync();
      expect((await lru.load(records['t3']!))!.lines.single.text, '第3首');

      // t2 was evicted: reloading hits the missing file and returns null.
      File(p.join(temp.path, 'lru_t2.lrc')).deleteSync();
      expect(await lru.load(records['t2']!), isNull);

      // Remaining cached tracks never touch the disk again.
      for (final id in ['t1', 't5', 't6', 't7', 't8', 't9']) {
        File(p.join(temp.path, 'lru_$id.lrc')).deleteSync();
      }
      for (final id in ['t1', 't5', 't6', 't7', 't8', 't9']) {
        expect(
          (await lru.load(records[id]!))!.lines.single.text,
          '第${id.substring(1)}首',
        );
      }
    });
  });

  group('attachText / attachBytes / importSidecar', () {
    test(
      'attachText writes via library, bumps changes once and invalidates',
      () async {
        final track = await importTrack('01 - 挂载.mp3');
        final events = <int>[];
        store.changes.addListener(() => events.add(store.changes.value));
        final expectedPath = p.join(
          temp.path,
          'music',
          'lyrics',
          '${track.id}.lrc',
        );

        const first = '[00:01.00]第一版';
        final updated = await store.attachText(track, first);
        expect(updated, isNotNull);
        expect(updated!.lyricsPath, expectedPath);
        expect(File(updated.lyricsPath).readAsStringSync(), first);
        expect(store.changes.value, 1);
        expect(events, [1]);

        final doc1 = await store.load(updated);
        expect(doc1!.lines.single.text, '第一版');

        const second = '[00:02.00]第二版';
        final updatedAgain = await store.attachText(track, second);
        expect(updatedAgain!.lyricsPath, expectedPath);
        expect(File(updated.lyricsPath).readAsStringSync(), second);
        expect(store.changes.value, 2);
        expect(events, [1, 2]);
        final doc2 = await store.load(updatedAgain);
        expect(doc2!.lines.single.text, '第二版');
      },
    );

    test(
      'attachText rejects blank and over-limit text without writing',
      () async {
        final track = await importTrack('01 - 拒绝.mp3');
        expect(await store.attachText(track, ''), isNull);
        expect(await store.attachText(track, '  \n\t '), isNull);
        expect(await store.attachText(track, 'a' * (512 * 1024 + 1)), isNull);
        expect(
          await store.attachText(track, '中' * ((512 * 1024) ~/ 3 + 1)),
          isNull,
        );
        expect(store.changes.value, 0);
        expect(library.trackById(track.id)!.lyricsPath, '');
        expect(
          Directory(p.join(temp.path, 'music', 'lyrics')).existsSync(),
          isFalse,
        );

        // Exactly 512 KiB UTF-8 is accepted.
        final updated = await store.attachText(track, 'a' * (512 * 1024));
        expect(updated, isNotNull);
        expect(File(updated!.lyricsPath).lengthSync(), 512 * 1024);
        expect(store.changes.value, 1);
      },
    );

    test(
      'attachText returns null for a track missing from the library',
      () async {
        final ghost = _track(id: 'music_ghost', sourceName: 'ghost.mp3');
        expect(await store.attachText(ghost, '[00:01.00]歌词'), isNull);
        expect(store.changes.value, 0);
        expect(
          Directory(p.join(temp.path, 'music', 'lyrics')).existsSync(),
          isFalse,
        );
      },
    );

    test(
      'attachText propagates library write failures without notifying',
      () async {
        final track = await importTrack('01 - 写失败.mp3');
        final musicDir = Directory(p.join(temp.path, 'music'));
        File(p.join(musicDir.path, 'lyrics')).writeAsStringSync('blocker');
        await expectLater(
          store.attachText(track, '[00:01.00]歌词'),
          throwsA(isA<FileSystemException>()),
        );
        expect(store.changes.value, 0);
      },
    );

    test('attachBytes decodes GBK bytes and writes normalized UTF-8', () async {
      final track = await importTrack('01 - GBK歌词.mp3');
      // "[00:01.00]你好" with 你好 encoded as GBK (C4 E3 BA C3), invalid UTF-8.
      final gbkBytes = <int>[
        ...utf8.encode('[00:01.00]'),
        0xC4,
        0xE3,
        0xBA,
        0xC3,
      ];
      final updated = await store.attachBytes(track, gbkBytes);
      expect(updated, isNotNull);
      const expectedText = '[00:01.00]你好';
      final written = File(updated!.lyricsPath).readAsBytesSync();
      expect(written, utf8.encode(expectedText));
      expect(written.any((byte) => byte >= 0x80), isTrue);
      expect(utf8.decode(written), expectedText);
      expect(store.changes.value, 1);
      final doc = await store.load(updated);
      expect(doc!.lines.single.text, '你好');
      expect(doc.lines.single.timestamp, const Duration(seconds: 1));
    });

    test('attachBytes strips a UTF-8 BOM and parses CRLF lines', () async {
      final track = await importTrack('01 - BOM.mp3');
      final bytes = utf8.encode('\uFEFF[00:01.00]第一行\r\n[00:02.00]第二行\r\n');
      final updated = await store.attachBytes(track, bytes);
      expect(updated, isNotNull);
      expect(
        File(updated!.lyricsPath).readAsStringSync(),
        '[00:01.00]第一行\r\n[00:02.00]第二行\r\n',
      );
      final doc = await store.load(updated);
      expect(doc!.lines.map((line) => line.text).toList(), ['第一行', '第二行']);
    });

    test(
      'attachBytes returns null for empty, blank or empty documents',
      () async {
        final track = await importTrack('01 - 空字节.mp3');
        expect(await store.attachBytes(track, const <int>[]), isNull);
        expect(await store.attachBytes(track, utf8.encode('   \n\t ')), isNull);
        expect(
          await store.attachBytes(track, utf8.encode('[ti:只有元数据]')),
          isNull,
        );
        expect(
          await store.attachBytes(track, utf8.encode('a' * (512 * 1024 + 1))),
          isNull,
        );
        expect(store.changes.value, 0);
        expect(library.trackById(track.id)!.lyricsPath, '');
      },
    );

    test(
      'attachBytes rejects GBK input whose UTF-8 size exceeds 512 KiB',
      () async {
        final track = await importTrack('01 - GBK过大.mp3');
        // 180000 × 2-byte GBK "你" (C4 E3) fits the raw limit, but decodes to
        // 540000 UTF-8 bytes, which is above the 512 KiB text limit.
        final gbkBytes = <int>[
          ...utf8.encode('[00:01.00]'),
          for (var i = 0; i < 180000; i++) ...[0xC4, 0xE3],
        ];
        expect(gbkBytes.length, lessThanOrEqualTo(512 * 1024));
        expect(await store.attachBytes(track, gbkBytes), isNull);
        expect(store.changes.value, 0);
        expect(library.trackById(track.id)!.lyricsPath, '');
      },
    );

    test(
      'importSidecar imports valid files and converts GBK to UTF-8',
      () async {
        final track = await importTrack('01 - 外挂.mp3');
        final lrcFile = File(p.join(temp.path, 'sidecar.lrc'))
          ..writeAsStringSync(_sampleLrc, encoding: utf8);
        final updated = await store.importSidecar(track, lrcFile.path);
        expect(updated, isNotNull);
        expect(
          updated!.lyricsPath,
          p.join(temp.path, 'music', 'lyrics', '${track.id}.lrc'),
        );
        expect(File(updated.lyricsPath).readAsStringSync(), _sampleLrc);
        expect(File(lrcFile.path).readAsStringSync(), _sampleLrc);
        expect(store.changes.value, 1);
        final doc = await store.load(updated);
        expect(doc!.lines.map((l) => l.text).toList(), ['故事的小黄花', '从出生那年就飘着']);

        // GBK sidecar is normalized to UTF-8 on disk.
        final gbkFile = File(p.join(temp.path, 'gbk_sidecar.lrc'))
          ..writeAsBytesSync(<int>[
            ...utf8.encode('[00:04.00]'),
            0xC4,
            0xE3,
            0xBA,
            0xC3,
          ]);
        final second = await importTrack('02 - GBK外挂.mp3');
        final converted = await store.importSidecar(second, gbkFile.path);
        expect(converted, isNotNull);
        expect(
          File(converted!.lyricsPath).readAsBytesSync(),
          utf8.encode('[00:04.00]你好'),
        );
        expect(store.changes.value, 2);
      },
    );

    test(
      'importSidecar returns null for missing, empty or oversized files',
      () async {
        final track = await importTrack('01 - 外挂缺失.mp3');
        expect(
          await store.importSidecar(track, p.join(temp.path, 'nope.lrc')),
          isNull,
        );
        expect(await store.importSidecar(track, ''), isNull);
        expect(await store.importSidecar(track, '   '), isNull);

        final emptyFile = File(p.join(temp.path, 'empty.lrc'))
          ..writeAsStringSync('');
        expect(await store.importSidecar(track, emptyFile.path), isNull);

        final blankFile = File(p.join(temp.path, 'blank.lrc'))
          ..writeAsStringSync('  \n ');
        expect(await store.importSidecar(track, blankFile.path), isNull);

        final huge = File(p.join(temp.path, 'huge.lrc'))
          ..writeAsBytesSync(List<int>.filled(512 * 1024 + 1, 0x61));
        expect(await store.importSidecar(track, huge.path), isNull);
        expect(store.changes.value, 0);
        expect(library.trackById(track.id)!.lyricsPath, '');

        // Exactly 512 KiB of valid LRC is accepted.
        final prefix = utf8.encode('[00:01.00]');
        final exact = File(p.join(temp.path, 'exact.lrc'))
          ..writeAsBytesSync(<int>[
            ...prefix,
            ...List<int>.filled(512 * 1024 - prefix.length, 0x61),
          ]);
        final updated = await store.importSidecar(track, exact.path);
        expect(updated, isNotNull);
        expect(File(updated!.lyricsPath).lengthSync(), 512 * 1024);
        expect(store.changes.value, 1);
      },
    );
  });

  group('invalidate / dispose', () {
    test('invalidate bumps changes even for an unknown track id', () async {
      final events = <int>[];
      store.changes.addListener(() => events.add(store.changes.value));
      store.invalidate('music_unknown');
      store.invalidate('music_unknown');
      expect(store.changes.value, 2);
      expect(events, [1, 2]);
    });

    test('dispose is idempotent and instance/maxCacheEntries exist', () async {
      final disposable = MusicLyricsStore(library: library);
      expect(MusicLyricsStore.maxCacheEntries, 8);
      expect(MusicLyricsStore.instance, isA<MusicLyricsStore>());
      disposable.dispose();
      disposable.dispose();
    });
  });
}

MusicTrack _track({
  required String id,
  String? title,
  String? sourceName,
  String lyricsPath = '',
}) => MusicTrack(
  id: id,
  title: title ?? '标题$id',
  artist: '',
  album: '',
  filePath: '/music/$id.mp3',
  sourceName: sourceName ?? '$id.mp3',
  sizeBytes: 1,
  addedAt: 1,
  lyricsPath: lyricsPath,
);

class _FakeLibrary implements MusicLibraryStore {
  final Map<String, MusicTrack> records = <String, MusicTrack>{};
  Object? trackByIdError;

  @override
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  @override
  MusicTrack? trackById(String id) {
    final error = trackByIdError;
    if (error != null) throw error;
    return records[id];
  }

  @override
  List<MusicTrack> tracks() => records.values.toList();

  @override
  Future<MusicTrack?> attachLyricsText(String trackId, String content) async {
    throw UnimplementedError();
  }

  @override
  Future<MusicImportResult> importSources(
    List<MusicImportSource> sources, {
    void Function(int done, int total)? onProgress,
    void Function(String name, int copiedBytes, int totalBytes)? onFileProgress,
  }) async => throw UnimplementedError();

  @override
  Future<void> remove(MusicTrack track) async => throw UnimplementedError();

  @override
  Future<void> updateDuration(String id, int durationMs) async {}

  @override
  Future<MusicPlaybackState?> playbackState() async => null;

  @override
  Future<void> savePlaybackState(MusicPlaybackState state) async {}

  @override
  Map<String, dynamic>? playbackSettingsConfig() => null;

  @override
  Future<void> savePlaybackSettingsConfig(Map<String, dynamic> config) async {}

  // 均衡器配置与歌词加载无关，测试中未使用：保持最小桩。
  @override
  Map<String, dynamic>? equalizerConfig() => null;

  @override
  Future<void> saveEqualizerConfig(Map<String, dynamic> config) async {}

  // 外观配置（歌词样式/播放背景）与歌词加载无关：保持最小桩。
  @override
  Map<String, dynamic>? lyricsStyleConfig() => null;

  @override
  Future<void> saveLyricsStyleConfig(Map<String, dynamic> config) async {}

  @override
  Map<String, dynamic>? playerBackgroundConfig() => null;

  @override
  Future<void> savePlayerBackgroundConfig(Map<String, dynamic> config) async {}

  @override
  Map<String, dynamic>? playbackStyleConfig() => null;

  @override
  Future<void> savePlaybackStyleConfig(Map<String, dynamic> config) async {}

  @override
  List<String> recentPlayedIds() => const <String>[];

  @override
  Future<void> recordRecentPlayed(String trackId) async {}

  @override
  Future<bool> clearRecentPlayed() async => true;

  // 频谱样式配置与歌词加载无关：保持最小桩。
  @override
  Map<String, dynamic>? spectrumStyleConfig() => null;

  @override
  Future<void> saveSpectrumStyleConfig(Map<String, dynamic> config) async {}

  // 桌面歌词配置与歌词加载无关，测试中未使用：保持最小桩。
  @override
  Map<String, dynamic>? desktopLyricsConfig() => null;

  @override
  Future<void> saveDesktopLyricsConfig(Map<String, dynamic> config) async {}

  // 桌面歌词独立样式与黑胶唱片配置与歌词加载无关：保持最小桩。
  @override
  Map<String, dynamic>? desktopLyricsStyleConfig() => null;

  @override
  Future<void> saveDesktopLyricsStyleConfig(
    Map<String, dynamic> config,
  ) async {}

  @override
  Map<String, dynamic>? vinylDiscConfig() => null;

  @override
  Future<void> saveVinylDiscConfig(Map<String, dynamic> config) async {}

  @override
  Future<String?> saveBackgroundImage(
    List<int> bytes,
    String extension,
  ) async => null;

  @override
  Future<bool> deleteBackgroundImage(String path) async => false;

  // 歌单/收藏 API 与歌词加载无关，测试中未使用：保持最小桩。
  @override
  List<MusicPlaylist> playlists() => const <MusicPlaylist>[];

  @override
  MusicPlaylist? playlistById(String id) => null;

  @override
  bool isFavorite(String trackId) => false;

  @override
  Future<MusicPlaylist> createPlaylist(String name) async =>
      throw UnimplementedError();

  @override
  Future<void> renamePlaylist(String id, String name) async =>
      throw UnimplementedError();

  @override
  Future<void> deletePlaylist(String id) async => throw UnimplementedError();

  @override
  Future<MusicPlaylist> addTracksToPlaylist(
    String id,
    Iterable<String> trackIds,
  ) async => throw UnimplementedError();

  @override
  Future<MusicPlaylist> removeTrackFromPlaylist(
    String id,
    String trackId,
  ) async => throw UnimplementedError();

  @override
  Future<MusicPlaylist> reorderPlaylist(
    String id,
    int oldIndex,
    int newIndex,
  ) async => throw UnimplementedError();

  @override
  Future<bool> toggleFavorite(String trackId) async =>
      throw UnimplementedError();
}
