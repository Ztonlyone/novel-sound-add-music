import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' show gbk;
import 'package:flutter/foundation.dart';

/// 增强 LRC 内联标签解析出的逐词时间片段。
///
/// [timestamp] 是**已应用 `[offset:]` 后的有效时间**，可直接与播放位置比较。
@immutable
class LrcWord {
  const LrcWord({required this.timestamp, required this.text});

  /// 有效时间（已应用 `[offset:]`）。
  final Duration timestamp;

  /// 该词片段的文本；所有词拼接后严格等于所在 [LrcLine.text]。
  final String text;

  /// 与计划文档命名兼容的别名。
  Duration get time => timestamp;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LrcWord && other.timestamp == timestamp && other.text == text;

  @override
  int get hashCode => Object.hash(timestamp, text);

  @override
  String toString() => 'LrcWord(${timestamp.inMilliseconds}ms, "$text")';
}

/// 一行已解析的 LRC 歌词。
///
/// [timestamp] 是**已应用 `[offset:]` 后的有效时间**：原始时间减去
/// `metadata.offsetMs`（正值表示歌词提前显示），可直接与播放位置比较，
/// 也可直接作为点击跳转的 seek 目标。
@immutable
class LrcLine {
  const LrcLine({
    required this.timestamp,
    required this.text,
    this.words = const <LrcWord>[],
    this.wordEnd,
  });

  /// 有效显示时间（已应用 `[offset:]`；负数允许，表示早于 0 秒）。
  final Duration timestamp;

  /// 歌词文本：已去除首尾空白、行首时间标签以及 `<mm:ss.xx>` 内联标签。
  /// 空字符串（空白文本行）代表间奏等占位行，保留在时间轴上但不参与高亮。
  final String text;

  /// 逐词时间片段（不可变列表）；没有内联标签时为 `const []`。
  final List<LrcWord> words;

  /// 行尾内联结束标签的时间（已应用 `[offset:]`）；无则 `null`。
  final Duration? wordEnd;

  /// 与计划文档命名兼容的别名。
  Duration get time => timestamp;

  /// 是否带逐词时间标签。
  bool get hasWordTimings => words.isNotEmpty;

  /// 空文本占位行。
  bool get isBlank => text.trim().isEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LrcLine &&
          other.timestamp == timestamp &&
          other.text == text &&
          listEquals(other.words, words) &&
          other.wordEnd == wordEnd;

  @override
  int get hashCode =>
      Object.hash(timestamp, text, Object.hashAll(words), wordEnd);

  @override
  String toString() {
    final extras = <String>[
      if (words.isNotEmpty) 'words: ${words.length}',
      if (wordEnd != null) 'wordEnd: ${wordEnd!.inMilliseconds}ms',
    ];
    return 'LrcLine(${timestamp.inMilliseconds}ms, "$text"'
        '${extras.isEmpty ? '' : ', ${extras.join(', ')}'})';
  }
}

/// LRC 头部的元数据标签（`[ti:]`、`[ar:]`、`[al:]`、`[by:]`、`[offset:]`）。
///
/// 同一个标签出现多次时保留第一个非空值；非法值忽略。
@immutable
class LrcMetadata {
  const LrcMetadata({
    this.title,
    this.artist,
    this.album,
    this.by,
    this.offsetMs = 0,
  });

  /// 没有任何字段时的空元数据。
  static const LrcMetadata empty = LrcMetadata();

  /// 标题（`[ti:...]`）。
  final String? title;

  /// 歌手（`[ar:...]`）。
  final String? artist;

  /// 专辑（`[al:...]`）。
  final String? album;

  /// 制作者（`[by:...]`）。
  final String? by;

  /// `[offset:±ms]` 的原始毫秒值（默认 0）。
  ///
  /// 按 LRC 惯例，正值让歌词**提前**显示：有效时间 = 原始时间 - offsetMs。
  /// 超出 ±24 小时或非整数的 offset 会被忽略。
  final int offsetMs;

  bool get isEmpty =>
      title == null &&
      artist == null &&
      album == null &&
      by == null &&
      offsetMs == 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LrcMetadata &&
          other.title == title &&
          other.artist == artist &&
          other.album == album &&
          other.by == by &&
          other.offsetMs == offsetMs;

