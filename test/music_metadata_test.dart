import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/music_metadata.dart';

import 'support/temp_dir.dart';

// ---------------------------------------------------------------------------
// 字节构造辅助（全部在内存中手工拼装，不依赖外部文件）
// ---------------------------------------------------------------------------

List<int> _u32be(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _u32le(int value) => [
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

List<int> _synchsafe(int value) => [
  (value >> 21) & 0x7F,
  (value >> 14) & 0x7F,
  (value >> 7) & 0x7F,
  value & 0x7F,
];

List<int> _utf16(String text, {bool littleEndian = true, bool bom = true}) {
  final out = <int>[];
  if (bom) {
    out.addAll(littleEndian ? const [0xFF, 0xFE] : const [0xFE, 0xFF]);
  }
  for (final unit in text.codeUnits) {
    if (littleEndian) {
      out.add(unit & 0xFF);
      out.add((unit >> 8) & 0xFF);
    } else {
      out.add((unit >> 8) & 0xFF);
      out.add(unit & 0xFF);
    }
  }
  return out;
}

List<int> _id3TextPayload(String text, {int encoding = 3}) {
  final out = <int>[encoding];
  switch (encoding) {
    case 0:
      out.addAll(latin1.encode(text));
    case 1:
      out.addAll(_utf16(text, littleEndian: true, bom: true));
    case 2:
      out.addAll(_utf16(text, littleEndian: false, bom: false));
    case 3:
      out.addAll(utf8.encode(text));
  }
  return out;
}

List<int> _id3Frame(
  String id,
  List<int> payload, {
  int version = 3,
  int formatFlags = 0,
  int statusFlags = 0,
}) {
  final out = <int>[...latin1.encode(id)];
  if (version == 2) {
    final size = payload.length;
    out.addAll([(size >> 16) & 0xFF, (size >> 8) & 0xFF, size & 0xFF]);
  } else {
    out.addAll(
      version == 4 ? _synchsafe(payload.length) : _u32be(payload.length),
    );
    out.add(statusFlags);
    out.add(formatFlags);
  }
  out.addAll(payload);
  return out;
}

/// 按 ID3v2 的未同步规则在 `0xFF` 后插入 `0x00`（下一字节为 `0x00` 或 `>= 0xE0`）。
List<int> _unsyncBytes(List<int> data) {
  final out = <int>[];
  for (var i = 0; i < data.length; i++) {
    final byte = data[i];
    out.add(byte);
    if (byte == 0xFF && i + 1 < data.length) {
      final next = data[i + 1];
      if (next == 0x00 || next >= 0xE0) {
        out.add(0x00);
      }
    }
  }
  return out;
}

Uint8List _buildId3v2({
  int version = 3,
  int flags = 0,
  List<List<int>> bodyParts = const [],
  List<int> footer = const [],
  bool globalUnsync = false,
}) {
  var body = <int>[for (final part in bodyParts) ...part];
  var finalFlags = flags;
  if (globalUnsync) {
    finalFlags |= 0x80;
    body = _unsyncBytes(body);
  }
  return Uint8List.fromList([
    0x49,
    0x44,
    0x33,
    version,
    0x00,
    finalFlags,
    ..._synchsafe(body.length),
    ...body,
    ...footer,
  ]);
}

List<int> _id3v24Footer() => [0x33, 0x44, 0x49, 0x04, 0x00, 0x10, 0, 0, 0, 0];

List<int> _apicPayload({
  String mime = 'image/jpeg',
  int pictureType = 3,
  String description = '',
  required List<int> data,
  int encoding = 0,
}) {
  final out = <int>[encoding, ...latin1.encode(mime), 0, pictureType];
  if (encoding == 1 || encoding == 2) {
    out.addAll(
      _utf16(description, littleEndian: encoding == 1, bom: encoding == 1),
    );
    out.addAll(const [0, 0]);
  } else {
    out.addAll(
      encoding == 3 ? utf8.encode(description) : latin1.encode(description),
    );
    out.add(0);
  }
  out.addAll(data);
  return out;
}

List<int> _id3LyricsPayload({
  required String text,
  String language = 'eng',
  String descriptor = '',
  int encoding = 3,
}) {
  final out = <int>[encoding, ...latin1.encode(language)];
  switch (encoding) {
    case 0:
      out.addAll(latin1.encode(descriptor));
      out.add(0);
      out.addAll(latin1.encode(text));
    case 1:
      if (descriptor.isNotEmpty) {
        out.addAll(_utf16(descriptor, littleEndian: true, bom: true));
      }
      out.addAll(const [0, 0]);
      out.addAll(_utf16(text, littleEndian: true, bom: true));
    case 2:
      out.addAll(_utf16(descriptor, littleEndian: false, bom: false));
      out.addAll(const [0, 0]);
      out.addAll(_utf16(text, littleEndian: false, bom: false));
    default:
      out.addAll(utf8.encode(descriptor));
      out.add(0);
      out.addAll(utf8.encode(text));
  }
  return out;
}

Uint8List _buildId3v1({
  String? title,
  String? artist,
  String? album,
  String? year,
  int? track,
  bool asUtf8 = false,
}) {
  final bytes = Uint8List(128);
  bytes.setRange(0, 3, ascii.encode('TAG'));
  void put(int offset, int length, String? value) {
    if (value == null) {
      return;
    }
    final encoded = asUtf8 ? utf8.encode(value) : latin1.encode(value);
    final count = min(encoded.length, length);
    bytes.setRange(offset, offset + count, encoded.sublist(0, count));
  }

  put(3, 30, title);
  put(33, 30, artist);
  put(63, 30, album);
  put(93, 4, year);
  if (track != null) {
    bytes[125] = 0;
    bytes[126] = track;
  }
  return bytes;
}

List<int> _flacBlock(int type, List<int> data, {bool last = false}) => [
  (last ? 0x80 : 0) | type,
  (data.length >> 16) & 0xFF,
  (data.length >> 8) & 0xFF,
  data.length & 0xFF,
  ...data,
];

Uint8List _buildFlac(
  List<(int, List<int>)> blocks, {
  List<int> audio = const [],
}) {
  final out = <int>[...ascii.encode('fLaC')];
  for (var i = 0; i < blocks.length; i++) {
    out.addAll(
      _flacBlock(blocks[i].$1, blocks[i].$2, last: i == blocks.length - 1),
    );
  }
  out.addAll(audio);
  return Uint8List.fromList(out);
}

List<int> _vorbisComment(List<String> entries, {String vendor = 'test'}) {
  final vendorBytes = utf8.encode(vendor);
  final out = <int>[
    ..._u32le(vendorBytes.length),
    ...vendorBytes,
    ..._u32le(entries.length),
  ];
  for (final entry in entries) {
    final bytes = utf8.encode(entry);
    out.addAll(_u32le(bytes.length));
    out.addAll(bytes);
  }
  return out;
}

List<int> _flacPictureBuf({
  required List<int> data,
  int pictureType = 3,
  String mime = 'image/jpeg',
  String description = '',
  int width = 100,
  int height = 100,
  int depth = 24,
  int colors = 0,
}) {
  final mimeBytes = latin1.encode(mime);
  final descBytes = utf8.encode(description);
  return [
    ..._u32be(pictureType),
    ..._u32be(mimeBytes.length),
    ...mimeBytes,
    ..._u32be(descBytes.length),
    ...descBytes,
    ..._u32be(width),
    ..._u32be(height),
    ..._u32be(depth),
    ..._u32be(colors),
    ..._u32be(data.length),
    ...data,
  ];
}

List<int> _mp4Box(String type, List<int> content) => [
  ..._u32be(8 + content.length),
  ...latin1.encode(type),
  ...content,
];

List<int> _mp4Data(int dataType, List<int> payload) =>
    _mp4Box('data', [..._u32be(dataType), 0, 0, 0, 0, ...payload]);

List<int> _mp4Item(String name, List<List<int>> dataBoxes) =>
    _mp4Box(name, [for (final box in dataBoxes) ...box]);

Uint8List _buildMp4({
  required List<int> ilst,
  List<int> mdatAudio = const [],
  bool moovAfterMdat = false,
}) {
  final ftyp = _mp4Box('ftyp', [
    ...ascii.encode('M4A '),
    0,
    0,
    0,
    0,
    ...ascii.encode('M4A '),
    ...ascii.encode('isom'),
  ]);
  final hdlr = _mp4Box('hdlr', List<int>.filled(24, 0));
  final meta = _mp4Box('meta', [0, 0, 0, 0, ...hdlr, ..._mp4Box('ilst', ilst)]);
  final moov = _mp4Box('moov', _mp4Box('udta', meta));
  final hasMdat = mdatAudio.isNotEmpty;
  final mdat = _mp4Box('mdat', mdatAudio);
  return Uint8List.fromList([
    ...ftyp,
    if (hasMdat && moovAfterMdat) ...mdat,
    ...moov,
    if (hasMdat && !moovAfterMdat) ...mdat,
  ]);
}

void main() {
  group('ID3v2.3', () {
    test('reads UTF-16 / Latin-1 text frames, extra fields and APIC', () {
      final cover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', [
            1,
            ..._utf16('夜曲', littleEndian: true, bom: true),
            0,
            0,
          ]),
          _id3Frame(
            'TPE1',
            _id3TextPayload('Björk\u0000Sigur Rós', encoding: 0),
          ),
          _id3Frame('TPE2', [
            2,
            ..._utf16('专辑歌手', littleEndian: false, bom: false),
          ]),
          _id3Frame('TALB', _id3TextPayload('Café', encoding: 0)),
          _id3Frame('PRIV', [0x41, 0x42, 0x43, 0x44]),
          _id3Frame('TRCK', _id3TextPayload('3/12', encoding: 0)),
          _id3Frame('TYER', _id3TextPayload('1999', encoding: 0)),
          _id3Frame(
            'APIC',
            _apicPayload(description: '封面', data: cover, encoding: 1),
          ),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, '夜曲');
      expect(tags.artist, 'Björk / Sigur Rós');
      expect(tags.albumArtist, '专辑歌手');
      expect(tags.album, 'Café');
      expect(tags.trackNumber, 3);
      expect(tags.year, 1999);
      expect(tags.hasPicture, isTrue);
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/jpeg');
    });

    test('handles UTF-16 BOM variants, encoding 2 and missing BOM', () {
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', [
            1,
            ..._utf16('No BOM LE', littleEndian: true, bom: false),
          ]),
          _id3Frame('TALB', [
            1,
            ..._utf16('BE BOM 专辑', littleEndian: false, bom: true),
          ]),
          _id3Frame('TPE2', [
            2,
            ..._utf16('无 BOM 大端', littleEndian: false, bom: false),
          ]),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, 'No BOM LE');
      expect(tags.album, 'BE BOM 专辑');
      expect(tags.albumArtist, '无 BOM 大端');
    });

    test(
      'skips compressed, encrypted and grouped frames, keeps valid ones',
      () {
        final tag = _buildId3v2(
          bodyParts: [
            _id3Frame('TIT2', _id3TextPayload('压缩标题'), formatFlags: 0x80),
            _id3Frame('TPE1', _id3TextPayload('加密歌手'), formatFlags: 0x40),
            _id3Frame('TALB', _id3TextPayload('分组专辑'), formatFlags: 0x20),
            // 状态标志（非格式标志）不影响载荷解析。
            _id3Frame('TIT2', _id3TextPayload('正常标题'), statusFlags: 0x40),
            _id3Frame('TPE2', _id3TextPayload('正常专辑歌手')),
          ],
        );

        final tags = parseMusicTags(tag);
        expect(tags, isNotNull);
        expect(tags!.title, '正常标题');
        expect(tags.artist, isNull);
        expect(tags.album, isNull);
        expect(tags.albumArtist, '正常专辑歌手');
      },
    );

    test('skips the extended header and de-unsynchronises the tag body', () {
      final cover = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0x11,
        0xFF,
        0x00,
        0x22,
        0xFF,
        0xFE,
      ]);
      final tag = _buildId3v2(
        flags: 0x40,
        bodyParts: [
          // v2.3 扩展头：4 字节大小(6) + 2 字节 flags + 4 字节 padding size。
          const [0, 0, 0, 6, 0, 0, 0, 0, 0, 0],
          _id3Frame('TIT2', _id3TextPayload('Unsynced', encoding: 0)),
          _id3Frame('APIC', _apicPayload(data: cover)),
        ],
        globalUnsync: true,
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, 'Unsynced');
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/jpeg');
    });

    test('prefers the front-cover APIC, otherwise keeps the first picture', () {
      final other = Uint8List.fromList([9, 9, 9]);
      final front = Uint8List.fromList([7, 7, 7]);
      final withFront = _buildId3v2(
        bodyParts: [
          _id3Frame(
            'APIC',
            _apicPayload(mime: 'image/png', pictureType: 0, data: other),
          ),
          _id3Frame(
            'APIC',
            _apicPayload(mime: 'image/jpeg', pictureType: 3, data: front),
          ),
        ],
      );
      final frontTags = parseMusicTags(withFront);
      expect(frontTags, isNotNull);
      expect(frontTags!.pictureData, front);
      expect(frontTags.pictureMime, 'image/jpeg');

      final withoutFront = _buildId3v2(
        bodyParts: [
          _id3Frame(
            'APIC',
            _apicPayload(mime: 'image/png', pictureType: 4, data: other),
          ),
          _id3Frame(
            'APIC',
            _apicPayload(mime: 'image/jpeg', pictureType: 0, data: front),
          ),
        ],
      );
      final otherTags = parseMusicTags(withoutFront);
      expect(otherTags, isNotNull);
      expect(otherTags!.pictureData, other);
      expect(otherTags.pictureMime, 'image/png');
    });

    test('deduplicates 20000 distinct NUL-separated values in linear time', () {
      final prefix = '标签前缀' * 5;
      final unique = [for (var i = 0; i < 20000; i++) '$prefix$i'];
      final values = [...unique, ...unique.take(500)];
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame(
            'TPE1',
            _id3TextPayload(values.join('\u0000'), encoding: 3),
          ),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.artist, unique.join(' / '));
    }, timeout: const Timeout(Duration(seconds: 5)));
  });

  group('ID3v2.2', () {
    test('reads three-character frames and PIC', () {
      final cover = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        1,
        2,
      ]);
      final tag = _buildId3v2(
        version: 2,
        bodyParts: [
          _id3Frame(
            'TT2',
            _id3TextPayload('Old Title', encoding: 0),
            version: 2,
          ),
          _id3Frame(
            'TP1',
            _id3TextPayload('Old Artist', encoding: 0),
            version: 2,
          ),
          _id3Frame(
            'TAL',
            _id3TextPayload('Old Album', encoding: 0),
            version: 2,
          ),
          _id3Frame('PIC', [
            0,
            ...latin1.encode('PNG'),
            3,
            0,
            ...cover,
          ], version: 2),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, 'Old Title');
      expect(tags.artist, 'Old Artist');
      expect(tags.album, 'Old Album');
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/png');
    });
  });

  group('ID3v2.4', () {
    test(
      'uses synchsafe frame sizes and UTF-8 text, skips ext header/footer',
      () {
        // 361 字节的 UTF-8 文本需要 4 字节 synchsafe 帧大小。
        final longTitle = '标${'题' * 120}';
        final tag = _buildId3v2(
          version: 4,
          flags: 0x40 | 0x10,
          bodyParts: [
            // v2.4 扩展头：synchsafe 大小含自身 4 字节，总长 6。
            [..._synchsafe(6), 1, 0],
            _id3Frame(
              'TIT2',
              _id3TextPayload(longTitle, encoding: 3),
              version: 4,
            ),
            _id3Frame(
              'TPE1',
              _id3TextPayload('周杰伦\u0000费玉清', encoding: 3),
              version: 4,
            ),
            _id3Frame('TALB', _id3TextPayload('范特西', encoding: 3), version: 4),
            _id3Frame(
              'TDRC',
              _id3TextPayload('2024-06-01', encoding: 3),
              version: 4,
            ),
          ],
          footer: _id3v24Footer(),
        );

        final tags = parseMusicTags(tag);
        expect(tags, isNotNull);
        expect(tags!.title, longTitle);
        expect(tags.artist, '周杰伦 / 费玉清');
        expect(tags.album, '范特西');
        expect(tags.year, 2024);
      },
    );

    test('skips unsupported v2.4 frame flags and de-unsyncs frame payload', () {
      final cover = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0x00,
        0x11,
        0xFF,
        0xFE,
        0x42,
      ]);
      final apic = _apicPayload(
        mime: 'image/jpeg',
        description: '图',
        data: cover,
        encoding: 3,
      );
      final tag = _buildId3v2(
        version: 4,
        bodyParts: [
          _id3Frame(
            'TIT2',
            _id3TextPayload('压缩帧', encoding: 3),
            version: 4,
            formatFlags: 0x08,
          ),
          _id3Frame(
            'TPE1',
            _id3TextPayload('分组帧', encoding: 3),
            version: 4,
            formatFlags: 0x40,
          ),
          _id3Frame(
            'TALB',
            _id3TextPayload('加密帧', encoding: 3),
            version: 4,
            formatFlags: 0x04,
          ),
          _id3Frame('APIC', _unsyncBytes(apic), version: 4, formatFlags: 0x02),
          _id3Frame('TPE2', _id3TextPayload('正常专辑歌手', encoding: 3), version: 4),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, isNull);
      expect(tags.artist, isNull);
      expect(tags.album, isNull);
      expect(tags.albumArtist, '正常专辑歌手');
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/jpeg');

      // v2.4 头部全局 unsync 标志同样会对帧数据做还原。
      final globalTag = _buildId3v2(
        version: 4,
        flags: 0x80,
        bodyParts: [_id3Frame('APIC', _unsyncBytes(apic), version: 4)],
      );
      final globalTags = parseMusicTags(globalTag);
      expect(globalTags, isNotNull);
      expect(globalTags!.pictureData, cover);
    });

    test(
      'falls back to big-endian frame size when synchsafe boundary fails',
      () {
        final titleText = 'z' * 299;
        final tit2Payload = <int>[3, ...ascii.encode(titleText)];
        expect(tit2Payload.length, 300);
        final tag = _buildId3v2(
          version: 4,
          bodyParts: [
            // 声明 32 位大端大小 300（四字节均 < 0x80，按 synchsafe 会解出 172）。
            [...latin1.encode('TIT2'), ..._u32be(300), 0, 0, ...tit2Payload],
            _id3Frame(
              'TPE1',
              _id3TextPayload('大端回退歌手', encoding: 3),
              version: 4,
            ),
            _id3Frame(
              'TALB',
              _id3TextPayload('大端回退专辑', encoding: 3),
              version: 4,
            ),
          ],
        );

        final tags = parseMusicTags(tag);
        expect(tags, isNotNull);
        expect(tags!.title, titleText);
        expect(tags.artist, '大端回退歌手');
        expect(tags.album, '大端回退专辑');
      },
    );
  });

  group('ID3v1', () {
    test('fills fields missing from ID3v2 and keeps v2 values', () {
      final v2 = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('V2 标题', encoding: 1)),
          _id3Frame('APIC', _apicPayload(data: [1, 2, 3])),
        ],
      );
      final v1 = _buildId3v1(
        title: 'V1 标题',
        artist: 'V1 歌手',
        album: 'V1 专辑',
        year: '2001',
        track: 5,
        asUtf8: true,
      );
      final bytes = Uint8List.fromList([
        ...v2,
        ...List<int>.filled(1000, 0x55),
        ...v1,
      ]);

      final tags = parseMusicTags(bytes);
      expect(tags, isNotNull);
      expect(tags!.title, 'V2 标题');
      expect(tags.artist, 'V1 歌手');
      expect(tags.album, 'V1 专辑');
      expect(tags.year, 2001);
      expect(tags.trackNumber, 5);
      expect(tags.pictureData, [1, 2, 3]);
    });

    test('reads standalone ID3v1 with Latin-1 and UTF-8 fallback', () {
      final latin = _buildId3v1(
        title: 'Café',
        artist: 'Björk',
        album: 'Homogenic',
      );
      final latinTags = parseMusicTags(
        Uint8List.fromList([...List<int>.filled(512, 0x11), ...latin]),
      );
      expect(latinTags, isNotNull);
      expect(latinTags!.title, 'Café');
      expect(latinTags.artist, 'Björk');
      expect(latinTags.album, 'Homogenic');

      final utf8Tag = _buildId3v1(
        title: '中文标题',
        artist: '中文歌手',
        album: '中文专辑',
        asUtf8: true,
      );
      final utf8Tags = parseMusicTags(
        Uint8List.fromList([...List<int>.filled(512, 0x22), ...utf8Tag]),
      );
      expect(utf8Tags, isNotNull);
      expect(utf8Tags!.title, '中文标题');
      expect(utf8Tags.artist, '中文歌手');
      expect(utf8Tags.album, '中文专辑');
    });
  });

  group('空输入与无标签数据', () {
    test('returns null for empty, tiny, untagged and unknown-only input', () {
      expect(parseMusicTags(Uint8List(0)), isNull);
      expect(parseMusicTags(Uint8List.fromList([1, 2])), isNull);
      expect(
        parseMusicTags(Uint8List.fromList(List<int>.filled(256, 0x5A))),
        isNull,
      );
      expect(parseMusicTags(Uint8List.fromList([0x49, 0x44, 0x33])), isNull);

      final unknownOnly = _buildId3v2(
        bodyParts: [
          _id3Frame('PRIV', [1, 2, 3]),
        ],
      );
      expect(parseMusicTags(unknownOnly), isNull);

      final flacWithoutTags = _buildFlac([(0, List<int>.filled(34, 0))]);
      expect(parseMusicTags(flacWithoutTags), isNull);
    });
  });

  group('FLAC', () {
    test(
      'reads VORBIS_COMMENT (case-insensitive, multi-value) and PICTURE',
      () {
        final cover = Uint8List.fromList([
          0xFF,
          0xD8,
          0xFF,
          0xE0,
          0x10,
          0x20,
          0x30,
        ]);
        final other = Uint8List.fromList([
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ]);
        final flac = _buildFlac([
          (0, List<int>.filled(34, 0)),
          (
            4,
            _vorbisComment([
              'title=FLAC 标题',
              'artist=歌手甲',
              'ARTIST=歌手乙',
              'ALBUM=FLAC 专辑',
              'AlbumArtist=专辑歌手',
              'TRACKNUMBER=7/12',
              'DATE=2021-03-04',
              'COMMENT=忽略',
              'BROKEN_WITHOUT_EQUALS',
            ]),
          ),
          (2, List<int>.filled(64, 0)),
          (6, _flacPictureBuf(data: other, pictureType: 4, mime: 'image/png')),
          (
            6,
            _flacPictureBuf(
              data: cover,
              pictureType: 3,
              mime: 'image/jpeg',
              description: '正面',
            ),
          ),
          (1, List<int>.filled(128, 0)),
        ], audio: List<int>.filled(256, 0xAA));

        final tags = parseMusicTags(flac);
        expect(tags, isNotNull);
        expect(tags!.title, 'FLAC 标题');
        expect(tags.artist, '歌手甲 / 歌手乙');
        expect(tags.album, 'FLAC 专辑');
        expect(tags.albumArtist, '专辑歌手');
        expect(tags.trackNumber, 7);
        expect(tags.year, 2021);
        expect(tags.pictureData, cover);
        expect(tags.pictureMime, 'image/jpeg');
      },
    );

    test('falls back to the first picture and sniffs empty MIME', () {
      final png = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        1,
        2,
        3,
      ]);
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (6, _flacPictureBuf(data: png, pictureType: 4, mime: '')),
      ]);

      final tags = parseMusicTags(flac);
      expect(tags, isNotNull);
      expect(tags!.title, isNull);
      expect(tags.pictureData, png);
      expect(tags.pictureMime, 'image/png');
    });
  });

  group('MP4 / M4A', () {
    test('reads moov.udta.meta.ilst text, track number and cover', () {
      final cover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('M4A 标题'))]),
          ..._mp4Item('\u00A9ART', [_mp4Data(1, utf8.encode('M4A 歌手'))]),
          ..._mp4Item('\u00A9alb', [_mp4Data(1, utf8.encode('M4A 专辑'))]),
          ..._mp4Item('aART', [_mp4Data(1, utf8.encode('专辑艺术家'))]),
          ..._mp4Item('\u00A9day', [_mp4Data(1, utf8.encode('2022-01-02'))]),
          ..._mp4Item('trkn', [
            _mp4Data(0, [0, 0, 0, 4, 0, 10, 0, 0]),
          ]),
          ..._mp4Item('covr', [_mp4Data(13, cover)]),
          ..._mp4Item('\u00A9too', [_mp4Data(1, utf8.encode('encoder'))]),
        ],
        mdatAudio: List<int>.filled(2048, 0),
      );

      final tags = parseMusicTags(mp4);
      expect(tags, isNotNull);
      expect(tags!.title, 'M4A 标题');
      expect(tags.artist, 'M4A 歌手');
      expect(tags.album, 'M4A 专辑');
      expect(tags.albumArtist, '专辑艺术家');
      expect(tags.year, 2022);
      expect(tags.trackNumber, 4);
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/jpeg');
    });

    test('reads UTF-16 text, PNG cover and meta without FullBox prefix', () {
      final png = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [
            _mp4Data(2, [
              ..._utf16('UTF16 标题', littleEndian: false, bom: true),
            ]),
          ]),
          ..._mp4Item('covr', [_mp4Data(14, png)]),
        ],
      );
      final tags = parseMusicTags(mp4);
      expect(tags, isNotNull);
      expect(tags!.title, 'UTF16 标题');
      expect(tags.pictureMime, 'image/png');

      // QuickTime 旧式 meta 没有 4 字节 version/flags。
      final ftyp = _mp4Box('ftyp', [...ascii.encode('M4A '), 0, 0, 0, 0]);
      final quickTimeMeta = _mp4Box('meta', [
        ..._mp4Box('ilst', [
          ..._mp4Item('\u00A9ART', [_mp4Data(1, utf8.encode('QT 歌手'))]),
        ]),
      ]);
      final quickTimeMoov = _mp4Box('moov', _mp4Box('udta', quickTimeMeta));
      final legacy = Uint8List.fromList([...ftyp, ...quickTimeMoov]);
      final legacyTags = parseMusicTags(legacy);
      expect(legacyTags, isNotNull);
      expect(legacyTags!.artist, 'QT 歌手');
    });
  });

  group('内嵌歌词', () {
    const multiLineLyrics =
        '[00:00.00]第一句歌词\n[00:05.50]第二句歌词\n\n[00:10.00]副歌：中文 English';

    test('ID3v2.3 USLT UTF-16 with descriptor keeps title and lyrics', () {
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('歌词标题', encoding: 3)),
          _id3Frame('TPE1', _id3TextPayload('歌词歌手', encoding: 3)),
          _id3Frame(
            'USLT',
            _id3LyricsPayload(
              text: multiLineLyrics,
              descriptor: '歌词说明',
              encoding: 1,
            ),
          ),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.lyrics, multiLineLyrics);
      expect(tags.title, '歌词标题');
      expect(tags.artist, '歌词歌手');
      expect(tags.isEmpty, isFalse);
    });

    test(
      'ID3v2.4 USLT UTF-8: skips malformed/empty frames and keeps first non-empty',
      () {
        const first = '  保留行首空格\n结尾换行保留\n';
        final tag = _buildId3v2(
          version: 4,
          bodyParts: [
            // 不足 4 字节（缺语言和描述终止符）。
            _id3Frame('USLT', [3, ...latin1.encode('eng')], version: 4),
            // 描述缺少 NUL 终止符。
            _id3Frame('USLT', [
              3,
              ...latin1.encode('eng'),
              ...utf8.encode('没有终止符'),
            ], version: 4),
            // 空正文。
            _id3Frame(
              'USLT',
              _id3LyricsPayload(text: '', encoding: 3),
              version: 4,
            ),
            // 正文后跟两个 NUL 终止符。
            _id3Frame('USLT', [
              ..._id3LyricsPayload(text: first, encoding: 3),
              0,
              0,
            ], version: 4),
            _id3Frame(
              'USLT',
              _id3LyricsPayload(text: '第二段不应覆盖', encoding: 3),
              version: 4,
            ),
            _id3Frame(
              'TIT2',
              _id3TextPayload('仍解析标题', encoding: 3),
              version: 4,
            ),
          ],
        );

        final tags = parseMusicTags(tag);
        expect(tags, isNotNull);
        expect(tags!.lyrics, first);
        expect(tags.title, '仍解析标题');
      },
    );

    test('ID3v2.4 USLT supports UTF-16BE and Latin-1 encodings', () {
      final be = _buildId3v2(
        version: 4,
        bodyParts: [
          _id3Frame(
            'USLT',
            _id3LyricsPayload(text: '大端 UTF16\n第二行', encoding: 2),
            version: 4,
          ),
        ],
      );
      final beTags = parseMusicTags(be);
      expect(beTags, isNotNull);
      expect(beTags!.lyrics, '大端 UTF16\n第二行');

      final latin = _buildId3v2(
        version: 4,
        bodyParts: [
          _id3Frame(
            'USLT',
            _id3LyricsPayload(
              text: 'Café lyrics\nline 2',
              descriptor: 'desc',
              encoding: 0,
            ),
            version: 4,
          ),
        ],
      );
      final latinTags = parseMusicTags(latin);
      expect(latinTags, isNotNull);
      expect(latinTags!.lyrics, 'Café lyrics\nline 2');
    });

    test('ID3v2.2 ULT lyrics frame', () {
      final tag = _buildId3v2(
        version: 2,
        bodyParts: [
          _id3Frame('TT2', _id3TextPayload('老标题', encoding: 3), version: 2),
          _id3Frame(
            'ULT',
            _id3LyricsPayload(text: '旧版歌词\n第二行', descriptor: '说明', encoding: 1),
            version: 2,
          ),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, '老标题');
      expect(tags.lyrics, '旧版歌词\n第二行');
    });

    test('lyrics-only tag is non-empty and only trailing NULs are trimmed', () {
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('USLT', [
            ..._id3LyricsPayload(text: '  前导空格保留\n末尾换行保留\n', encoding: 3),
            0,
            0,
            0,
          ]),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.title, isNull);
      expect(tags.isEmpty, isFalse);
      expect(tags.lyrics, '  前导空格保留\n末尾换行保留\n');
      expect(const MusicTags.empty().lyrics, isNull);
      expect(const MusicTags.empty().isEmpty, isTrue);
    });

    test('ID3v1 fallback merge preserves ID3v2 lyrics', () {
      final v2 = _buildId3v2(
        bodyParts: [
          _id3Frame('USLT', _id3LyricsPayload(text: 'v2 歌词', encoding: 3)),
        ],
      );
      final bytes = Uint8List.fromList([
        ...v2,
        ...List<int>.filled(256, 0x44),
        ..._buildId3v1(title: 'V1 标题', artist: 'V1 歌手', asUtf8: true),
      ]);

      final tags = parseMusicTags(bytes);
      expect(tags, isNotNull);
      expect(tags!.lyrics, 'v2 歌词');
      expect(tags.title, 'V1 标题');
      expect(tags.artist, 'V1 歌手');
    });

    test('caps oversized lyrics at 64 KiB without throwing', () {
      final huge = 'a' * (70 * 1024);
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('USLT', _id3LyricsPayload(text: huge, encoding: 3)),
        ],
      );

      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.lyrics, huge.substring(0, 64 * 1024));
    });

    test('tags without lyrics frames report null lyrics', () {
      final id3 = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('无歌词标题', encoding: 3)),
          _id3Frame('APIC', _apicPayload(data: [1, 2, 3])),
        ],
      );
      final id3Tags = parseMusicTags(id3);
      expect(id3Tags, isNotNull);
      expect(id3Tags!.lyrics, isNull);

      final v1Only = Uint8List.fromList([
        ...List<int>.filled(64, 0x11),
        ..._buildId3v1(title: 'V1Title'),
      ]);
      final v1Tags = parseMusicTags(v1Only);
      expect(v1Tags, isNotNull);
      expect(v1Tags!.lyrics, isNull);
    });

    test('FLAC LYRICS / UNSYNCEDLYRICS are case-insensitive, first wins', () {
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (
          4,
          _vorbisComment([
            'title=FLAC 有歌词',
            'artist=FLAC 歌手',
            'lyrics=',
            'UnSyncedLyrics=$multiLineLyrics',
            'UNSYNCEDLYRICS=后面的歌词不应覆盖',
            'UNSYNCED LYRICIST=不是歌词',
          ]),
        ),
      ]);

      final tags = parseMusicTags(flac);
      expect(tags, isNotNull);
      expect(tags!.title, 'FLAC 有歌词');
      expect(tags.artist, 'FLAC 歌手');
      expect(tags.lyrics, multiLineLyrics);

      final lowerLyrics = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (4, _vorbisComment(['lyrics=第一段\n第二段', 'LYRICS=不应覆盖'])),
      ]);
      final lowerTags = parseMusicTags(lowerLyrics);
      expect(lowerTags, isNotNull);
      expect(lowerTags!.title, isNull);
      expect(lowerTags.lyrics, '第一段\n第二段');
    });

    test('FLAC without lyrics reports null lyrics', () {
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (
          4,
          _vorbisComment(['TITLE=无歌词', 'ARTIST=歌手', 'UNSYNCED LYRICIST=词作者']),
        ),
      ]);

      final tags = parseMusicTags(flac);
      expect(tags, isNotNull);
      expect(tags!.title, '无歌词');
      expect(tags.lyrics, isNull);
    });

    test('MP4 ©lyr atom supports UTF-8 and UTF-16 with title alongside', () {
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('M4A 有歌词'))]),
          ..._mp4Item('\u00A9lyr', [_mp4Data(1, utf8.encode(multiLineLyrics))]),
        ],
      );
      final tags = parseMusicTags(mp4);
      expect(tags, isNotNull);
      expect(tags!.title, 'M4A 有歌词');
      expect(tags.lyrics, multiLineLyrics);

      final mp4Utf16 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9lyr', [
            _mp4Data(
              2,
              _utf16('UTF16 歌词\n第二行', littleEndian: false, bom: true),
            ),
          ]),
        ],
      );
      final utf16Tags = parseMusicTags(mp4Utf16);
      expect(utf16Tags, isNotNull);
      expect(utf16Tags!.lyrics, 'UTF16 歌词\n第二行');
    });

    test('MP4 without ©lyr reports null lyrics', () {
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('无歌词'))]),
          ..._mp4Item('\u00A9ART', [_mp4Data(1, utf8.encode('歌手'))]),
        ],
      );

      final tags = parseMusicTags(mp4);
      expect(tags, isNotNull);
      expect(tags!.title, '无歌词');
      expect(tags.lyrics, isNull);
    });

    test('truncated prefixes of lyrics-bearing files never throw', () {
      final mp3 = _buildId3v2(
        bodyParts: [
          _id3Frame(
            'USLT',
            _id3LyricsPayload(
              text: multiLineLyrics,
              descriptor: '说明',
              encoding: 1,
            ),
          ),
          _id3Frame('TIT2', _id3TextPayload('标题', encoding: 3)),
        ],
      );
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (4, _vorbisComment(['LYRICS=$multiLineLyrics', 'TITLE=标题'])),
      ]);
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9lyr', [_mp4Data(1, utf8.encode(multiLineLyrics))]),
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('标题'))]),
        ],
      );

      for (final fixture in [mp3, flac, mp4]) {
        for (var length = 0; length <= fixture.length; length++) {
          final prefix = Uint8List.sublistView(fixture, 0, length);
          expect(() => parseMusicTags(prefix), returnsNormally);
        }
      }
    });

    test('malformed and random lyrics payloads never throw', () {
      for (final encoding in [0, 1, 2, 3, 7]) {
        final latin1Only = encoding == 0 || encoding == 7;
        final payload = _id3LyricsPayload(
          text: latin1Only ? 'lyrics\nline' : '歌词\nline',
          descriptor: latin1Only ? 'desc' : '说明',
          encoding: encoding,
        );
        for (var length = 0; length <= payload.length; length++) {
          final tag = _buildId3v2(
            bodyParts: [
              _id3Frame('USLT', payload.sublist(0, length)),
              _id3Frame('TIT2', _id3TextPayload('标题', encoding: 3)),
            ],
          );
          expect(() => parseMusicTags(tag), returnsNormally);
        }
      }

      final random = Random(20261222);
      for (var i = 0; i < 60; i++) {
        final payload = List<int>.generate(
          random.nextInt(80),
          (_) => random.nextInt(256),
        );
        final tag = _buildId3v2(
          bodyParts: [
            _id3Frame('USLT', payload),
            _id3Frame('TIT2', _id3TextPayload('标题', encoding: 3)),
          ],
        );
        expect(() => parseMusicTags(tag), returnsNormally);
      }
    });
  });

  group('容错', () {
    test('truncated ID3v2 / FLAC / MP4 prefixes never throw', () {
      final cover = List<int>.filled(64, 0xFF);
      final mp3 = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('标题', encoding: 1)),
          _id3Frame('TPE1', _id3TextPayload('歌手', encoding: 3)),
          _id3Frame('APIC', _apicPayload(data: cover)),
        ],
      );
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (4, _vorbisComment(['TITLE=标题', 'ARTIST=歌手'])),
        (6, _flacPictureBuf(data: cover)),
      ]);
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('标题'))]),
          ..._mp4Item('covr', [_mp4Data(13, cover)]),
        ],
      );

      for (final fixture in [mp3, flac, mp4]) {
        for (var length = 0; length <= fixture.length; length++) {
          final prefix = Uint8List.sublistView(fixture, 0, length);
          expect(() => parseMusicTags(prefix), returnsNormally);
        }
      }
    });

    test('corrupted frame sizes, headers and APIC payloads degrade safely', () {
      final badFrame = List<int>.from(
        _id3Frame('TIT2', _id3TextPayload('x', encoding: 3)),
      );
      badFrame[4] = 0x7F;
      badFrame[5] = 0xFF;
      badFrame[6] = 0xFF;
      badFrame[7] = 0xFF;
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('TPE1', _id3TextPayload('好帧', encoding: 3)),
          badFrame,
          _id3Frame('TALB', _id3TextPayload('之后的帧', encoding: 3)),
        ],
      );
      final tags = parseMusicTags(tag);
      expect(tags, isNotNull);
      expect(tags!.artist, '好帧');
      expect(tags.title, isNull);
      expect(tags.album, isNull);

      final brokenApic = _buildId3v2(
        bodyParts: [
          _id3Frame('APIC', [3, 0x41, 0x42, 0x43, 0x44]),
          _id3Frame('TIT2', _id3TextPayload('仍然解析', encoding: 3)),
        ],
      );
      final brokenTags = parseMusicTags(brokenApic);
      expect(brokenTags, isNotNull);
      expect(brokenTags!.title, '仍然解析');
      expect(brokenTags.hasPicture, isFalse);

      final badSizeHeader = List<int>.from(
        _buildId3v2(
          bodyParts: [_id3Frame('TIT2', _id3TextPayload('x', encoding: 3))],
        ),
      );
      badSizeHeader[6] = 0x80; // synchsafe 大小高位必须为 0
      expect(parseMusicTags(Uint8List.fromList(badSizeHeader)), isNull);

      // 截断的 FLAC 图片块与越界的 v2.4 帧大小。
      final cover = List<int>.filled(64, 0xFF);
      final truncatedFlac = Uint8List.fromList(
        _buildFlac([
          (0, List<int>.filled(34, 0)),
          (6, _flacPictureBuf(data: cover)),
        ]).sublist(0, 60),
      );
      expect(() => parseMusicTags(truncatedFlac), returnsNormally);

      final badV24 = _buildId3v2(
        version: 4,
        bodyParts: [
          [0x54, 0x49, 0x54, 0x32, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0x03, 0x41],
        ],
      );
      expect(parseMusicTags(badV24), isNull);
    });

    test('malformed 64-bit MP4 box sizes stop safely without overflow', () {
      final ftyp = _mp4Box('ftyp', [...ascii.encode('M4A '), 0, 0, 0, 0]);
      final hdlr = _mp4Box('hdlr', List<int>.filled(24, 0));
      final meta = _mp4Box('meta', [
        0,
        0,
        0,
        0,
        ...hdlr,
        ..._mp4Box('ilst', [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('不该被读到'))]),
        ]),
      ]);
      final moov = _mp4Box('moov', _mp4Box('udta', meta));

      // 64 位大小最高位为 1，超出 63 位正整数范围。
      final hugeInvalid = <int>[
        ..._u32be(1),
        ...latin1.encode('free'),
        ..._u32be(0x80000000),
        ..._u32be(0),
      ];
      final withHugeInvalid = Uint8List.fromList([
        ...ftyp,
        ...hugeInvalid,
        ...moov,
      ]);
      expect(() => parseMusicTags(withHugeInvalid), returnsNormally);
      expect(parseMusicTags(withHugeInvalid), isNull);

      // 声明大小接近 2^63-1，offset + size 在 64 位有符号整数上会回绕成负数。
      final hugeMoov = <int>[
        ..._u32be(1),
        ...latin1.encode('moov'),
        ..._u32be(0x7FFFFFFF),
        ..._u32be(0xFFFFFFF0),
        ...moov,
      ];
      final withHugeMoov = Uint8List.fromList([...ftyp, ...hugeMoov]);
      expect(() => parseMusicTags(withHugeMoov), returnsNormally);
      expect(parseMusicTags(withHugeMoov), isNull);

      // 声明越界的普通盒之后不再继续扫描。
      final overlongFree = <int>[
        ..._u32be(1),
        ...latin1.encode('free'),
        ..._u32be(0),
        ..._u32be(0x1000),
      ];
      final withOverlongFree = Uint8List.fromList([
        ...ftyp,
        ...overlongFree,
        ...moov,
      ]);
      expect(() => parseMusicTags(withOverlongFree), returnsNormally);
      expect(parseMusicTags(withOverlongFree), isNull);
    });

    test('random bytes and damaged magic headers never throw', () {
      final random = Random(20261220);
      Uint8List randomBytes(int length) => Uint8List.fromList([
        for (var i = 0; i < length; i++) random.nextInt(256),
      ]);

      for (var i = 0; i < 150; i++) {
        final body = randomBytes(random.nextInt(400));
        final variants = <Uint8List>[
          body,
          Uint8List.fromList([0x49, 0x44, 0x33, ...body]),
          Uint8List.fromList([
            0x49,
            0x44,
            0x33,
            3,
            0,
            0,
            ..._synchsafe(body.length),
            ...body,
          ]),
          Uint8List.fromList([
            0x49,
            0x44,
            0x33,
            4,
            0,
            0x02,
            ..._synchsafe(body.length),
            ...body,
          ]),
          Uint8List.fromList([0x66, 0x4C, 0x61, 0x43, ...body]),
          Uint8List.fromList([
            ..._u32be(8 + body.length),
            0x66,
            0x74,
            0x79,
            0x70,
            ...body,
          ]),
        ];
        for (final bytes in variants) {
          expect(() => parseMusicTags(bytes), returnsNormally);
        }
      }
    });
  });

  group('readMusicTags', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('music-metadata-');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<File> writeFixture(String name, List<int> bytes) async {
      final file = File('${tempDir.path}${Platform.pathSeparator}$name');
      await file.writeAsBytes(bytes);
      return file;
    }

    test('reads ID3v2 with audio tail and merges ID3v1 fallback', () async {
      final cover = Uint8List.fromList([...List<int>.filled(2000, 0xFF), 0xD8]);
      final tag = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('文件标题', encoding: 3)),
          _id3Frame('APIC', _apicPayload(data: cover, mime: 'image/jpeg')),
        ],
      );
      final v1 = _buildId3v1(artist: '文件歌手', album: '文件专辑', asUtf8: true);
      final file = await writeFixture('track.mp3', [
        ...tag,
        ...List<int>.filled(300 * 1024, 0xAA),
        ...v1,
      ]);

      final tags = await readMusicTags(file.path);
      expect(tags, isNotNull);
      expect(tags!.title, '文件标题');
      expect(tags.artist, '文件歌手');
      expect(tags.album, '文件专辑');
      expect(tags.pictureData, cover);
      expect(tags.pictureMime, 'image/jpeg');
    });

    test('reads FLAC metadata blocks and M4A moov after mdat', () async {
      final cover = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        1,
        2,
      ]);
      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (4, _vorbisComment(['TITLE=FLAC 文件', 'ARTIST=FLAC 歌手'])),
        (6, _flacPictureBuf(data: cover, mime: 'image/png')),
        (1, List<int>.filled(1024, 0)),
      ], audio: List<int>.filled(200 * 1024, 0x11));
      final flacFile = await writeFixture('track.flac', flac);
      final flacTags = await readMusicTags(flacFile.path);
      expect(flacTags, isNotNull);
      expect(flacTags!.title, 'FLAC 文件');
      expect(flacTags.artist, 'FLAC 歌手');
      expect(flacTags.pictureData, cover);

      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('M4A 文件'))]),
          ..._mp4Item('\u00A9ART', [_mp4Data(1, utf8.encode('M4A 歌手'))]),
          ..._mp4Item('covr', [_mp4Data(14, cover)]),
        ],
        mdatAudio: List<int>.filled(256 * 1024, 0x22),
        moovAfterMdat: true,
      );
      final mp4File = await writeFixture('track.m4a', mp4);
      final mp4Tags = await readMusicTags(mp4File.path);
      expect(mp4Tags, isNotNull);
      expect(mp4Tags!.title, 'M4A 文件');
      expect(mp4Tags.artist, 'M4A 歌手');
      expect(mp4Tags.pictureData, cover);
      expect(mp4Tags.pictureMime, 'image/png');
    });

    test('reads M4A with real ftyp -> mdat -> moov file order', () async {
      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('后置 moov'))]),
          ..._mp4Item('\u00A9ART', [_mp4Data(1, utf8.encode('后置 moov 歌手'))]),
        ],
        mdatAudio: List<int>.filled(64 * 1024, 0x33),
        moovAfterMdat: true,
      );
      final text = latin1.decode(mp4);
      final mdatAt = text.indexOf('mdat');
      final moovAt = text.indexOf('moov');
      expect(mdatAt, greaterThan(0));
      expect(moovAt, greaterThan(mdatAt));

      final file = await writeFixture('moov_after_mdat.m4a', mp4);
      final tags = await readMusicTags(file.path);
      expect(tags, isNotNull);
      expect(tags!.title, '后置 moov');
      expect(tags.artist, '后置 moov 歌手');
    });

    test(
      'skips over-budget FLAC PICTURE block and reads later VORBIS_COMMENT',
      () async {
        // 两个 10MiB 的 PICTURE 块（单块上限 24 位）；第一个读完只剩 6MiB
        // 预算，第二个应被跳过而不是终止扫描。
        const pictureSize = 10 * 1024 * 1024;
        final path = '${tempDir.path}${Platform.pathSeparator}big_picture.flac';
        final comment = _vorbisComment(['TITLE=大图后的标题', 'ARTIST=大图后的歌手']);
        final pictureHeader = [
          0x06,
          (pictureSize >> 16) & 0xFF,
          (pictureSize >> 8) & 0xFF,
          pictureSize & 0xFF,
        ];
        final handle = await File(path).open(mode: FileMode.write);
        try {
          await handle.writeFrom(ascii.encode('fLaC'));
          await handle.writeFrom(pictureHeader);
          // 跳过第一张 10MiB 图片数据，紧接第二个 PICTURE 块头。
          await handle.setPosition(8 + pictureSize);
          await handle.writeFrom(pictureHeader);
          // 跳过第二张 10MiB 图片数据，后面写入 VORBIS_COMMENT 块。
          await handle.setPosition(8 + pictureSize * 2 + 4);
          await handle.writeFrom(_flacBlock(4, comment, last: true));
        } finally {
          await handle.close();
        }

        final tags = await readMusicTags(path);
        expect(tags, isNotNull);
        expect(tags!.title, '大图后的标题');
        expect(tags.artist, '大图后的歌手');
      },
    );

    test(
      'reads standalone ID3v1 and handles huge declared tag sizes',
      () async {
        final v1File = await writeFixture('v1.mp3', [
          ...List<int>.filled(1024, 0x33),
          ..._buildId3v1(
            title: 'V1 文件',
            artist: 'V1 歌手',
            album: 'V1 专辑',
            asUtf8: true,
          ),
        ]);
        final v1Tags = await readMusicTags(v1File.path);
        expect(v1Tags, isNotNull);
        expect(v1Tags!.title, 'V1 文件');
        expect(v1Tags.artist, 'V1 歌手');
        expect(v1Tags.album, 'V1 专辑');

        final header = <int>[
          0x49,
          0x44,
          0x33,
          3,
          0,
          0,
          ..._synchsafe(0x0FFFFFFF),
          ..._id3Frame('TIT2', _id3TextPayload('坏标签', encoding: 3)),
        ];
        final corruptFile = await writeFixture('corrupt.mp3', [
          ...header,
          ...List<int>.filled(64 * 1024, 0),
        ]);
        final corruptTags = await readMusicTags(corruptFile.path);
        expect(corruptTags, isNotNull);
        expect(corruptTags!.title, '坏标签');
      },
    );

    test('missing file, directory, empty and tiny files return null', () async {
      final missingPath = '${tempDir.path}${Platform.pathSeparator}missing.mp3';
      expect(await readMusicTags(missingPath), isNull);
      expect(await readMusicTags(tempDir.path), isNull);

      final emptyFile = await writeFixture('empty.mp3', const []);
      expect(await readMusicTags(emptyFile.path), isNull);

      final tinyFile = await writeFixture('tiny.mp3', const [0x49, 0x44, 0x33]);
      expect(await readMusicTags(tinyFile.path), isNull);
    });

    test('reads embedded lyrics from ID3v2, FLAC and M4A files', () async {
      const lyrics = '[00:01.00]文件歌词\n第二行';
      final id3 = _buildId3v2(
        bodyParts: [
          _id3Frame('TIT2', _id3TextPayload('MP3 歌词标题', encoding: 3)),
          _id3Frame('USLT', _id3LyricsPayload(text: lyrics, encoding: 1)),
        ],
      );
      final mp3File = await writeFixture('lyrics.mp3', [
        ...id3,
        ...List<int>.filled(64 * 1024, 0x55),
      ]);
      final mp3Tags = await readMusicTags(mp3File.path);
      expect(mp3Tags, isNotNull);
      expect(mp3Tags!.title, 'MP3 歌词标题');
      expect(mp3Tags.lyrics, lyrics);

      final flac = _buildFlac([
        (0, List<int>.filled(34, 0)),
        (4, _vorbisComment(['TITLE=FLAC 歌词标题', 'LYRICS=$lyrics'])),
        (1, List<int>.filled(1024, 0)),
      ], audio: List<int>.filled(64 * 1024, 0x22));
      final flacFile = await writeFixture('lyrics.flac', flac);
      final flacTags = await readMusicTags(flacFile.path);
      expect(flacTags, isNotNull);
      expect(flacTags!.title, 'FLAC 歌词标题');
      expect(flacTags.lyrics, lyrics);

      final mp4 = _buildMp4(
        ilst: [
          ..._mp4Item('\u00A9nam', [_mp4Data(1, utf8.encode('M4A 歌词标题'))]),
          ..._mp4Item('\u00A9lyr', [_mp4Data(1, utf8.encode(lyrics))]),
        ],
        mdatAudio: List<int>.filled(64 * 1024, 0x33),
        moovAfterMdat: true,
      );
      final mp4File = await writeFixture('lyrics.m4a', mp4);
      final mp4Tags = await readMusicTags(mp4File.path);
      expect(mp4Tags, isNotNull);
      expect(mp4Tags!.title, 'M4A 歌词标题');
      expect(mp4Tags.lyrics, lyrics);
    });
  });
}
