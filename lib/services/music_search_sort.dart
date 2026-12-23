import 'package:charset/charset.dart';

import 'music_library_store.dart';

/// 歌单内歌曲排序方式：默认歌单顺序、首字母、歌手、专辑、时长、最近添加。
enum MusicSortMode {
  playlistOrder,
  titleInitial,
  artist,
  album,
  durationShort,
  durationLong,
  recentlyAdded,
}

bool _isPunctuationSeparator(int rune) {
  if (rune == 0x20) return true;
  if ((rune >= 0x21 && rune <= 0x2F) ||
      (rune >= 0x3A && rune <= 0x40) ||
      (rune >= 0x5B && rune <= 0x60) ||
      (rune >= 0x7B && rune <= 0x7E)) {
    return true;
  }
  if (rune == 0x00B7 || rune == 0x2022 || rune == 0x30FB) return true;
  if (rune >= 0x2010 && rune <= 0x2027) return true;
  if (rune >= 0x2030 && rune <= 0x205E) return true;
  if (rune >= 0x3001 && rune <= 0x303F) return true;
  if (rune >= 0xFE10 && rune <= 0xFE1F) return true;
  if (rune >= 0xFE30 && rune <= 0xFE6F) return true;
  if (rune >= 0xFF65 && rune <= 0xFF9F) return true;
  return false;
}

/// 搜索/排序用文本规范化：全角 ASCII 转半角、全角空格/NBSP 转空格、
/// 中英文标点转空格、转小写、合并空白并去首尾空白。中文与字母数字保留。
String normalizeMusicSearchText(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    var code = rune;
    if (code >= 0xFF01 && code <= 0xFF5E) {
      code -= 0xFEE0;
    } else if (code == 0x3000 || code == 0x00A0) {
      code = 0x20;
    }
    if (_isPunctuationSeparator(code)) {
      buffer.writeCharCode(0x20);
    } else {
      buffer.writeCharCode(code);
    }
  }
  return buffer.toString().toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
}

/// 中英文、大小写不敏感的多关键词搜索：空白/中英文标点分隔的每个关键词
/// 都需出现在曲名/歌手/专辑/原文件名中（子串匹配，中英文均可；标点不参与
/// 匹配，避免 `·` 等分隔符造成跨字段误命中）。
bool matchesMusicTrackSearch(MusicTrack track, String query) {
  final normalizedQuery = normalizeMusicSearchText(query);
  if (normalizedQuery.isEmpty) return true;
  final terms = normalizedQuery
      .split(' ')
      .where((term) => term.isNotEmpty)
      .toList(growable: false);
  if (terms.isEmpty) return true;
  final haystack = normalizeMusicSearchText(
    <String>[
      track.title,
      track.artist,
      track.album,
      track.sourceName,
    ].where((value) => value.trim().isNotEmpty).join(' '),
  );
  for (final term in terms) {
    if (!haystack.contains(term)) return false;
  }
  return true;
}

/// 按搜索词过滤曲目并保留输入顺序；空/空白查询返回副本。
List<MusicTrack> filterMusicTracks(List<MusicTrack> tracks, String query) {
  if (normalizeMusicSearchText(query).isEmpty) {
    return List<MusicTrack>.of(tracks);
  }
  return <MusicTrack>[
    for (final track in tracks)
      if (matchesMusicTrackSearch(track, query)) track,
  ];
}

class _InitialRange {
  const _InitialRange(this.start, this.end, this.letter);

  final int start;
  final int end;
  final String letter;
}