  @override
  int get hashCode => Object.hash(title, artist, album, by, offsetMs);

  @override
  String toString() =>
      'LrcMetadata(title: $title, artist: $artist, album: $album, '
      'by: $by, offsetMs: $offsetMs)';
}

/// 解析后的 LRC 文档。
///
/// [lines] 按 [LrcLine.timestamp] 升序；时间戳相同的行保持输入出现顺序
/// （稳定排序，不丢弃；查询时取最后一条满足条件的非空行）。
@immutable
class LrcDocument {
  const LrcDocument({
    required this.lines,
    this.metadata = LrcMetadata.empty,
    this.synced = true,
  });

  /// 按时间升序排列的歌词行。
  final List<LrcLine> lines;

  final LrcMetadata metadata;

  /// 是否带同步时间标签。没有行时间标签的纯文本歌词为 `false`，
  /// 此时 [lines] 每行的 timestamp 都是 [Duration.zero]，且
  /// [lineIndexAt] / [lineAt] 始终返回 -1 / `null`。
  final bool synced;

  /// 没有任何歌词行（元数据可能存在）。
  bool get isEmpty => lines.isEmpty;

  // 兼容计划文档中的文档级元数据访问方式。
  String? get title => metadata.title;
  String? get artist => metadata.artist;
  String? get album => metadata.album;
  String? get by => metadata.by;
  int get offsetMs => metadata.offsetMs;

  /// `[offset:]` 对应的时长。
  Duration get effectiveOffset => Duration(milliseconds: offsetMs);

  /// 返回 [position] 时正在显示的行；早于首行、空文档或非同步歌词返回
  /// `null`。
  LrcLine? lineAt(Duration position) {
    final index = lineIndexAt(position);
    return index < 0 ? null : lines[index];
  }

  /// 返回 [position] 时应高亮的行下标（二分查找）。
  ///
  /// 语义：有效时间 <= [position] 的最后一**非空**文本行（文本为空的占位
  /// 行不参与高亮）；位置早于首行、非同步歌词或文档为空时返回 -1。
  int lineIndexAt(Duration position) {
    if (!synced || lines.isEmpty) {
      return -1;
    }
    var low = 0;
    var high = lines.length - 1;
    var found = -1;
    while (low <= high) {
      final mid = low + ((high - low) >> 1);
      if (lines[mid].timestamp <= position) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    while (found >= 0) {
      if (!lines[found].isBlank) {
        return found;
      }
      found--;
    }
    return -1;
  }

  /// 计划文档中的命名，等价于 [lineIndexAt]。
  int activeIndexAt(Duration position) => lineIndexAt(position);

  /// 可选：当前行之后下一非空行的开始时间（预滚动用）。
  ///
  /// [activeIndex] 为 -1 时返回首个非空行时间；没有后续行、空文档或
  /// 非同步歌词时返回 `null`。
  Duration? nextLineStart(int activeIndex) {
    if (!synced || lines.isEmpty) {
      return null;
    }
    var start = activeIndex + 1;
    if (activeIndex < 0) {
      start = 0;
    }
    for (var i = start; i < lines.length; i++) {
      if (!lines[i].isBlank) {
        return lines[i].timestamp;
      }
    }
    return null;
  }
}

/// 纯 Dart LRC 解析器，永不抛出异常。
///
/// 支持的语法：
/// - 行首一个或多个时间标签 `[mm:ss]`、`[mm:ss.xx]`、`[mm:ss.xxx]`、
///   `[mm:ss:xx]`；多标签展开为多行同文本。分钟 1–3 位（可超过 59，最大
///   999），秒 1–2 位；小数 1 位按十分之一秒（×100ms）、2 位按厘秒
///   （×10ms）、3 位按毫秒。`[hh:mm:ss]` 会被解释为 `[mm:ss:xx]`（不支持
///   小时格式）。
/// - 元数据 `[ti:]`、`[ar:]`、`[al:]`、`[by:]`、`[offset:±ms]`（键不区分
///   大小写）；其他 `[xx:...]` 形式标签忽略。
/// - 行内增强标签 `<mm:ss.xx>` 会被剥离。
/// - `[offset:]` 语义：正值让歌词提前显示，有效时间 = 原始时间 - offset。
///   [LrcLine.timestamp] 保存的就是有效时间。
/// - 没有任何时间标签但存在非空文本时按非同步歌词解析（`synced = false`，
///   每行 timestamp 为 0）；同时存在时间标签时，纯文本行被忽略。
/// - 空文本时间行保留作间奏占位，不参与高亮。
/// - 兼容 `\r\n` / `\r` / `\n`、BOM、NUL 字节清理。
abstract final class LrcParser {
  /// [parseFile] 最多读取的字节数（512 KiB），防止超大文件拖垮内存。
  static const int maxFileBytes = 512 * 1024;

