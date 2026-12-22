import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// 从本地音频文件里解析出的标签字段。
///
/// 文本字段为空时统一为 `null`；封面优先取“正面封面”（ID3 / FLAC 的图片类型 3），
/// 没有正面封面时取第一张图片。源标签没有写 MIME 时会尽量按图片魔数推断，
/// 仍推断不出时 `pictureMime` 为 `null`。
@immutable
class MusicTags {
  const MusicTags({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.trackNumber,
    this.year,
    this.pictureData,
    this.pictureMime,
    this.lyrics,
  });

  /// 没有读取到任何字段时的空结果。
  const MusicTags.empty()
    : title = null,
      artist = null,
      album = null,
      albumArtist = null,
      trackNumber = null,
      year = null,
      pictureData = null,
      pictureMime = null,
      lyrics = null;

  /// 标题（ID3 `TIT2`/`TT2`、FLAC `TITLE`、M4A `©nam`）。
  final String? title;

  /// 歌手；多值（多个帧 / NUL 分隔 / 多个 ARTIST 注释）按 ` / ` 合并。
  final String? artist;

  /// 专辑名（`TALB`/`TAL`、`ALBUM`、`©alb`）。
  final String? album;

  /// 专辑歌手（`TPE2`/`TP2`、`ALBUMARTIST`、`aART`）。
  final String? albumArtist;

  /// 曲目序号（`TRCK` 的 `3/12` 只取 3）。
  final int? trackNumber;

  /// 年份（`TYER`/`TDRC`/`DATE` 里的 4 位数字）。
  final int? year;

  /// 封面图片的原始字节。
  final Uint8List? pictureData;

  /// 封面 MIME 类型，例如 `image/jpeg`。
  final String? pictureMime;

  /// 内嵌歌词原文（ID3 `USLT`/`ULT`、FLAC `LYRICS`/`UNSYNCEDLYRICS`/
  /// `UNSYNCED_LYRICS`、M4A `©lyr`）。保留原始文本与换行，去掉末尾 NUL 与
  /// 前缀 BOM；空白内容视为没有歌词（`null`）。
  final String? lyrics;

  /// 是否带有非空封面。
  bool get hasPicture {
    final data = pictureData;
    return data != null && data.isNotEmpty;
  }

  /// 没有任何可用字段（文本、序号、年份、封面和歌词都为空）。
  bool get isEmpty =>
      title == null &&
      artist == null &&
      album == null &&
      albumArtist == null &&
      trackNumber == null &&
      year == null &&
      !hasPicture &&
      lyrics == null;
}

/// 只解析标签所需的前若干 MB；限制读取量，避免损坏文件声称超大标签时拖垮内存。
const int _maxTagBytes = 16 * 1024 * 1024;

const int _id3v1Bytes = 128;

const List<int> _id3Magic = [0x49, 0x44, 0x33]; // "ID3"
const List<int> _tagMagic = [0x54, 0x41, 0x47]; // "TAG"
const List<int> _flacMagic = [0x66, 0x4C, 0x61, 0x43]; // "fLaC"
const List<int> _ftypMagic = [0x66, 0x74, 0x79, 0x70]; // "ftyp"

final RegExp _digitsPattern = RegExp(r'\d+');
final RegExp _yearPattern = RegExp(r'\d{4}');

/// 解析内存里的音频标签，永不抛出异常。
///
/// 支持：
/// - MP3 / 任意带 ID3v2 的文件：ID3v2.2 / 2.3 / 2.4（文本帧、`USLT`/`ULT`
///   内嵌歌词与 `APIC`/`PIC` 封面），并用文件末尾 128 字节的 ID3v1 补齐缺失字段；
/// - 仅带 ID3v1 的文件；
/// - FLAC：`VORBIS_COMMENT`（含 `LYRICS`/`UNSYNCEDLYRICS`）与 `PICTURE` 元数据块；
/// - MP4 / M4A：`moov.udta.meta.ilst` 下的 `©nam` / `©ART` / `©alb` / `©day` /
///   `aART` / `trkn` / `covr` / `©lyr`。
///
/// 无法识别、截断、损坏或没有任何可用字段时返回 `null`。
MusicTags? parseMusicTags(Uint8List bytes) {
  try {
    if (bytes.length < 4) {
      return null;
    }
    MusicTags? tags;
    if (_matches(bytes, 0, _id3Magic)) {
      tags = _mergeMissing(_parseId3v2(bytes), _parseId3v1Tail(bytes));
    } else if (_matches(bytes, 0, _flacMagic)) {
      tags = _parseFlac(bytes);
    } else if (_looksLikeMp4(bytes)) {
      tags = _parseMp4(bytes);
    } else {
      tags = _parseId3v1Tail(bytes);
    }
    if (tags == null || tags.isEmpty) {
      return null;
    }
    return tags;
  } catch (_) {
    return null;
  }
}

/// 读取文件路径对应的音频标签；只读标签所在的前缀和末尾 128 字节。
///
/// 与 [parseMusicTags] 支持相同的格式。文件不存在、不可读、截断或没有
/// 任何可用标签时返回 `null`，不会抛出异常。
Future<MusicTags?> readMusicTags(String filePath) async {
  RandomAccessFile? handle;
  try {
    handle = await File(filePath).open();
    final length = await handle.length();
    if (length < 4) {
      return null;
    }
    final head = await _readAt(handle, 0, min(length, 16));
    if (head.length < 4) {
      return null;
    }
    if (_matches(head, 0, _id3Magic)) {
      return await _readId3File(handle, length);
    }
    if (_matches(head, 0, _flacMagic)) {
      return await _readFlacFile(handle, length);
    }
    if (_looksLikeMp4(head)) {
      return await _readMp4File(handle, length);
    }
    // 没有可识别的前缀容器，可能只有文件末尾的 ID3v1。
    final v1 = await _readId3v1FromFile(handle, length);
    return v1 == null || v1.isEmpty ? null : v1;
  } catch (_) {
    return null;
  } finally {
    if (handle != null) {
      try {
        await handle.close();
      } catch (_) {
        // 关闭失败不影响已经解析出的结果。
      }
    }
  }
}

