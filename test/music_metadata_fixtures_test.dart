import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music_metadata.dart';

// ---------------------------------------------------------------------------
// 真实音频文件夹具（ffmpeg 合成正弦波，无版权问题）。
// 位于仓库内 test/fixtures/music/，与其它测试一样使用相对路径读取。
// ---------------------------------------------------------------------------

const String _fixtureDir = 'test/fixtures/music';

/// 三个歌词 fixtures 共用的中文同步 LRC（2026-12-22 生成时内嵌）：
/// 10 行（8 行歌词）、时间覆盖 0–19.5s、含多时间戳行与英文行验证 UTF-8。
const String _expectedLyrics = '''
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

File _fixtureFile(String name) => File('$_fixtureDir/$name');

Uint8List _fixtureBytes(String name) => _fixtureFile(name).readAsBytesSync();

/// `readMusicTags`（限长文件读取）与 `parseMusicTags`（全量字节解析）应逐字段一致。
void _expectSameTags(MusicTags? fromFile, MusicTags? fromBytes) {
  expect(fromFile, isNotNull);
  expect(fromBytes, isNotNull);
  expect(fromFile!.title, fromBytes!.title);
  expect(fromFile.artist, fromBytes.artist);
  expect(fromFile.album, fromBytes.album);
  expect(fromFile.albumArtist, fromBytes.albumArtist);
  expect(fromFile.trackNumber, fromBytes.trackNumber);
  expect(fromFile.year, fromBytes.year);
  expect(fromFile.hasPicture, fromBytes.hasPicture);
  expect(fromFile.pictureMime, fromBytes.pictureMime);
  expect(fromFile.pictureData, fromBytes.pictureData);
  expect(fromFile.lyrics, fromBytes.lyrics);
}

/// 三个歌词 fixtures 都应解析出同一份内嵌 LRC（原始换行、无乱码）。
Future<void> _expectLyricsFixture(String name) async {
  final tags = await readMusicTags(_fixtureFile(name).path);
  expect(tags, isNotNull, reason: name);
  expect(tags!.title, '测试歌曲', reason: name);
  expect(tags.artist, '测试歌手', reason: name);
  expect(tags.album, '测试专辑', reason: name);
  expect(tags.lyrics, _expectedLyrics, reason: name);
  expect(tags.lyrics!.split('\n'), hasLength(10), reason: name);
  expect(tags.lyrics, contains('\n'), reason: name);
  expect(tags.lyrics, contains('[00:10.00][00:15.00]'), reason: name);

  _expectSameTags(tags, parseMusicTags(_fixtureBytes(name)));
}

void main() {
  final coverJpeg = _fixtureBytes('cover.jpg');

  group('music fixture files', () {
    test('stay intact: expected sizes and magic headers', () {
      const expectedSizes = {
        'id3v23_utf16.mp3': 67729,
        'id3v24_utf8.mp3': 64686,
        'flac_meta.flac': 107445,
        'id3v1_only.mp3': 64701,
        'plain_tone.mp3': 64573,
        'm4a_meta.m4a': 66941,
        'cover.jpg': 3006,
      };
      for (final entry in expectedSizes.entries) {
        expect(
          _fixtureFile(entry.key).lengthSync(),
          entry.value,
          reason: '${entry.key} size changed (line-ending corruption?)',
        );
      }
      expect(coverJpeg.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    });
  });

  group('id3v23_utf16.mp3 (ID3v2.3 UTF-16 + APIC front cover)', () {
    test('reads fields and embedded JPEG cover matching cover.jpg', () async {
      final tags = await readMusicTags(_fixtureFile('id3v23_utf16.mp3').path);

      expect(tags, isNotNull);
      expect(tags!.title, '测试歌曲A');
      expect(tags.artist, '测试歌手');
      expect(tags.album, '测试专辑');
      expect(tags.hasPicture, isTrue);
      expect(tags.pictureMime, 'image/jpeg');
      expect(tags.pictureData, isNotNull);
      expect(tags.pictureData!.length, 3006);
      expect(tags.pictureData!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      expect(tags.pictureData, coverJpeg);

      _expectSameTags(tags, parseMusicTags(_fixtureBytes('id3v23_utf16.mp3')));
    });
  });

  group('id3v24_utf8.mp3 (ID3v2.4 UTF-8, no cover)', () {
    test('reads fields and reports no picture', () async {
      final tags = await readMusicTags(_fixtureFile('id3v24_utf8.mp3').path);

      expect(tags, isNotNull);
      expect(tags!.title, '测试歌曲B');
      expect(tags.artist, '测试歌手B');
      expect(tags.album, '专辑B');
      expect(tags.hasPicture, isFalse);
      expect(tags.pictureData, isNull);
      expect(tags.pictureMime, isNull);

      _expectSameTags(tags, parseMusicTags(_fixtureBytes('id3v24_utf8.mp3')));
    });
  });

  group('flac_meta.flac (Vorbis comment + PICTURE block)', () {
    test('reads fields and embedded JPEG cover matching cover.jpg', () async {
      final tags = await readMusicTags(_fixtureFile('flac_meta.flac').path);

      expect(tags, isNotNull);
      expect(tags!.title, '测试歌曲C');
      expect(tags.artist, '测试歌手C');
      expect(tags.album, '专辑C');
      expect(tags.hasPicture, isTrue);
      expect(tags.pictureMime, 'image/jpeg');
      expect(tags.pictureData, isNotNull);
      expect(tags.pictureData!.length, 3006);
      expect(tags.pictureData!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      expect(tags.pictureData, coverJpeg);

      _expectSameTags(tags, parseMusicTags(_fixtureBytes('flac_meta.flac')));
    });
  });

  group('id3v1_only.mp3 (ID3v1 tag only)', () {
    test('reads ID3v1 title / artist / album', () async {
      final tags = await readMusicTags(_fixtureFile('id3v1_only.mp3').path);

      expect(tags, isNotNull);
      expect(tags!.title, 'V1Title');
      expect(tags.artist, 'V1Artist');
      expect(tags.album, 'V1Album');
      expect(tags.hasPicture, isFalse);
      expect(tags.pictureData, isNull);

      _expectSameTags(tags, parseMusicTags(_fixtureBytes('id3v1_only.mp3')));
    });
  });

  group('plain_tone.mp3 (no tags)', () {
    test('returns null for both parsers', () async {
      expect(await readMusicTags(_fixtureFile('plain_tone.mp3').path), isNull);
      expect(parseMusicTags(_fixtureBytes('plain_tone.mp3')), isNull);
    });
  });

  group('m4a_meta.m4a (MP4 ilst metadata)', () {
    test('reads fields and reports no cover', () async {
      final tags = await readMusicTags(_fixtureFile('m4a_meta.m4a').path);

      expect(tags, isNotNull);
      expect(tags!.title, '测试歌曲D');
      expect(tags.artist, '测试歌手D');
      expect(tags.album, '专辑D');
      expect(tags.hasPicture, isFalse);
      expect(tags.pictureData, isNull);
      expect(tags.pictureMime, isNull);

      _expectSameTags(tags, parseMusicTags(_fixtureBytes('m4a_meta.m4a')));
    });
  });

  group('embedded lyrics fixtures', () {
    test('expected LRC has at least 8 lyric lines and covers 0-20s', () {
      final lines = _expectedLyrics.split('\n');
      final lyricLines = lines.where(
        (line) => line.contains(RegExp(r'^\[\d{2}:\d{2}\.\d{2}\]')),
      );
      expect(lyricLines.length, greaterThanOrEqualTo(8));
      expect(lyricLines.first, startsWith('[00:00.00]'));
      expect(lyricLines.last, startsWith('[00:19.50]'));
      expect(
        lines.any((line) => line.startsWith('[00:10.00][00:15.00]')),
        isTrue,
      );
    });

    test(
      'flac_lyrics.flac: Vorbis comment LYRICS (UTF-8 synced LRC)',
      () async {
        await _expectLyricsFixture('flac_lyrics.flac');
      },
    );

    test('id3v23_lyrics.mp3: ID3v2.3 USLT frame (UTF-8 synced LRC)', () async {
      await _expectLyricsFixture('id3v23_lyrics.mp3');
    });

    test('m4a_lyrics.m4a: MP4 ©lyr atom (UTF-8 synced LRC)', () async {
      await _expectLyricsFixture('m4a_lyrics.m4a');
    });
  });
}