  static const int _maxAbsOffsetMs = 24 * 60 * 60 * 1000;

  static final RegExp _lineBreakPattern = RegExp(r'\r\n|\r|\n');
  static final RegExp _timestampPattern = RegExp(
    r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]',
  );
  static final RegExp _metadataPattern = RegExp(r'^\[([A-Za-z]+):(.*)\]$');
  static final RegExp _genericTagPattern = RegExp(r'^\[[^\[\]:]+:.*\]$');
  static final RegExp _inlineTimePattern = RegExp(
    r'<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>',
  );
  static final RegExp _offsetPattern = RegExp(r'^[+-]?\d+$');

  /// 解析文本形式的 LRC，永不抛出异常；空输入返回空文档。
  static LrcDocument parse(String input) {
    try {
      return _parseDocument(input);
    } catch (_) {
      return const LrcDocument(lines: <LrcLine>[]);
    }
  }

  /// 解码字节并解析为 LRC 文档，永不抛出异常。
  static LrcDocument parseBytes(List<int> bytes) =>
      parse(decodeLrcBytes(bytes));

  /// 解码字节为字符串；[decodeLrcBytes] 的静态别名。
  static String decodeBytes(List<int> bytes) => decodeLrcBytes(bytes);

  /// 从文件读取并解析 LRC；最多读取 [maxFileBytes] 字节。
  ///
  /// 文件不存在、路径为空或读取失败时返回 `null`；空文件返回空文档。
  static Future<LrcDocument?> parseFile(String path) async {
    RandomAccessFile? handle;
    try {
      if (path.trim().isEmpty) {
        return null;
      }
      if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
        return null;
      }
      handle = await File(path).open();
      final length = await handle.length();
      if (length <= 0) {
        return const LrcDocument(lines: <LrcLine>[]);
      }
      final count = length > maxFileBytes ? maxFileBytes : length;
      final bytes = await handle.read(count);
      // 截断位置可能落在 UTF-8 多字节字符中间：先裁掉尾部不完整序列，
      // 否则严格 UTF-8 解码失败后会误走 GBK 回退，把整份歌词解成乱码。
      final safeBytes = length > maxFileBytes
          ? _trimIncompleteUtf8Tail(bytes)
          : bytes;
      return parseBytes(safeBytes);
    } catch (_) {
      return null;
    } finally {
      if (handle != null) {
        try {
          await handle.close();
        } catch (_) {
          // 关闭失败不影响已解析结果。
        }
      }
    }
  }

  static LrcDocument _parseDocument(String input) {
    var text = input;
    while (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    if (text.contains('\u0000')) {
      text = text.replaceAll('\u0000', '');
    }
    if (text.trim().isEmpty) {
      return const LrcDocument(lines: <LrcLine>[]);
    }

    String? title;
    String? artist;
    String? album;
    String? by;
    int? offsetMs;
    final timedEntries = <_TimedEntry>[];
    final plainLines = <String>[];

    for (final rawLine in text.split(_lineBreakPattern)) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }

      final meta = _metadataPattern.firstMatch(line);
      if (meta != null) {
        final key = meta.group(1)!.toLowerCase();
        final value = meta.group(2)!.trim();
        switch (key) {
          case 'ti':
            if (title == null && value.isNotEmpty) {
              title = value;
            }
          case 'ar':
            if (artist == null && value.isNotEmpty) {
              artist = value;
            }
          case 'al':
            if (album == null && value.isNotEmpty) {
              album = value;
            }
          case 'by':
            if (by == null && value.isNotEmpty) {
              by = value;
            }
          case 'offset':
            offsetMs ??= _parseOffset(value);
          default:
            break;
        }
        continue;
      }

      final times = <Duration>[];
      var cursor = 0;
      while (cursor < line.length) {
        final match = _timestampPattern.matchAsPrefix(line, cursor);
        if (match == null) {
          break;
        }
        times.add(_durationFromMatch(match));
        cursor = match.end;
        while (cursor < line.length && _isHorizontalSpace(line, cursor)) {
          cursor++;
        }
      }

      if (times.isNotEmpty) {
        final lyric = _parseInlineLyric(line.substring(cursor), times.first);
        for (final time in times) {
          timedEntries.add(_TimedEntry(time, lyric));
        }
        continue;
      }

      if (_genericTagPattern.hasMatch(line)) {
        continue;
      }

      final cleaned = _cleanLyricText(line);
      if (cleaned.isNotEmpty) {
        plainLines.add(cleaned);
      }
    }

    final metadata = LrcMetadata(
      title: title,
      artist: artist,
      album: album,
      by: by,
      offsetMs: offsetMs ?? 0,
    );

    if (timedEntries.isNotEmpty) {
      final shift = Duration(milliseconds: metadata.offsetMs);
      final indexed = <({Duration timestamp, int order, _TimedEntry entry})>[];
      for (var i = 0; i < timedEntries.length; i++) {
        final entry = timedEntries[i];
        indexed.add((
          timestamp: entry.timestamp - shift,
          order: i,
          entry: entry,
        ));
      }
      // 显式按输入顺序决胜，保证相同时间戳的稳定排序（List.sort 不保证稳定）。
      indexed.sort((a, b) {
        final byTime = a.timestamp.compareTo(b.timestamp);
        return byTime != 0 ? byTime : a.order.compareTo(b.order);
      });
      // 多行时间展开共享同一行正文（同一组不可变 words/wordEnd）：同源
      // 解析结果只做一次 offset 平移。
      final shifted =
          <_ParsedLyric, ({List<LrcWord> words, Duration? wordEnd})>{};
      ({List<LrcWord> words, Duration? wordEnd}) shiftLyric(
        _ParsedLyric lyric,
      ) {
        return shifted.putIfAbsent(lyric, () {
          if (lyric.rawWords.isEmpty) {
            return (
              words: const <LrcWord>[],
              wordEnd: lyric.rawWordEnd == null
                  ? null
                  : lyric.rawWordEnd! - shift,
            );
          }
          return (
            words: List<LrcWord>.unmodifiable(<LrcWord>[
              for (final word in lyric.rawWords)
                LrcWord(timestamp: word.timestamp - shift, text: word.text),
            ]),
            wordEnd: lyric.rawWordEnd == null
                ? null
                : lyric.rawWordEnd! - shift,
          );
        });
      }

      final lines = List<LrcLine>.unmodifiable(<LrcLine>[
        for (final item in indexed)
          () {
            final entry = item.entry;
            final lyric = entry.lyric;
            final timing = shiftLyric(lyric);
            return LrcLine(
              timestamp: item.timestamp,
              text: lyric.text,
              words: timing.words,
              wordEnd: timing.wordEnd,
            );
          }(),
      ]);
      return LrcDocument(lines: lines, metadata: metadata);
    }

    if (plainLines.isNotEmpty) {
      final lines = List<LrcLine>.unmodifiable(<LrcLine>[
        for (final line in plainLines)
          LrcLine(timestamp: Duration.zero, text: line),
      ]);
      return LrcDocument(lines: lines, metadata: metadata, synced: false);
    }

    return LrcDocument(lines: const <LrcLine>[], metadata: metadata);
  }

  /// 解析一行正文（已去掉行首时间标签）的内联逐词时间。
  ///
  /// 返回的 [LrcWord.timestamp] / [_ParsedLyric.rawWordEnd] 仍是未应用
  /// `[offset:]` 的原始时间。
  static _ParsedLyric _parseInlineLyric(
    String rawBody,
    Duration lineTimestamp,
  ) {
    final matches = _inlineTimePattern.allMatches(rawBody).toList();
    if (matches.isEmpty) {
      return _ParsedLyric(
        text: _cleanLyricText(rawBody),
        rawWords: const <LrcWord>[],
      );
    }

    // 逐个标签切分：首个标签前的文本归属行时间，其余文本归属其前一个标签。
    final pieces = <({Duration timestamp, String text})>[];
    final first = matches.first;
    if (first.start > 0) {
      pieces.add((
        timestamp: lineTimestamp,
        text: rawBody.substring(0, first.start),
      ));
    }
    for (var i = 0; i < matches.length; i++) {
      final match = matches[i];
      final start = match.end;
      final end = i + 1 < matches.length
          ? matches[i + 1].start
          : rawBody.length;
      pieces.add((
        timestamp: _durationFromMatch(match),
        text: rawBody.substring(start, end),
      ));
    }

    final stripped = pieces.map((piece) => piece.text).join();
    final text = stripped.trim();
    if (text.isEmpty) {
      Duration? wordEnd;
      final last = matches.last;
      if (rawBody.substring(last.end).trim().isEmpty) {
        wordEnd = _durationFromMatch(last);
      }
      return _ParsedLyric(
        text: '',
        rawWords: const <LrcWord>[],
        rawWordEnd: wordEnd,
      );
    }

    // 仅裁剪整体首尾空白，保证 words 拼接严格等于 text（块内空白保留）。
    final startIndex = stripped.indexOf(text);
    final endIndex = startIndex + text.length;
    var offset = 0;
    final clipped = <({Duration timestamp, String text})>[];
    for (final piece in pieces) {
      final pieceStart = offset;
      final pieceEnd = offset + piece.text.length;
      offset = pieceEnd;
      if (pieceEnd <= startIndex || pieceStart >= endIndex) continue;
      final from = pieceStart < startIndex ? startIndex : pieceStart;
      final to = pieceEnd > endIndex ? endIndex : pieceEnd;
      if (to > from) {
        clipped.add((
          timestamp: piece.timestamp,
          text: piece.text.substring(from - pieceStart, to - pieceStart),
        ));
      }
    }

    final words = <LrcWord>[];
    for (final piece in clipped) {
      if (piece.text.trim().isEmpty) {
        // 标签间仅空白的块并入前一词，避免产生空词并保持拼接一致。
        if (words.isNotEmpty) {
          final previous = words.removeLast();
          words.add(
            LrcWord(
              timestamp: previous.timestamp,
              text: previous.text + piece.text,
            ),
          );
        }
        continue;
      }
      words.add(LrcWord(timestamp: piece.timestamp, text: piece.text));
    }

    Duration? wordEnd;
    final last = matches.last;
    if (rawBody.substring(last.end).trim().isEmpty) {
      wordEnd = _durationFromMatch(last);
    }
    return _ParsedLyric(
      text: text,
      rawWords: List<LrcWord>.unmodifiable(words),
      rawWordEnd: wordEnd,
    );
  }

  static Duration _durationFromMatch(Match match) {
    final minutes = int.tryParse(match.group(1) ?? '') ?? 0;
    final seconds = int.tryParse(match.group(2) ?? '') ?? 0;
    final fraction = match.group(3);
    var millis = 0;
    if (fraction != null && fraction.isNotEmpty) {
      final value = int.tryParse(fraction) ?? 0;
      switch (fraction.length) {
        case 1:
          millis = value * 100;
        case 2:
          millis = value * 10;
        default:
          millis = value;
      }
    }
    return Duration(milliseconds: minutes * 60000 + seconds * 1000 + millis);
  }

  static int? _parseOffset(String value) {
    final trimmed = value.trim();
    if (!_offsetPattern.hasMatch(trimmed)) {
      return null;
    }
    final parsed = int.tryParse(trimmed);
    if (parsed == null || parsed.abs() > _maxAbsOffsetMs) {
      return null;
    }
    return parsed;
  }

  static bool _isHorizontalSpace(String line, int index) {
    final unit = line.codeUnitAt(index);
    return unit == 0x20 || unit == 0x09;
  }

  static String _cleanLyricText(String raw) =>
      raw.replaceAll(_inlineTimePattern, '').trim();
}