// ---------------------------------------------------------------------------
// 文件读取（按需定位，不把整首音频读进内存）
// ---------------------------------------------------------------------------

Future<Uint8List> _readAt(
  RandomAccessFile handle,
  int offset,
  int count,
) async {
  if (count <= 0) {
    return Uint8List(0);
  }
  await handle.setPosition(offset);
  return handle.read(count);
}

Future<MusicTags?> _readId3File(RandomAccessFile handle, int length) async {
  final header = await _readAt(handle, 0, min(length, 10));
  if (header.length < 10 || !_matches(header, 0, _id3Magic)) {
    return _readId3v1Tag(handle, length);
  }
  final version = header[3];
  final flags = header[5];
  final size = _readSynchsafe(header, 6);
  if (size == null || version < 2 || version > 4) {
    return _readId3v1Tag(handle, length);
  }
  var tagBytes = 10 + size;
  if (version == 4 && (flags & 0x10) != 0) {
    tagBytes += 10; // v2.4 的 footer 跟在标签体之后。
  }
  final toRead = min(tagBytes, min(length, _maxTagBytes));
  final bytes = await _readAt(handle, 0, toRead);
  final v2 = _parseId3v2(bytes);
  final v1 = await _readId3v1FromFile(handle, length);
  final merged = _mergeMissing(v2, v1);
  return merged == null || merged.isEmpty ? null : merged;
}

Future<MusicTags?> _readId3v1Tag(RandomAccessFile handle, int length) async {
  final v1 = await _readId3v1FromFile(handle, length);
  return v1 == null || v1.isEmpty ? null : v1;
}

Future<MusicTags?> _readId3v1FromFile(
  RandomAccessFile handle,
  int length,
) async {
  if (length < _id3v1Bytes) {
    return null;
  }
  final tail = await _readAt(handle, length - _id3v1Bytes, _id3v1Bytes);
  return _parseId3v1Tail(tail);
}

Future<MusicTags?> _readFlacFile(RandomAccessFile handle, int length) async {
  final acc = _TagAccumulator();
  var offset = 4;
  var budget = _maxTagBytes;
  var guard = 0;
  while (offset + 4 <= length && budget > 0 && guard < 1024) {
    guard++;
    final header = await _readAt(handle, offset, 4);
    if (header.length < 4) {
      break;
    }
    final isLast = (header[0] & 0x80) != 0;
    final type = header[0] & 0x7F;
    final size = (header[1] << 16) | (header[2] << 8) | header[3];
    if (type == 127) {
      break;
    }
    final dataStart = offset + 4;
    final available = max(length - dataStart, 0);
    if (type == 4 || type == 6) {
      final toRead = min(size, available);
      // 超预算的块整块跳过，继续用剩余预算扫描后续块，避免丢掉后面的
      // VORBIS_COMMENT。
      if (toRead > 0 && toRead <= budget) {
        final data = await _readAt(handle, dataStart, toRead);
        budget -= toRead;
        if (type == 4) {
          _readVorbisComment(data, acc);
        } else {
          _readFlacPicture(data, acc);
        }
      }
    }
    offset = dataStart + size;
    if (isLast) {
      break;
    }
  }
  return acc.build();
}

Future<MusicTags?> _readMp4File(RandomAccessFile handle, int length) async {
  var offset = 0;
  var guard = 0;
  while (offset + 8 <= length && guard < 4096) {
    guard++;
    final header = await _readAt(handle, offset, min(length - offset, 16));
    if (header.length < 8) {
      break;
    }
    var boxSize = _readUint32BE(header, 0);
    final type = latin1.decode(header.sublist(4, 8));
    var headerSize = 8;
    if (boxSize == 1) {
      if (header.length < 16) {
        break;
      }
      final high = _readUint32BE(header, 8);
      final low = _readUint32BE(header, 12);
      if (high > 0x7FFFFFFF) {
        break;
      }
      boxSize = (high << 32) | low;
      headerSize = 16;
    } else if (boxSize == 0) {
      boxSize = length - offset;
    }
    if (boxSize < headerSize) {
      break;
    }
    final remaining = length - offset;
    if (boxSize > remaining && type != 'moov') {
      break;
    }
    // boxSize <= remaining 时才相加，避免 offset + boxSize 溢出。
    final end = boxSize > remaining ? length : offset + boxSize;
    if (type == 'moov') {
      final contentLength = end - offset - headerSize;
      if (contentLength <= 0 || contentLength > _maxTagBytes) {
        return null;
      }
      final content = await _readAt(handle, offset + headerSize, contentLength);
      return _parseMp4Moov(content);
    }
    offset = end;
  }
  return null;
}

// ---------------------------------------------------------------------------
// 通用工具
// ---------------------------------------------------------------------------

bool _matches(Uint8List bytes, int offset, List<int> magic) {
  if (offset < 0 || offset + magic.length > bytes.length) {
    return false;
  }
  for (var i = 0; i < magic.length; i++) {
    if (bytes[offset + i] != magic[i]) {
      return false;
    }
  }
  return true;
}