/// GB2312 一级汉字（按拼音排序）首字母区间。
const List<_InitialRange> _gb2312InitialRanges = <_InitialRange>[
  _InitialRange(0xB0A1, 0xB0C4, 'A'),
  _InitialRange(0xB0C5, 0xB2C0, 'B'),
  _InitialRange(0xB2C1, 0xB4ED, 'C'),
  _InitialRange(0xB4EE, 0xB6E9, 'D'),
  _InitialRange(0xB6EA, 0xB7A1, 'E'),
  _InitialRange(0xB7A2, 0xB8C0, 'F'),
  _InitialRange(0xB8C1, 0xB9FD, 'G'),
  _InitialRange(0xB9FE, 0xBBF6, 'H'),
  _InitialRange(0xBBF7, 0xBFA5, 'J'),
  _InitialRange(0xBFA6, 0xC0AB, 'K'),
  _InitialRange(0xC0AC, 0xC2E7, 'L'),
  _InitialRange(0xC2E8, 0xC4C2, 'M'),
  _InitialRange(0xC4C3, 0xC5B5, 'N'),
  _InitialRange(0xC5B6, 0xC5BD, 'O'),
  _InitialRange(0xC5BE, 0xC6D9, 'P'),
  _InitialRange(0xC6DA, 0xC8BA, 'Q'),
  _InitialRange(0xC8BB, 0xC8F5, 'R'),
  _InitialRange(0xC8F6, 0xCBF9, 'S'),
  _InitialRange(0xCBFA, 0xCDD9, 'T'),
  _InitialRange(0xCDDA, 0xCEF3, 'W'),
  _InitialRange(0xCEF4, 0xD1B8, 'X'),
  _InitialRange(0xD1B9, 0xD4D0, 'Y'),
  _InitialRange(0xD4D1, 0xD7F9, 'Z'),
];

bool _isHan(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    (rune >= 0xF900 && rune <= 0xFAFF) ||
    (rune >= 0x20000 && rune <= 0x2FA1F);

final Map<int, List<int>?> _gbkBytesCache = <int, List<int>?>{};

/// GBK 编码字节；不可编码字符（编码器返回替换字节 0xA7F6）返回 null。
List<int>? _gbkBytes(int rune) {
  if (rune < 0x80) return null;
  if (_gbkBytesCache.containsKey(rune)) return _gbkBytesCache[rune];
  List<int>? result;
  try {
    final bytes = gbk.encode(String.fromCharCode(rune));
    if (bytes.length == 2 && !(bytes[0] == 0xA7 && bytes[1] == 0xF6)) {
      result = bytes;
    }
  } catch (_) {
    result = null;
  }
  _gbkBytesCache[rune] = result;
  return result;
}

/// 仅 GB2312 一级汉字区（首字节 B0–D7、尾字节 A1–FE）按拼音首字母排序；
/// GBK 扩展区（尾字节 40–A0）与传统/生僻字不参与映射，避免错分首字母。
bool _isGb2312Level1Bytes(List<int> bytes) =>
    bytes[0] >= 0xB0 &&
    bytes[0] <= 0xD7 &&
    bytes[1] >= 0xA1 &&
    bytes[1] <= 0xFE;

int _normalizeRune(int rune) {
  if (rune >= 0xFF01 && rune <= 0xFF5E) return rune - 0xFEE0;
  if (rune == 0x3000 || rune == 0x00A0) return 0x20;
  return rune;
}

/// 取曲名的排序首字母：英文 A–Z（忽略大小写与前置标点/数字），中文按
/// GB2312 拼音首字母，生僻字/非字母数字返回 `#`；空字符串返回 `#`。
String musicSortInitial(String text) {
  for (final rawRune in text.runes) {
    final rune = _normalizeRune(rawRune);
    if (rune >= 0x41 && rune <= 0x5A) return String.fromCharCode(rune);
    if (rune >= 0x61 && rune <= 0x7A) {
      return String.fromCharCode(rune - 0x20);
    }
    if (_isHan(rawRune)) {
      final bytes = _gbkBytes(rawRune);
      if (bytes == null || !_isGb2312Level1Bytes(bytes)) return '#';
      final code = (bytes[0] << 8) | bytes[1];
      for (final range in _gb2312InitialRanges) {
        if (code >= range.start && code <= range.end) return range.letter;
      }
      return '#';
    }
    // 空白、数字、标点、符号等跳过，继续找首个字母/汉字。
  }
  return '#';
}

/// 同首字母内的稳定排序单元：ASCII 小写保留，GB2312 汉字用 GBK 编码值
/// （一级汉字按拼音排列），其余字符使用较大码位保证确定性。
List<int> _collationUnits(String text) {
  final normalized = normalizeMusicSearchText(text);
  final units = <int>[];
  for (final rune in normalized.runes) {
    if (_isHan(rune)) {
      final bytes = _gbkBytes(rune);
      if (bytes != null) {
        units.add((bytes[0] << 8) | bytes[1]);
      } else {
        units.add(0x110000 + rune);
      }
    } else {
      units.add(rune);
    }
  }
  return units;
}

class _TextSortKey {
  const _TextSortKey({
    required this.empty,
    required this.initial,
    required this.units,
  });

  final bool empty;
  final String initial;
  final List<int> units;
}

_TextSortKey _textSortKey(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return const _TextSortKey(empty: true, initial: '#', units: <int>[]);
  }
  return _TextSortKey(
    empty: false,
    initial: musicSortInitial(trimmed),
    units: _collationUnits(trimmed),
  );
}