/// 解码 LRC 字节为字符串，永不抛出异常。
///
/// 顺序：
/// 1. UTF-8 BOM (`EF BB BF`) → UTF-8（非法字节替换，去除 BOM）；
/// 2. UTF-16 LE BOM (`FF FE`) / UTF-16 BE BOM (`FE FF`) → 手工按 UTF-16 解码；
/// 3. 严格 UTF-8；
/// 4. 严格 GBK（`charset` 包；覆盖 GBK/GB18030 常用子集）；
/// 5. 兜底 UTF-8 `allowMalformed`（替换字符）。
///
/// 空字节返回空字符串。
String decodeLrcBytes(List<int> bytes) {
  try {
    if (bytes.isEmpty) {
      return '';
    }
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      return _stripLeadingBom(
        utf8.decode(Uint8List.sublistView(data, 3), allowMalformed: true),
      );
    }
    if (data.length >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
      return _decodeUtf16(data, 2, littleEndian: true);
    }
    if (data.length >= 2 && data[0] == 0xFE && data[1] == 0xFF) {
      return _decodeUtf16(data, 2, littleEndian: false);
    }
    try {
      return _stripLeadingBom(utf8.decode(data));
    } on FormatException {
      // 不是合法 UTF-8，继续尝试 GBK。
    }
    try {
      return _stripLeadingBom(gbk.decode(data, allowMalformed: false));
    } catch (_) {
      // 既不是合法 UTF-8 也不是合法 GBK，走最终兜底。
    }
    return utf8.decode(data, allowMalformed: true);
  } catch (_) {
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return String.fromCharCodes(bytes.map((byte) => byte & 0xFF));
    }
  }
}