int _readUint32BE(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

int _readUint32LE(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

int? _readSynchsafe(Uint8List bytes, int offset) {
  if (offset < 0 || offset + 4 > bytes.length) {
    return null;
  }
  final b0 = bytes[offset];
  final b1 = bytes[offset + 1];
  final b2 = bytes[offset + 2];
  final b3 = bytes[offset + 3];
  if (((b0 | b1 | b2 | b3) & 0x80) != 0) {
    return null;
  }
  return (b0 << 21) | (b1 << 14) | (b2 << 7) | b3;
}

bool _isFrameId(Uint8List bytes, int offset, int length) {
  if (offset < 0 || offset + length > bytes.length) {
    return false;
  }
  for (var i = 0; i < length; i++) {
    final byte = bytes[offset + i];
    final upper = byte >= 0x41 && byte <= 0x5A;
    final digit = byte >= 0x30 && byte <= 0x39;
    if (!upper && !digit) {
      return false;
    }
  }
  return true;
}

/// 还原未同步（unsynchronisation）：删掉紧跟在 `0xFF` 后面的 `0x00`。
Uint8List _deunsync(Uint8List bytes) {
  final out = BytesBuilder(copy: false);
  var start = 0;
  var index = 0;
  while (index + 1 < bytes.length) {
    if (bytes[index] == 0xFF && bytes[index + 1] == 0x00) {
      if (index >= start) {
        out.add(Uint8List.sublistView(bytes, start, index + 1));
      }
      index += 2;
      start = index;
    } else {
      index++;
    }
  }
  if (start < bytes.length) {
    out.add(Uint8List.sublistView(bytes, start));
  }
  return out.toBytes();
}

String? _cleanText(String raw) {
  var value = raw;
  if (value.startsWith('\uFEFF')) {
    value = value.substring(1);
  }
  value = value.replaceAll('\u0000', '').trim();
  return value.isEmpty ? null : value;
}

/// 按出现顺序去重；用 Set 避免大量 NUL 分隔值时退化为 O(n²)。
List<String> _splitTextValues(String raw) {
  final values = <String>{};
  for (final part in raw.split('\u0000')) {
    final value = _cleanText(part);
    if (value != null) {
      values.add(value);
    }
  }
  return values.toList();
}

String _decodeUtf8(Uint8List bytes) => utf8.decode(bytes, allowMalformed: true);

/// 无 BOM 时按零字节位置猜 UTF-16 字节序，猜不出时用 [bigEndianDefault]。
String _decodeUtf16(Uint8List bytes, {required bool bigEndianDefault}) {
  if (bytes.isEmpty) {
    return '';
  }
  var start = 0;
  final bool littleEndian;
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    littleEndian = true;
    start = 2;
  } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    littleEndian = false;
    start = 2;
  } else {
    var evenZero = 0;
    var oddZero = 0;
    for (var i = 0; i + 1 < bytes.length && i < 64; i += 2) {
      if (bytes[i] == 0 && bytes[i + 1] != 0) {
        evenZero++;
      } else if (bytes[i] != 0 && bytes[i + 1] == 0) {
        oddZero++;
      }
    }
    if (evenZero > oddZero) {
      littleEndian = false;
    } else if (oddZero > evenZero) {
      littleEndian = true;
    } else {
      littleEndian = !bigEndianDefault;
    }
  }
  final count = (bytes.length - start) ~/ 2;
  final units = Uint16List(count);
  for (var i = 0; i < count; i++) {
    final first = bytes[start + i * 2];
    final second = bytes[start + i * 2 + 1];
    units[i] = littleEndian ? (first | (second << 8)) : ((first << 8) | second);
  }
  return String.fromCharCodes(units);
}

int? _parseTrackNumber(String raw) {
  final match = _digitsPattern.firstMatch(raw);
  if (match == null) {
    return null;
  }
  final parsed = int.tryParse(match.group(0)!);
  return parsed != null && parsed > 0 ? parsed : null;
}

int? _parseYear(String raw) {
  final match = _yearPattern.firstMatch(raw);
  return match == null ? null : int.tryParse(match.group(0)!);
}

int? _firstTrackNumber(List<String> values) {
  for (final value in values) {
    final parsed = _parseTrackNumber(value);
    if (parsed != null) {
      return parsed;
    }
  }
  return null;
}

int? _firstYear(List<String> values) {
  for (final value in values) {
    final parsed = _parseYear(value);
    if (parsed != null) {
      return parsed;
    }
  }
  return null;
}