int _compareUnits(List<int> a, List<int> b) {
  final length = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final diff = a[i].compareTo(b[i]);
    if (diff != 0) return diff;
  }
  return a.length.compareTo(b.length);
}

/// 按首字母排序文本：A–Z 优先，`#` 其次，空字符串最后；同组按排序单元
/// （中文拼音/GBK 顺序、英文小写序）比较。
int compareMusicSortText(String a, String b) {
  final ka = _textSortKey(a);
  final kb = _textSortKey(b);
  if (ka.empty != kb.empty) return ka.empty ? 1 : -1;
  if (ka.initial != kb.initial) {
    final ah = ka.initial == '#';
    final bh = kb.initial == '#';
    if (ah != bh) return ah ? 1 : -1;
    return ka.initial.compareTo(kb.initial);
  }
  return _compareUnits(ka.units, kb.units);
}

class _SortEntry {
  _SortEntry(this.track, this.index)
    : title = _textSortKey(track.title),
      artist = _textSortKey(track.artist),
      album = _textSortKey(track.album);

  final MusicTrack track;
  final int index;
  final _TextSortKey title;
  final _TextSortKey artist;
  final _TextSortKey album;
}

int _compareTextKeys(_TextSortKey a, _TextSortKey b) {
  if (a.empty != b.empty) return a.empty ? 1 : -1;
  if (a.initial != b.initial) {
    final ah = a.initial == '#';
    final bh = b.initial == '#';
    if (ah != bh) return ah ? 1 : -1;
    return a.initial.compareTo(b.initial);
  }
  return _compareUnits(a.units, b.units);
}

int _compareDuration(_SortEntry a, _SortEntry b, {required bool descending}) {
  final ad = a.track.durationMs;
  final bd = b.track.durationMs;
  final aUnknown = ad <= 0;
  final bUnknown = bd <= 0;
  if (aUnknown != bUnknown) return aUnknown ? 1 : -1;
  if (!aUnknown && ad != bd) {
    return descending ? bd.compareTo(ad) : ad.compareTo(bd);
  }
  return 0;
}

/// 返回按 [mode] 排序的新列表；不修改输入。歌单顺序返回输入副本。
List<MusicTrack> sortMusicTracks(List<MusicTrack> tracks, MusicSortMode mode) {
  if (tracks.length <= 1 || mode == MusicSortMode.playlistOrder) {
    return List<MusicTrack>.of(tracks);
  }
  final entries = <_SortEntry>[
    for (var i = 0; i < tracks.length; i++) _SortEntry(tracks[i], i),
  ];
  entries.sort((a, b) {
    int result = 0;
    switch (mode) {
      case MusicSortMode.playlistOrder:
        result = a.index.compareTo(b.index);
      case MusicSortMode.titleInitial:
        result = _compareTextKeys(a.title, b.title);
        if (result == 0) result = _compareTextKeys(a.artist, b.artist);
      case MusicSortMode.artist:
        result = _compareTextKeys(a.artist, b.artist);
        if (result == 0) result = _compareTextKeys(a.title, b.title);
      case MusicSortMode.album:
        result = _compareTextKeys(a.album, b.album);
        if (result == 0) result = _compareTextKeys(a.title, b.title);
      case MusicSortMode.durationShort:
        result = _compareDuration(a, b, descending: false);
        if (result == 0) result = _compareTextKeys(a.title, b.title);
      case MusicSortMode.durationLong:
        result = _compareDuration(a, b, descending: true);
        if (result == 0) result = _compareTextKeys(a.title, b.title);
      case MusicSortMode.recentlyAdded:
        result = b.track.addedAt.compareTo(a.track.addedAt);
        if (result == 0) result = _compareTextKeys(a.title, b.title);
    }
    if (result != 0) return result;
    return a.index.compareTo(b.index);
  });
  return <MusicTrack>[for (final entry in entries) entry.track];
}