String _stripLeadingBom(String text) =>
    text.startsWith('\uFEFF') ? text.substring(1) : text;

/// 去掉末尾不完整的 UTF-8 多字节序列（文件按字节上限截断时可能出现）。
Uint8List _trimIncompleteUtf8Tail(Uint8List data) {
  if (data.isEmpty) return data;
  var index = data.length - 1;
  var continuation = 0;
  while (index >= 0 && continuation < 3 && (data[index] & 0xC0) == 0x80) {
    index--;
    continuation++;
  }
  if (index < 0) return data;
  final lead = data[index];
  final int expected;
  if (lead < 0x80) {
    expected = 1;
  } else if ((lead & 0xE0) == 0xC0) {
    expected = 2;
  } else if ((lead & 0xF0) == 0xE0) {
    expected = 3;
  } else if ((lead & 0xF8) == 0xF0) {
    expected = 4;
  } else {
    return data;
  }
  if (data.length - index >= expected) return data;
  // 末尾序列不完整：截到该序列起始字节之前。
  return Uint8List.sublistView(data, 0, index);
}

String _decodeUtf16(Uint8List bytes, int start, {required bool littleEndian}) {
  final count = (bytes.length - start) ~/ 2;
  if (count <= 0) {
    return '';
  }
  final units = Uint16List(count);
  var offset = start;
  for (var i = 0; i < count; i++) {
    final first = bytes[offset++];
    final second = bytes[offset++];
    units[i] = littleEndian ? (first | (second << 8)) : ((first << 8) | second);
  }
  return _stripLeadingBom(String.fromCharCodes(units));
}

class _TimedEntry {
  const _TimedEntry(this.timestamp, this.lyric);

  final Duration timestamp;
  final _ParsedLyric lyric;
}

/// 单行正文解析结果（内联标签时间仍为未应用 offset 的原始时间）。
class _ParsedLyric {
  const _ParsedLyric({
    required this.text,
    required this.rawWords,
    this.rawWordEnd,
  });

  final String text;
  final List<LrcWord> rawWords;
  final Duration? rawWordEnd;
}