String? _sniffImageMime(Uint8List data) {
  if (data.length >= 3 &&
      data[0] == 0xFF &&
      data[1] == 0xD8 &&
      data[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (data.length >= 8 &&
      data[0] == 0x89 &&
      data[1] == 0x50 &&
      data[2] == 0x4E &&
      data[3] == 0x47) {
    return 'image/png';
  }
  if (data.length >= 6 &&
      data[0] == 0x47 &&
      data[1] == 0x49 &&
      data[2] == 0x46) {
    return 'image/gif';
  }
  if (data.length >= 2 && data[0] == 0x42 && data[1] == 0x4D) {
    return 'image/bmp';
  }
  return null;
}

// ---------------------------------------------------------------------------
// ID3v1
// ---------------------------------------------------------------------------

MusicTags? _parseId3v1Tail(Uint8List bytes) {
  if (bytes.length < _id3v1Bytes) {
    return null;
  }
  final start = bytes.length - _id3v1Bytes;
  if (!_matches(bytes, start, _tagMagic)) {
    return null;
  }
  String field(int offset, int length) =>
      _decodeLegacyText(bytes.sublist(start + offset, start + offset + length));
  int? track;
  // ID3v1.1：注释字段最后一个字节为 0、倒数第二个字节非 0 时是曲目号。
  if (bytes[start + 125] == 0 && bytes[start + 126] != 0) {
    track = bytes[start + 126];
  }
  final tags = MusicTags(
    title: _cleanText(field(3, 30)),
    artist: _cleanText(field(33, 30)),
    album: _cleanText(field(63, 30)),
    year: _parseYear(field(93, 4)),
    trackNumber: track,
  );
  return tags.isEmpty ? null : tags;
}

/// ID3v1 规定用 ISO-8859-1；一些工具会写 UTF-8，合法的 UTF-8 优先，
/// 否则按 Latin-1 解码（中文 GBK 会变成乱码，但不会抛异常）。
String _decodeLegacyText(Uint8List raw) {
  var end = raw.length;
  for (var i = 0; i < raw.length; i++) {
    if (raw[i] == 0) {
      end = i;
      break;
    }
  }
  while (end > 0 && raw[end - 1] == 0x20) {
    end--;
  }
  if (end <= 0) {
    return '';
  }
  final slice = raw.sublist(0, end);
  if (slice.any((byte) => byte >= 0x80)) {
    try {
      return utf8.decode(slice);
    } on FormatException {
      return latin1.decode(slice);
    }
  }
  return latin1.decode(slice);
}

MusicTags? _mergeMissing(MusicTags? primary, MusicTags? fallback) {
  if (primary == null) {
    return fallback;
  }
  if (fallback == null) {
    return primary;
  }
  return MusicTags(
    title: primary.title ?? fallback.title,
    artist: primary.artist ?? fallback.artist,
    album: primary.album ?? fallback.album,
    albumArtist: primary.albumArtist ?? fallback.albumArtist,
    trackNumber: primary.trackNumber ?? fallback.trackNumber,
    year: primary.year ?? fallback.year,
    pictureData: primary.pictureData ?? fallback.pictureData,
    pictureMime: primary.pictureData != null
        ? primary.pictureMime
        : fallback.pictureMime,
    lyrics: primary.lyrics ?? fallback.lyrics,
  );
}

// ---------------------------------------------------------------------------
// ID3v2
// ---------------------------------------------------------------------------

MusicTags? _parseId3v2(Uint8List bytes) {
  if (bytes.length < 10 || !_matches(bytes, 0, _id3Magic)) {
    return null;
  }
  final version = bytes[3];
  if (version < 2 || version > 4) {
    return null;
  }
  final flags = bytes[5];
  if (version == 2 && (flags & 0x40) != 0) {
    // v2.2 的压缩标记早已废弃，无法安全解析。
    return null;
  }
  final tagSize = _readSynchsafe(bytes, 6);
  if (tagSize == null || tagSize <= 0) {
    return null;
  }
  var bodyEnd = 10 + tagSize;
  if (bodyEnd > bytes.length) {
    bodyEnd = bytes.length;
  }
  if (bodyEnd <= 10) {
    return null;
  }
  var body = Uint8List.sublistView(bytes, 10, bodyEnd);
  final globalUnsync = (flags & 0x80) != 0;
  if (version <= 3 && globalUnsync) {
    body = _deunsync(body);
  }
  var offset = 0;
  if (version >= 3 && (flags & 0x40) != 0) {
    offset = _skipId3ExtendedHeader(body, version);
    if (offset < 0) {
      return null;
    }
  }
  final acc = _TagAccumulator();
  if (version == 2) {
    _readId3v22Frames(body, offset, acc);
  } else {
    _readId3v2Frames(body, offset, version, globalUnsync, acc);
  }
  return acc.build();
}

/// 返回扩展头之后的偏移；结构非法时返回 -1。
int _skipId3ExtendedHeader(Uint8List body, int version) {
  if (body.length < 4) {
    return -1;
  }
  if (version == 4) {
    // v2.4 的扩展头大小是 synchsafe 且包含自身的 4 字节，最小 6。
    final size = _readSynchsafe(body, 0) ?? _readUint32BE(body, 0);
    if (size < 6 || size > body.length) {
      return -1;
    }
    return size;
  }
  // v2.3 的扩展头大小不含自身 4 字节：6（flags + padding size）或 10（含 CRC）。
  final size = _readUint32BE(body, 0);
  if (size < 6 || size + 4 > body.length) {
    return -1;
  }
  return size + 4;
}

void _readId3v22Frames(Uint8List body, int offset, _TagAccumulator acc) {
  var cursor = offset;
  while (cursor + 6 <= body.length) {
    if (!_isFrameId(body, cursor, 3)) {
      break;
    }
    final id = latin1.decode(Uint8List.sublistView(body, cursor, cursor + 3));
    final size =
        (body[cursor + 3] << 16) | (body[cursor + 4] << 8) | body[cursor + 5];
    final dataStart = cursor + 6;
    if (size == 0) {
      cursor = dataStart;
      continue;
    }
    if (dataStart + size > body.length) {
      break;
    }
    _consumeId3Frame(
      acc,
      id,
      Uint8List.sublistView(body, dataStart, dataStart + size),
      2,
    );
    cursor = dataStart + size;
  }
}

/// 帧大小之后的位置是否是合法帧头、填充或标签体结束。
bool _isFrameBoundary(Uint8List body, int pos) {
  if (pos == body.length) {
    return true;
  }
  if (pos < 0 || pos > body.length) {
    return false;
  }
  if (body[pos] == 0) {
    // 填充字节（通常全 0）。
    return true;
  }
  if (pos + 10 > body.length || !_isFrameId(body, pos, 4)) {
    return false;
  }
  final dataStart = pos + 10;
  final remaining = body.length - dataStart;
  final synchsafe = _readSynchsafe(body, pos + 4);
  final bigEndian = _readUint32BE(body, pos + 4);
  final fitsSynchsafe = synchsafe != null && synchsafe <= remaining;
  return fitsSynchsafe || bigEndian <= remaining;
}

/// ID3v2.4 帧大小：优先按 synchsafe 解释；若游标落在负载中间（不是合法帧头/
/// 填充/结束），而按 32 位大端解释后边界合法，则采用大端尺寸（兼容写入器错误）。
int _readId3v24FrameSize(Uint8List body, int cursor) {
  final synchsafe = _readSynchsafe(body, cursor + 4);
  final bigEndian = _readUint32BE(body, cursor + 4);
  if (synchsafe == null) {
    return bigEndian;
  }
  if (synchsafe == bigEndian) {
    return synchsafe;
  }
  if (_isFrameBoundary(body, cursor + 10 + synchsafe)) {
    return synchsafe;
  }
  if (_isFrameBoundary(body, cursor + 10 + bigEndian)) {
    return bigEndian;
  }
  return synchsafe;
}

void _readId3v2Frames(
  Uint8List body,
  int offset,
  int version,
  bool globalUnsync,
  _TagAccumulator acc,
) {
  var cursor = offset;
  while (cursor + 10 <= body.length) {
    if (!_isFrameId(body, cursor, 4)) {
      break;
    }
    final id = latin1.decode(Uint8List.sublistView(body, cursor, cursor + 4));
    final size = version == 4
        ? _readId3v24FrameSize(body, cursor)
        : _readUint32BE(body, cursor + 4);
    // 两个 flags 字节中的第二个是格式标志；第一个是状态标志，不影响载荷。
    final formatFlags = body[cursor + 9];
    final dataStart = cursor + 10;
    if (size == 0) {
      cursor = dataStart;
      continue;
    }
    if (dataStart + size > body.length) {
      // 帧被截断：保留前面已经解析的帧，停止解析，避免把尾部垃圾当帧读。
      break;
    }
    var data = Uint8List.sublistView(body, dataStart, dataStart + size);
    if (version == 3) {
      // 压缩(0x80) / 加密(0x40) / 分组(0x20) 的载荷需要额外还原，整帧跳过。
      if ((formatFlags & 0xE0) != 0) {
        cursor = dataStart + size;
        continue;
      }
    } else {
      // v2.4：分组(0x40) / 压缩(0x08) / 加密(0x04) / 数据长度指示(0x01) 跳过。
      if ((formatFlags & 0x4D) != 0) {
        cursor = dataStart + size;
        continue;
      }
      if ((formatFlags & 0x02) != 0 || globalUnsync) {
        data = _deunsync(data);
      }
    }
    _consumeId3Frame(acc, id, data, version);
    cursor = dataStart + size;
  }
}

void _consumeId3Frame(
  _TagAccumulator acc,
  String id,
  Uint8List data,
  int version,
) {
  if (version == 2) {
    switch (id) {
      case 'TT2':
        acc.addTitle(_decodeId3Text(data));
      case 'TP1':
        acc.addArtist(_decodeId3Text(data));
      case 'TAL':
        acc.addAlbum(_decodeId3Text(data));
      case 'TP2':
        acc.addAlbumArtist(_decodeId3Text(data));
      case 'TRK':
        acc.addTrackNumber(_firstTrackNumber(_decodeId3Text(data)));
      case 'TYE':
        acc.addYear(_firstYear(_decodeId3Text(data)));
      case 'PIC':
        _consumeId3Picture(acc, data, 2);
      case 'ULT':
        _consumeId3Lyrics(acc, data);
      default:
        break;
    }
    return;
  }
  switch (id) {
    case 'TIT2':
      acc.addTitle(_decodeId3Text(data));
    case 'TPE1':
      acc.addArtist(_decodeId3Text(data));
    case 'TALB':
      acc.addAlbum(_decodeId3Text(data));
    case 'TPE2':
      acc.addAlbumArtist(_decodeId3Text(data));
    case 'TRCK':
      acc.addTrackNumber(_firstTrackNumber(_decodeId3Text(data)));
    case 'TYER':
    case 'TDRC':
      acc.addYear(_firstYear(_decodeId3Text(data)));
    case 'APIC':
      _consumeId3Picture(acc, data, 4);
    case 'USLT':
      _consumeId3Lyrics(acc, data);
    default:
      break;
  }
}

/// 按 ID3 编码字节解码文本（不拆分 NUL，也不去掉空白）。
/// 编码字节：0=Latin-1、1=UTF-16（带 BOM）、2=UTF-16BE、3=UTF-8。
String _decodeId3Encoded(int encoding, Uint8List bytes) {
  return switch (encoding) {
    0 => latin1.decode(bytes),
    1 => _decodeUtf16(bytes, bigEndianDefault: false),
    2 => _decodeUtf16(bytes, bigEndianDefault: true),
    3 => _decodeUtf8(bytes),
    _ => latin1.decode(bytes),
  };
}

List<String> _decodeId3Text(Uint8List frame) {
  if (frame.isEmpty) {
    return const <String>[];
  }
  final decoded = _decodeId3Encoded(frame[0], Uint8List.sublistView(frame, 1));
  return _splitTextValues(decoded);
}

/// `USLT` / `ULT`：编码(1) + 语言(3) + 以 NUL 结尾的描述 + 歌词正文。
/// 结构损坏（缺描述终止符、缺正文）时安全跳过；第一条非空歌词生效。
void _consumeId3Lyrics(_TagAccumulator acc, Uint8List frame) {
  if (frame.length < 4) {
    return;
  }
  final encoding = frame[0];
  final textStart = _skipDescription(frame, 4, encoding);
  if (textStart == null || textStart >= frame.length) {
    return;
  }
  acc.addLyrics(
    _decodeId3Encoded(encoding, Uint8List.sublistView(frame, textStart)),
  );
}

void _consumeId3Picture(_TagAccumulator acc, Uint8List frame, int version) {
  if (version == 2) {
    // v2.2 PIC：编码(1) + 图片格式(3) + 图片类型(1) + 描述 + 数据。
    if (frame.length < 6) {
      return;
    }
    final encoding = frame[0];
    final format = latin1.decode(frame.sublist(1, 4)).toUpperCase();
    final pictureType = frame[4];
    final dataStart = _skipDescription(frame, 5, encoding);
    if (dataStart == null || dataStart >= frame.length) {
      return;
    }
    final data = frame.sublist(dataStart);
    acc.addPicture(
      data: data,
      mime: _mimeFromPicFormat(format) ?? _sniffImageMime(data),
      isFrontCover: pictureType == 3,
    );
    return;
  }
  // APIC：编码(1) + MIME(Latin-1, 0 结尾) + 图片类型(1) + 描述 + 数据。
  if (frame.length < 4) {
    return;
  }
  final encoding = frame[0];
  final mimeEnd = frame.indexOf(0, 1);
  if (mimeEnd < 0 || mimeEnd + 1 >= frame.length) {
    return;
  }
  final mime = latin1.decode(frame.sublist(1, mimeEnd)).trim();
  final pictureType = frame[mimeEnd + 1];
  final dataStart = _skipDescription(frame, mimeEnd + 2, encoding);
  if (dataStart == null || dataStart >= frame.length) {
    return;
  }
  final data = frame.sublist(dataStart);
  acc.addPicture(
    data: data,
    mime: mime.isEmpty ? _sniffImageMime(data) : mime,
    isFrontCover: pictureType == 3,
  );
}

/// 跳过以 [encoding] 编码的描述字符串及其结尾 NUL，返回图片数据起始偏移。
int? _skipDescription(Uint8List frame, int start, int encoding) {
  if (encoding == 1 || encoding == 2) {
    var index = start;
    while (index + 1 < frame.length) {
      if (frame[index] == 0 && frame[index + 1] == 0) {
        return index + 2;
      }
      index += 2;
    }
    return null;
  }
  final terminator = frame.indexOf(0, start);
  return terminator < 0 ? null : terminator + 1;
}

String? _mimeFromPicFormat(String format) {
  switch (format) {
    case 'JPG':
    case 'JPEG':
      return 'image/jpeg';
    case 'PNG':
      return 'image/png';
    case 'GIF':
      return 'image/gif';
    case 'BMP':
      return 'image/bmp';
    default:
      return null;
  }
}

// ---------------------------------------------------------------------------
// FLAC
// ---------------------------------------------------------------------------

MusicTags? _parseFlac(Uint8List bytes) {
  if (bytes.length < 4 || !_matches(bytes, 0, _flacMagic)) {
    return null;
  }
  final acc = _TagAccumulator();
  var offset = 4;
  var guard = 0;
  while (offset + 4 <= bytes.length && guard < 1024) {
    guard++;
    final header = bytes[offset];
    final isLast = (header & 0x80) != 0;
    final type = header & 0x7F;
    final size =
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    if (type == 127) {
      break;
    }
    final dataStart = offset + 4;
    final dataEnd = dataStart + size;
    if (dataEnd > bytes.length) {
      // 截断的元数据块：把可见部分交给解析器，有界读取后停止。
      final partial = Uint8List.sublistView(bytes, dataStart, bytes.length);
      if (type == 4) {
        _readVorbisComment(partial, acc);
      } else if (type == 6) {
        _readFlacPicture(partial, acc);
      }
      break;
    }
    final block = Uint8List.sublistView(bytes, dataStart, dataEnd);
    if (type == 4) {
      _readVorbisComment(block, acc);
    } else if (type == 6) {
      _readFlacPicture(block, acc);
    }
    offset = dataEnd;
    if (isLast) {
      break;
    }
  }
  return acc.build();
}

void _readVorbisComment(Uint8List block, _TagAccumulator acc) {
  var offset = 0;
  if (offset + 4 > block.length) {
    return;
  }
  final vendorLength = _readUint32LE(block, offset);
  offset += 4;
  if (vendorLength > block.length - offset) {
    return;
  }
  offset += vendorLength;
  if (offset + 4 > block.length) {
    return;
  }
  final count = _readUint32LE(block, offset);
  offset += 4;
  for (var i = 0; i < count && offset + 4 <= block.length; i++) {
    final length = _readUint32LE(block, offset);
    offset += 4;
    if (length > block.length - offset) {
      return;
    }
    final entry = utf8.decode(
      block.sublist(offset, offset + length),
      allowMalformed: true,
    );
    offset += length;
    final equals = entry.indexOf('=');
    if (equals <= 0) {
      continue;
    }
    final key = entry.substring(0, equals).trim().toUpperCase();
    final value = entry.substring(equals + 1);
    if (key.isEmpty || value.trim().isEmpty) {
      continue;
    }
    acc.addVorbisField(key, value);
  }
}

void _readFlacPicture(Uint8List block, _TagAccumulator acc) {
  var offset = 0;
  if (offset + 8 > block.length) {
    return;
  }
  final pictureType = _readUint32BE(block, offset);
  offset += 4;
  final mimeLength = _readUint32BE(block, offset);
  offset += 4;
  if (mimeLength > block.length - offset) {
    return;
  }
  final mime = latin1.decode(block.sublist(offset, offset + mimeLength)).trim();
  offset += mimeLength;
  if (offset + 4 > block.length) {
    return;
  }
  final descriptionLength = _readUint32BE(block, offset);
  offset += 4;
  if (descriptionLength > block.length - offset) {
    return;
  }
  offset += descriptionLength;
  // 宽、高、色深、索引色数各 4 字节，随后是图片数据长度。
  if (offset + 20 > block.length) {
    return;
  }
  offset += 16;
  final dataLength = _readUint32BE(block, offset);
  offset += 4;
  if (dataLength == 0 || dataLength > block.length - offset) {
    return;
  }
  final data = block.sublist(offset, offset + dataLength);
  acc.addPicture(
    data: data,
    mime: mime.isEmpty ? _sniffImageMime(data) : mime,
    isFrontCover: pictureType == 3,
  );
}

// ---------------------------------------------------------------------------
// MP4 / M4A（moov.udta.meta.ilst）
// ---------------------------------------------------------------------------

bool _looksLikeMp4(Uint8List bytes) =>
    bytes.length >= 8 && _matches(bytes, 4, _ftypMagic);

MusicTags? _parseMp4(Uint8List bytes) {
  var offset = 0;
  var guard = 0;
  while (offset + 8 <= bytes.length && guard < 4096) {
    guard++;
    final box = _readBoxHeader(bytes, offset, bytes.length);
    if (box == null) {
      break;
    }
    if (box.type == 'moov') {
      return _parseMp4Moov(
        Uint8List.sublistView(bytes, box.contentStart, box.end),
      );
    }
    if (box.end <= offset) {
      break;
    }
    offset = box.end;
  }
  return null;
}

({String type, int contentStart, int end})? _readBoxHeader(
  Uint8List bytes,
  int offset,
  int limit,
) {
  if (offset < 0 || limit > bytes.length || offset + 8 > limit) {
    return null;
  }
  var size = _readUint32BE(bytes, offset);
  final type = latin1.decode(bytes.sublist(offset + 4, offset + 8));
  var headerSize = 8;
  if (size == 1) {
    if (offset + 16 > limit) {
      return null;
    }
    final high = _readUint32BE(bytes, offset + 8);
    final low = _readUint32BE(bytes, offset + 12);
    if (high > 0x7FFFFFFF) {
      // 超出 63 位可表示的正整数范围，视为畸形盒。
      return null;
    }
    size = (high << 32) | low;
    headerSize = 16;
  } else if (size == 0) {
    size = limit - offset;
  }
  if (size < headerSize) {
    return null;
  }
  // 先比较再相加，避免 offset + size 在 64 位整数上回绕。
  if (size > limit - offset) {
    return (type: type, contentStart: offset + headerSize, end: limit);
  }
  return (type: type, contentStart: offset + headerSize, end: offset + size);
}

bool _looksLikeBoxAt(Uint8List bytes, int offset) {
  final limit = bytes.length;
  if (offset < 0 || limit - offset < 8) {
    return false;
  }
  for (var i = 4; i < 8; i++) {
    final byte = bytes[offset + i];
    if (byte < 0x20 || byte > 0x7E) {
      return false;
    }
  }
  final size = _readUint32BE(bytes, offset);
  if (size == 0) {
    return true;
  }
  if (size == 1) {
    if (limit - offset < 16) {
      return false;
    }
    final high = _readUint32BE(bytes, offset + 8);
    final low = _readUint32BE(bytes, offset + 12);
    if (high > 0x7FFFFFFF) {
      return false;
    }
    final large = (high << 32) | low;
    return large >= 16 && large <= limit - offset;
  }
  return size >= 8 && size <= limit - offset;
}

MusicTags? _parseMp4Moov(Uint8List moov) {
  final acc = _TagAccumulator();
  var offset = 0;
  var guard = 0;
  while (offset + 8 <= moov.length && guard < 1024) {
    guard++;
    final box = _readBoxHeader(moov, offset, moov.length);
    if (box == null) {
      break;
    }
    if (box.type == 'udta') {
      _parseMp4Udta(
        Uint8List.sublistView(moov, box.contentStart, box.end),
        acc,
      );
    } else if (box.type == 'meta') {
      _parseMp4Meta(
        Uint8List.sublistView(moov, box.contentStart, box.end),
        acc,
      );
    }
    if (box.end <= offset) {
      break;
    }
    offset = box.end;
  }
  return acc.build();
}

void _parseMp4Udta(Uint8List udta, _TagAccumulator acc) {
  var offset = 0;
  var guard = 0;
  while (offset + 8 <= udta.length && guard < 1024) {
    guard++;
    final box = _readBoxHeader(udta, offset, udta.length);
    if (box == null) {
      break;
    }
    if (box.type == 'meta') {
      _parseMp4Meta(
        Uint8List.sublistView(udta, box.contentStart, box.end),
        acc,
      );
    } else if (box.type == 'ilst') {
      _parseMp4Ilst(
        Uint8List.sublistView(udta, box.contentStart, box.end),
        acc,
      );
    }
    if (box.end <= offset) {
      break;
    }
    offset = box.end;
  }
}

void _parseMp4Meta(Uint8List meta, _TagAccumulator acc) {
  var offset = _mp4MetaContentStart(meta);
  var guard = 0;
  while (offset + 8 <= meta.length && guard < 1024) {
    guard++;
    final box = _readBoxHeader(meta, offset, meta.length);
    if (box == null) {
      break;
    }
    if (box.type == 'ilst') {
      _parseMp4Ilst(
        Uint8List.sublistView(meta, box.contentStart, box.end),
        acc,
      );
    }
    if (box.end <= offset) {
      break;
    }
    offset = box.end;
  }
}

int _mp4MetaContentStart(Uint8List meta) {
  // ISO BMFF 的 meta 是 FullBox（前 4 字节 version/flags）；QuickTime 旧文件
  // 可能没有这 4 字节，按子盒子的位置回退。
  if (_looksLikeBoxAt(meta, 4)) {
    return 4;
  }
  if (_looksLikeBoxAt(meta, 0)) {
    return 0;
  }
  return min(meta.length, 4);
}

void _parseMp4Ilst(Uint8List ilst, _TagAccumulator acc) {
  var offset = 0;
  var guard = 0;
  while (offset + 8 <= ilst.length && guard < 1024) {
    guard++;
    final item = _readBoxHeader(ilst, offset, ilst.length);
    if (item == null) {
      break;
    }
    var inner = item.contentStart;
    var innerGuard = 0;
    while (inner + 8 <= item.end && innerGuard < 64) {
      innerGuard++;
      final dataBox = _readBoxHeader(ilst, inner, item.end);
      if (dataBox == null) {
        break;
      }
      if (dataBox.type == 'data') {
        _consumeMp4Data(
          acc,
          item.type,
          Uint8List.sublistView(ilst, dataBox.contentStart, dataBox.end),
        );
      }
      if (dataBox.end <= inner) {
        break;
      }
      inner = dataBox.end;
    }
    if (item.end <= offset) {
      break;
    }
    offset = item.end;
  }
}

void _consumeMp4Data(_TagAccumulator acc, String item, Uint8List payload) {
  // data 盒：4 字节类型指示 + 4 字节 locale + 载荷。
  if (payload.length < 8) {
    return;
  }
  final dataType = _readUint32BE(payload, 0);
  final value = Uint8List.sublistView(payload, 8, payload.length);
  switch (item) {
    case '\u00A9nam':
      acc.addTitle(_decodeMp4Text(dataType, value));
    case '\u00A9ART':
      acc.addArtist(_decodeMp4Text(dataType, value));
    case '\u00A9alb':
      acc.addAlbum(_decodeMp4Text(dataType, value));
    case 'aART':
      acc.addAlbumArtist(_decodeMp4Text(dataType, value));
    case '\u00A9lyr':
      acc.addLyrics(_decodeMp4RawText(dataType, value));
    case '\u00A9day':
      acc.addYear(_firstYear(_decodeMp4Text(dataType, value)));
    case 'trkn':
      if (value.length >= 4) {
        final number = (value[2] << 8) | value[3];
        acc.addTrackNumber(number > 0 ? number : null);
      }
    case 'covr':
      final mime = switch (dataType) {
        13 => 'image/jpeg',
        14 => 'image/png',
        _ => _sniffImageMime(value),
      };
      acc.addPicture(
        data: value.isEmpty ? null : Uint8List.fromList(value),
        mime: mime,
        isFrontCover: true,
      );
    default:
      break;
  }
}

String _decodeMp4RawText(int dataType, Uint8List payload) => switch (dataType) {
  2 => _decodeUtf16(payload, bigEndianDefault: true),
  _ => _decodeUtf8(payload),
};

List<String> _decodeMp4Text(int dataType, Uint8List payload) =>
    _splitTextValues(_decodeMp4RawText(dataType, payload));

// ---------------------------------------------------------------------------
// 标签累积器
// ---------------------------------------------------------------------------

/// 内嵌歌词文本上限（UTF-16 code unit）；超出部分截断，避免畸形标签撑爆内存。
const int _maxLyricsChars = 64 * 1024;

class _TagAccumulator {
  String? title;
  String? album;
  String? lyrics;
  int? trackNumber;
  int? year;
  final Set<String> artists = <String>{};
  final Set<String> albumArtists = <String>{};
  Uint8List? _firstPictureData;
  String? _firstPictureMime;
  Uint8List? _frontPictureData;
  String? _frontPictureMime;

  void addTitle(Iterable<String> values) {
    if (title != null) {
      return;
    }
    for (final raw in values) {
      final value = _cleanText(raw);
      if (value != null) {
        title = value;
        return;
      }
    }
  }

  void addAlbum(Iterable<String> values) {
    if (album != null) {
      return;
    }
    for (final raw in values) {
      final value = _cleanText(raw);
      if (value != null) {
        album = value;
        return;
      }
    }
  }

  void addArtist(Iterable<String> values) {
    _appendUnique(values, artists);
  }

  void addAlbumArtist(Iterable<String> values) {
    _appendUnique(values, albumArtists);
  }

  void addTrackNumber(int? value) {
    if (trackNumber == null && value != null && value > 0) {
      trackNumber = value;
    }
  }

  void addYear(int? value) {
    if (year == null && value != null && value > 0) {
      year = value;
    }
  }

  /// 第一条非空歌词生效；保留原文与换行，只去掉末尾 NUL 和开头的 BOM，
  /// 超过 [_maxLyricsChars] 时截断。
  void addLyrics(String raw) {
    if (lyrics != null) {
      return;
    }
    var end = raw.length;
    while (end > 0 && raw.codeUnitAt(end - 1) == 0) {
      end--;
    }
    var value = raw.substring(0, end);
    if (value.startsWith('\uFEFF')) {
      value = value.substring(1);
    }
    if (value.trim().isEmpty) {
      return;
    }
    if (value.length > _maxLyricsChars) {
      var cut = _maxLyricsChars;
      final last = value.codeUnitAt(cut - 1);
      if (last >= 0xD800 && last <= 0xDBFF) {
        cut--;
      }
      value = value.substring(0, cut);
    }
    lyrics = value;
  }

  void addPicture({
    required Uint8List? data,
    String? mime,
    required bool isFrontCover,
  }) {
    if (data == null || data.isEmpty) {
      return;
    }
    final cleanMime = mime == null || mime.trim().isEmpty ? null : mime.trim();
    if (_firstPictureData == null) {
      _firstPictureData = data;
      _firstPictureMime = cleanMime;
    }
    if (isFrontCover && _frontPictureData == null) {
      _frontPictureData = data;
      _frontPictureMime = cleanMime;
    }
  }

  void addVorbisField(String key, String value) {
    switch (key) {
      case 'TITLE':
        addTitle(_splitTextValues(value));
      case 'ARTIST':
        addArtist(_splitTextValues(value));
      case 'ALBUM':
        addAlbum(_splitTextValues(value));
      case 'ALBUMARTIST':
      case 'ALBUM ARTIST':
      case 'ALBUM_ARTIST':
        addAlbumArtist(_splitTextValues(value));
      case 'TRACKNUMBER':
        addTrackNumber(_parseTrackNumber(value));
      case 'DATE':
      case 'YEAR':
        addYear(_parseYear(value));
      case 'LYRICS':
      case 'UNSYNCEDLYRICS':
      case 'UNSYNCED LYRICS':
      case 'UNSYNCED_LYRICS':
        addLyrics(value);
      default:
        break;
    }
  }

  MusicTags? build() {
    final artist = artists.isEmpty ? null : artists.join(' / ');
    final albumArtist = albumArtists.isEmpty ? null : albumArtists.join(' / ');
    final pictureData = _frontPictureData ?? _firstPictureData;
    final pictureMime = _frontPictureData != null
        ? _frontPictureMime
        : _firstPictureMime;
    final tags = MusicTags(
      title: title,
      artist: artist,
      album: album,
      albumArtist: albumArtist,
      trackNumber: trackNumber,
      year: year,
      pictureData: pictureData,
      pictureMime: pictureData == null ? null : pictureMime,
      lyrics: lyrics,
    );
    return tags.isEmpty ? null : tags;
  }

  static void _appendUnique(Iterable<String> values, Set<String> target) {
    for (final raw in values) {
      final value = _cleanText(raw);
      if (value != null) {
        target.add(value);
      }
    }
  }
}
