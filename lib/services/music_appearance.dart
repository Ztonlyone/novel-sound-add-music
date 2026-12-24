import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'music_library_store.dart';
import 'music_spectrum_style.dart';

/// 自定义播放背景图字节上限（8 MiB），与选图端/存储端保持一致。
const int kMaxMusicBackgroundBytes = 8 * 1024 * 1024;

/// 全屏播放页歌词字号档位。
enum MusicLyricFontSize { small, medium, large }

/// 歌词字体：系统默认、内置衬线（Noto Serif SC）或内置等宽（Roboto Mono）。
enum MusicLyricFontFamily { system, serif, mono }

/// 歌词对齐方式。
enum MusicLyricAlignment { left, center, right }

/// 歌词颜色选项；[auto] 表示沿用主题默认（基础色白 0.56 透明度、高亮白）。
enum MusicLyricColor {
  auto,
  white,
  pink,
  red,
  orange,
  yellow,
  green,
  cyan,
  blue,
  purple,
}

/// 歌词衬线字体（Home Serif 为 GB2312 简体子集）的生僻字系统衬线回退，
/// 与 `homeSerifFallback` 保持一致。
const List<String> kMusicLyricSerifFallback = <String>[
  'Noto Serif CJK SC',
  'Noto Serif SC',
  'Source Han Serif SC',
  'Songti SC',
  'SimSun',
  'serif',
];

/// 繁体中文模式下系统繁体衬线回退；避免 `Home Serif` 缺繁体字时同句混排。
const List<String> kMusicLyricSerifTraditionalFallback = <String>[
  'Noto Serif CJK TC',
  'Noto Serif TC',
  'Source Han Serif TC',
  'Songti TC',
  'PMingLiU',
  'MingLiU',
  'serif',
];

/// 歌词等宽字体仅含拉丁与标点，中文/其他字符按以下列表走系统回退。
const List<String> kMusicLyricMonoFallback = <String>[
  'Roboto Mono',
  'Noto Sans Mono',
  'SF Mono',
  'Menlo',
  'Consolas',
  'Courier New',
  'monospace',
];

/// 歌词字体对应的 Flutter `fontFamily`；系统默认返回 null。
///
/// 繁体中文下不选用 `Home Serif`（GB2312 简体子集），改用
/// [musicLyricFontFamilyFallback] 的系统繁体衬线族，避免行内混排。
String? musicLyricFontFamilyName(
  MusicLyricFontFamily family, {
  bool traditional = false,
}) {
  switch (family) {
    case MusicLyricFontFamily.system:
      return null;
    case MusicLyricFontFamily.serif:
      return traditional ? null : 'Home Serif';
    case MusicLyricFontFamily.mono:
      return 'Home Mono';
  }
}

/// 与 [musicLyricFontFamilyName] 配套的 `fontFamilyFallback` 列表。
List<String>? musicLyricFontFamilyFallback(
  MusicLyricFontFamily family, {
  bool traditional = false,
}) {
  switch (family) {
    case MusicLyricFontFamily.system:
      return null;
    case MusicLyricFontFamily.serif:
      return traditional
          ? kMusicLyricSerifTraditionalFallback
          : kMusicLyricSerifFallback;
    case MusicLyricFontFamily.mono:
      return kMusicLyricMonoFallback;
  }
}

/// 将背景透明度规范到 0..1；非有限值（NaN/Infinity）回退 0。
double normalizeMusicLyricBackgroundTransparency(double value) {
  if (!value.isFinite) return 0.0;
  return value.clamp(0.0, 1.0).toDouble();
}

/// 持久化的歌词样式设置。
@immutable
class MusicLyricsStyle {
  const MusicLyricsStyle({
    this.fontFamily = MusicLyricFontFamily.system,
    this.fontSize = MusicLyricFontSize.medium,
    this.alignment = MusicLyricAlignment.center,
    this.backgroundTransparency = 0.0,
    this.baseColor = MusicLyricColor.auto,
    this.highlightColor = MusicLyricColor.auto,
    this.karaokeGradient = true,
  });

  final MusicLyricFontFamily fontFamily;
  final MusicLyricFontSize fontSize;
  final MusicLyricAlignment alignment;

  /// 歌词页背景透明度 0..1：0 = 当前背景 + 默认遮罩；数值越高越直接透出
  /// 专辑封面模糊层（无封面时模糊当前背景）并同步减弱深色遮罩；1 = 完全
  /// 显示模糊层且无遮罩。
  final double backgroundTransparency;
  final MusicLyricColor baseColor;
  final MusicLyricColor highlightColor;
  final bool karaokeGradient;

  MusicLyricsStyle copyWith({
    MusicLyricFontFamily? fontFamily,
    MusicLyricFontSize? fontSize,
    MusicLyricAlignment? alignment,
    double? backgroundTransparency,
    MusicLyricColor? baseColor,
    MusicLyricColor? highlightColor,
    bool? karaokeGradient,
  }) => MusicLyricsStyle(
    fontFamily: fontFamily ?? this.fontFamily,
    fontSize: fontSize ?? this.fontSize,
    alignment: alignment ?? this.alignment,
    backgroundTransparency: backgroundTransparency == null
        ? this.backgroundTransparency
        : normalizeMusicLyricBackgroundTransparency(backgroundTransparency),
    baseColor: baseColor ?? this.baseColor,
    highlightColor: highlightColor ?? this.highlightColor,
    karaokeGradient: karaokeGradient ?? this.karaokeGradient,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'fontFamily': fontFamily.name,
    'fontSize': fontSize.name,
    'alignment': alignment.name,
    'backgroundTransparency': normalizeMusicLyricBackgroundTransparency(
      backgroundTransparency,
    ),
    'baseColor': baseColor.name,
    'highlightColor': highlightColor.name,
    'karaokeGradient': karaokeGradient,
  };

  /// 容错解析：非 Map、缺失或非法字段一律回退默认值。
  factory MusicLyricsStyle.fromMap(Object? raw) {
    if (raw is! Map) return const MusicLyricsStyle();
    try {
      final rawGradient = raw['karaokeGradient'];
      final rawTransparency = raw['backgroundTransparency'];
      final transparency = rawTransparency is num
          ? normalizeMusicLyricBackgroundTransparency(
              rawTransparency.toDouble(),
            )
          : 0.0;
      return MusicLyricsStyle(
        fontFamily: _enumByName(
          MusicLyricFontFamily.values,
          raw['fontFamily'],
          MusicLyricFontFamily.system,
        ),
        fontSize: _enumByName(
          MusicLyricFontSize.values,
          raw['fontSize'],
          MusicLyricFontSize.medium,
        ),
        alignment: _enumByName(
          MusicLyricAlignment.values,
          raw['alignment'],
          MusicLyricAlignment.center,
        ),
        backgroundTransparency: transparency,
        baseColor: _enumByName(
          MusicLyricColor.values,
          raw['baseColor'],
          MusicLyricColor.auto,
        ),
        highlightColor: _enumByName(
          MusicLyricColor.values,
          raw['highlightColor'],
          MusicLyricColor.auto,
        ),
        karaokeGradient: rawGradient is bool ? rawGradient : true,
      );
    } catch (_) {
      return const MusicLyricsStyle();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicLyricsStyle &&
          other.fontFamily == fontFamily &&
          other.fontSize == fontSize &&
          other.alignment == alignment &&
          other.backgroundTransparency == backgroundTransparency &&
          other.baseColor == baseColor &&
          other.highlightColor == highlightColor &&
          other.karaokeGradient == karaokeGradient;

  @override
  int get hashCode => Object.hash(
    fontFamily,
    fontSize,
    alignment,
    backgroundTransparency,
    baseColor,
    highlightColor,
    karaokeGradient,
  );

  @override
  String toString() =>
      'MusicLyricsStyle(fontFamily: ${fontFamily.name}, '
      'fontSize: ${fontSize.name}, alignment: ${alignment.name}, '
      'backgroundTransparency: $backgroundTransparency, '
      'baseColor: ${baseColor.name}, highlightColor: ${highlightColor.name}, '
      'karaokeGradient: $karaokeGradient)';
}

/// 桌面歌词自定义字号（sp）合法区间与默认值。
const double kMusicDesktopLyricsFontSizeMin = 12;
const double kMusicDesktopLyricsFontSizeMax = 40;
const double kMusicDesktopLyricsFontSizeDefault = 20;

/// 桌面歌词行数（当前行 + 后续行）合法区间与默认值。
const int kMusicDesktopLyricsLineCountMin = 1;
const int kMusicDesktopLyricsLineCountMax = 3;
const int kMusicDesktopLyricsLineCountDefault = 2;

/// 将桌面歌词字号规范化为整数 sp。
///
/// 非有限值（NaN/Infinity）回退默认 20；其余夹紧到 12..40 并四舍五入取整。
double normalizeMusicDesktopLyricsFontSize(double value) {
  if (!value.isFinite) return kMusicDesktopLyricsFontSizeDefault;
  return value
      .clamp(kMusicDesktopLyricsFontSizeMin, kMusicDesktopLyricsFontSizeMax)
      .roundToDouble();
}

/// 将桌面歌词行数规范化到 1..3；非法（越界）值回退默认 2。
int normalizeMusicDesktopLyricsLineCount(int value) {
  if (value < kMusicDesktopLyricsLineCountMin ||
      value > kMusicDesktopLyricsLineCountMax) {
    return kMusicDesktopLyricsLineCountDefault;
  }
  return value;
}

/// 桌面歌词悬浮窗在屏幕安全区内的位置预设。
enum MusicDesktopLyricsPosition { top, center, bottom }

/// 容错解析桌面歌词位置名称；缺失/非法值回退顶部（top）。
MusicDesktopLyricsPosition musicDesktopLyricsPositionFromName(Object? raw) =>
    _enumByName(
      MusicDesktopLyricsPosition.values,
      raw,
      MusicDesktopLyricsPosition.top,
    );

/// 状态栏歌词水平宽度占安全区宽度的比例（0.3..1.0，默认 0.6，保留 2 位小数）。
const double kMusicDesktopLyricsStatusBarWidthFractionMin = 0.3;
const double kMusicDesktopLyricsStatusBarWidthFractionMax = 1.0;
const double kMusicDesktopLyricsStatusBarWidthFractionDefault = 0.6;

/// 状态栏歌词相对安全区水平中心的偏移（dp，-120..120，默认 0，整数 dp）。
const double kMusicDesktopLyricsStatusBarHorizontalOffsetMin = -120.0;
const double kMusicDesktopLyricsStatusBarHorizontalOffsetMax = 120.0;
const double kMusicDesktopLyricsStatusBarHorizontalOffsetDefault = 0.0;

/// 状态栏歌词相对状态栏带垂直中心的偏移（dp，-12..12，默认 0，整数 dp）。
const double kMusicDesktopLyricsStatusBarVerticalOffsetMin = -12.0;
const double kMusicDesktopLyricsStatusBarVerticalOffsetMax = 12.0;
const double kMusicDesktopLyricsStatusBarVerticalOffsetDefault = 0.0;

/// 规范化状态栏歌词宽度比例：非有限值回退默认 0.6；clamp 到 0.3..1.0
/// 并四舍五入到 2 位小数。
double normalizeMusicDesktopLyricsStatusBarWidthFraction(double value) {
  if (!value.isFinite) return kMusicDesktopLyricsStatusBarWidthFractionDefault;
  final clamped = value
      .clamp(
        kMusicDesktopLyricsStatusBarWidthFractionMin,
        kMusicDesktopLyricsStatusBarWidthFractionMax,
      )
      .toDouble();
  return (clamped * 100).roundToDouble() / 100;
}

/// 规范化状态栏歌词水平偏移：非有限值回退默认 0；clamp 到 -120..120 并
/// 四舍五入取整数 dp（以 double 存储）。
double normalizeMusicDesktopLyricsStatusBarHorizontalOffset(double value) {
  if (!value.isFinite) {
    return kMusicDesktopLyricsStatusBarHorizontalOffsetDefault;
  }
  final rounded = value
      .clamp(
        kMusicDesktopLyricsStatusBarHorizontalOffsetMin,
        kMusicDesktopLyricsStatusBarHorizontalOffsetMax,
      )
      .roundToDouble();
  return rounded == 0 ? 0.0 : rounded;
}

/// 规范化状态栏歌词垂直偏移：非有限值回退默认 0；clamp 到 -12..12 并
/// 四舍五入取整数 dp（以 double 存储）。
double normalizeMusicDesktopLyricsStatusBarVerticalOffset(double value) {
  if (!value.isFinite) {
    return kMusicDesktopLyricsStatusBarVerticalOffsetDefault;
  }
  final rounded = value
      .clamp(
        kMusicDesktopLyricsStatusBarVerticalOffsetMin,
        kMusicDesktopLyricsStatusBarVerticalOffsetMax,
      )
      .roundToDouble();
  return rounded == 0 ? 0.0 : rounded;
}

/// 独立于全屏歌词面板的桌面歌词样式。
///
/// [gradientEndColor] 为 [MusicLyricColor.auto] 时表示跟随 [highlightColor]
/// （已唱高亮层不做渐变，等同纯高亮色）。
@immutable
class MusicDesktopLyricsStyle {
  const MusicDesktopLyricsStyle({
    this.fontSize = kMusicDesktopLyricsFontSizeDefault,
    this.baseColor = MusicLyricColor.auto,
    this.highlightColor = MusicLyricColor.auto,
    this.gradientEndColor = MusicLyricColor.auto,
    this.karaokeGradient = true,
    this.lineCount = kMusicDesktopLyricsLineCountDefault,
    this.position = MusicDesktopLyricsPosition.top,
    this.statusBarWidthFraction =
        kMusicDesktopLyricsStatusBarWidthFractionDefault,
    this.statusBarHorizontalOffset =
        kMusicDesktopLyricsStatusBarHorizontalOffsetDefault,
    this.statusBarVerticalOffset =
        kMusicDesktopLyricsStatusBarVerticalOffsetDefault,
  });

  /// 字号（sp，12..40，整数步进）。
  final double fontSize;
  final MusicLyricColor baseColor;
  final MusicLyricColor highlightColor;

  /// 已唱高亮渐变的结束色；[MusicLyricColor.auto] 跟随 [highlightColor]。
  final MusicLyricColor gradientEndColor;

  /// 是否按进度逐字/逐行填充高亮；false 时当前行整行高亮。
  final bool karaokeGradient;

  /// 显示行数（当前行 + 后续最多 lineCount-1 行，1..3）。
  final int lineCount;
  final MusicDesktopLyricsPosition position;

  /// 状态栏歌词水平宽度占安全区宽度的比例（0.3..1.0，2 位小数）。
  final double statusBarWidthFraction;

  /// 状态栏歌词相对安全区水平中心的偏移（整数 dp，-120..120）。
  final double statusBarHorizontalOffset;

  /// 状态栏歌词相对状态栏带垂直中心的偏移（整数 dp，-12..12）。
  final double statusBarVerticalOffset;

  MusicDesktopLyricsStyle copyWith({
    double? fontSize,
    MusicLyricColor? baseColor,
    MusicLyricColor? highlightColor,
    MusicLyricColor? gradientEndColor,
    bool? karaokeGradient,
    int? lineCount,
    MusicDesktopLyricsPosition? position,
    double? statusBarWidthFraction,
    double? statusBarHorizontalOffset,
    double? statusBarVerticalOffset,
  }) => MusicDesktopLyricsStyle(
    fontSize: normalizeMusicDesktopLyricsFontSize(fontSize ?? this.fontSize),
    baseColor: baseColor ?? this.baseColor,
    highlightColor: highlightColor ?? this.highlightColor,
    gradientEndColor: gradientEndColor ?? this.gradientEndColor,
    karaokeGradient: karaokeGradient ?? this.karaokeGradient,
    lineCount: normalizeMusicDesktopLyricsLineCount(
      lineCount ?? this.lineCount,
    ),
    position: position ?? this.position,
    statusBarWidthFraction: normalizeMusicDesktopLyricsStatusBarWidthFraction(
      statusBarWidthFraction ?? this.statusBarWidthFraction,
    ),
    statusBarHorizontalOffset:
        normalizeMusicDesktopLyricsStatusBarHorizontalOffset(
          statusBarHorizontalOffset ?? this.statusBarHorizontalOffset,
        ),
    statusBarVerticalOffset: normalizeMusicDesktopLyricsStatusBarVerticalOffset(
      statusBarVerticalOffset ?? this.statusBarVerticalOffset,
    ),
  );

  /// 返回字号/行数与状态栏布局字段已规范化的等价样式；用于构造/外部写入
  /// 边界，保证通知器、持久化与原生载荷始终一致。
  MusicDesktopLyricsStyle normalized() => MusicDesktopLyricsStyle(
    fontSize: normalizeMusicDesktopLyricsFontSize(fontSize),
    baseColor: baseColor,
    highlightColor: highlightColor,
    gradientEndColor: gradientEndColor,
    karaokeGradient: karaokeGradient,
    lineCount: normalizeMusicDesktopLyricsLineCount(lineCount),
    position: position,
    statusBarWidthFraction: normalizeMusicDesktopLyricsStatusBarWidthFraction(
      statusBarWidthFraction,
    ),
    statusBarHorizontalOffset:
        normalizeMusicDesktopLyricsStatusBarHorizontalOffset(
          statusBarHorizontalOffset,
        ),
    statusBarVerticalOffset: normalizeMusicDesktopLyricsStatusBarVerticalOffset(
      statusBarVerticalOffset,
    ),
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'fontSize': normalizeMusicDesktopLyricsFontSize(fontSize),
    'baseColor': baseColor.name,
    'highlightColor': highlightColor.name,
    'gradientEndColor': gradientEndColor.name,
    'karaokeGradient': karaokeGradient,
    'lineCount': normalizeMusicDesktopLyricsLineCount(lineCount),
    'position': position.name,
    'statusBarWidthFraction': normalizeMusicDesktopLyricsStatusBarWidthFraction(
      statusBarWidthFraction,
    ),
    'statusBarHorizontalOffset':
        normalizeMusicDesktopLyricsStatusBarHorizontalOffset(
          statusBarHorizontalOffset,
        ),
    'statusBarVerticalOffset':
        normalizeMusicDesktopLyricsStatusBarVerticalOffset(
          statusBarVerticalOffset,
        ),
  };

  /// 容错解析：非 Map、缺失或非法字段各自回退默认值；合法字段保留。
  factory MusicDesktopLyricsStyle.fromMap(Object? raw) {
    if (raw is! Map) return const MusicDesktopLyricsStyle();
    try {
      final rawFontSize = raw['fontSize'];
      final fontSize = rawFontSize is num
          ? normalizeMusicDesktopLyricsFontSize(rawFontSize.toDouble())
          : kMusicDesktopLyricsFontSizeDefault;
      final rawLineCount = raw['lineCount'];
      final lineCount = rawLineCount is num && rawLineCount.isFinite
          ? normalizeMusicDesktopLyricsLineCount(rawLineCount.toInt())
          : kMusicDesktopLyricsLineCountDefault;
      final rawGradient = raw['karaokeGradient'];
      final rawWidthFraction = raw['statusBarWidthFraction'];
      final statusBarWidthFraction = rawWidthFraction is num
          ? normalizeMusicDesktopLyricsStatusBarWidthFraction(
              rawWidthFraction.toDouble(),
            )
          : kMusicDesktopLyricsStatusBarWidthFractionDefault;
      final rawHorizontalOffset = raw['statusBarHorizontalOffset'];
      final statusBarHorizontalOffset = rawHorizontalOffset is num
          ? normalizeMusicDesktopLyricsStatusBarHorizontalOffset(
              rawHorizontalOffset.toDouble(),
            )
          : kMusicDesktopLyricsStatusBarHorizontalOffsetDefault;
      final rawVerticalOffset = raw['statusBarVerticalOffset'];
      final statusBarVerticalOffset = rawVerticalOffset is num
          ? normalizeMusicDesktopLyricsStatusBarVerticalOffset(
              rawVerticalOffset.toDouble(),
            )
          : kMusicDesktopLyricsStatusBarVerticalOffsetDefault;
      return MusicDesktopLyricsStyle(
        fontSize: fontSize,
        baseColor: _enumByName(
          MusicLyricColor.values,
          raw['baseColor'],
          MusicLyricColor.auto,
        ),
        highlightColor: _enumByName(
          MusicLyricColor.values,
          raw['highlightColor'],
          MusicLyricColor.auto,
        ),
        gradientEndColor: _enumByName(
          MusicLyricColor.values,
          raw['gradientEndColor'],
          MusicLyricColor.auto,
        ),
        karaokeGradient: rawGradient is bool ? rawGradient : true,
        lineCount: lineCount,
        position: musicDesktopLyricsPositionFromName(raw['position']),
        statusBarWidthFraction: statusBarWidthFraction,
        statusBarHorizontalOffset: statusBarHorizontalOffset,
        statusBarVerticalOffset: statusBarVerticalOffset,
      );
    } catch (_) {
      return const MusicDesktopLyricsStyle();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicDesktopLyricsStyle &&
          other.fontSize == fontSize &&
          other.baseColor == baseColor &&
          other.highlightColor == highlightColor &&
          other.gradientEndColor == gradientEndColor &&
          other.karaokeGradient == karaokeGradient &&
          other.lineCount == lineCount &&
          other.position == position &&
          other.statusBarWidthFraction == statusBarWidthFraction &&
          other.statusBarHorizontalOffset == statusBarHorizontalOffset &&
          other.statusBarVerticalOffset == statusBarVerticalOffset;

  @override
  int get hashCode => Object.hash(
    fontSize,
    baseColor,
    highlightColor,
    gradientEndColor,
    karaokeGradient,
    lineCount,
    position,
    statusBarWidthFraction,
    statusBarHorizontalOffset,
    statusBarVerticalOffset,
  );

  @override
  String toString() =>
      'MusicDesktopLyricsStyle(fontSize: $fontSize, '
      'baseColor: ${baseColor.name}, highlightColor: ${highlightColor.name}, '
      'gradientEndColor: ${gradientEndColor.name}, '
      'karaokeGradient: $karaokeGradient, lineCount: $lineCount, '
      'position: ${position.name}, '
      'statusBarWidthFraction: $statusBarWidthFraction, '
      'statusBarHorizontalOffset: $statusBarHorizontalOffset, '
      'statusBarVerticalOffset: $statusBarVerticalOffset)';
}

/// 播放页背景类型：内置预设 / 当前曲目封面 / 用户导入的自定义图片。
enum MusicBackgroundKind { preset, cover, custom }

/// 全屏播放页视觉样式：沉浸（默认背景+歌词+频谱）、经典封面（封面卡片+歌词）、
/// 极简纯黑（纯色底，无背景图/频谱）。
enum MusicPlaybackStyle { immersive, classic, minimal }

/// 容错解析播放样式名称；未知/非法值回退沉浸样式。
MusicPlaybackStyle musicPlaybackStyleFromName(Object? raw) {
  if (raw is String) {
    for (final value in MusicPlaybackStyle.values) {
      if (value.name == raw) return value;
    }
  }
  return MusicPlaybackStyle.immersive;
}

/// 持久化的播放页背景选择。
@immutable
class MusicBackground {
  const MusicBackground({
    this.kind = MusicBackgroundKind.preset,
    this.presetId = defaultPresetId,
    this.customPath = '',
  });

  static const String defaultPresetId = 'aurora';
  static const List<String> presetIds = <String>[
    'aurora',
    'dusk',
    'ocean',
    'forest',
    'sunset',
    'midnight',
    'sakura',
    'mist',
  ];

  final MusicBackgroundKind kind;
  final String presetId;
  final String customPath;

  MusicBackground copyWith({
    MusicBackgroundKind? kind,
    String? presetId,
    String? customPath,
  }) => MusicBackground(
    kind: kind ?? this.kind,
    presetId: presetId ?? this.presetId,
    customPath: customPath ?? this.customPath,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'kind': kind.name,
    'presetId': presetId,
    'customPath': customPath,
  };

  /// 容错解析：
  /// - 非 Map / 非法 kind → 默认 preset `aurora`；
  /// - preset 的非法 id → `aurora`；
  /// - custom 的空路径 → preset `aurora`；
  /// - cover 始终保持 cover（忽略存储的 customPath）。
  factory MusicBackground.fromMap(Object? raw) {
    if (raw is! Map) return const MusicBackground();
    try {
      final kind = _enumByNameOrNull(MusicBackgroundKind.values, raw['kind']);
      if (kind == null) return const MusicBackground();
      final rawPreset = raw['presetId'];
      final presetId = rawPreset is String && presetIds.contains(rawPreset)
          ? rawPreset
          : defaultPresetId;
      if (kind == MusicBackgroundKind.preset) {
        return MusicBackground(
          kind: MusicBackgroundKind.preset,
          presetId: presetId,
        );
      }
      if (kind == MusicBackgroundKind.cover) {
        return MusicBackground(
          kind: MusicBackgroundKind.cover,
          presetId: presetId,
        );
      }
      final rawCustom = raw['customPath'];
      final customPath = rawCustom is String ? rawCustom : '';
      if (customPath.trim().isEmpty) return const MusicBackground();
      return MusicBackground(
        kind: MusicBackgroundKind.custom,
        presetId: presetId,
        customPath: customPath,
      );
    } catch (_) {
      return const MusicBackground();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicBackground &&
          other.kind == kind &&
          other.presetId == presetId &&
          other.customPath == customPath;

  @override
  int get hashCode => Object.hash(kind, presetId, customPath);

  @override
  String toString() =>
      'MusicBackground(kind: ${kind.name}, presetId: $presetId, '
      'customPath: $customPath)';
}

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) =>
    _enumByNameOrNull(values, raw) ?? fallback;

T? _enumByNameOrNull<T extends Enum>(List<T> values, Object? raw) {
  if (raw is String) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
  }
  return null;
}

/// 当前行卡拉 OK 进度 0..1。
///
/// 规则（全部按毫秒整数运算）：
/// 1. `lineStart < 0` → 0；`position <= lineStart` → 0；
/// 2. 终点优先 `lineEnd`；否则 `trackDuration`（仅当大于 `lineStart`）；
///    否则 `lineStart + max(1200ms, (charCount ?? 8) * 220ms)`；
/// 3. `position >= end` → 1；否则 `(position - lineStart) / (end - lineStart)`。
double karaokeLineProgress({
  required Duration position,
  required Duration lineStart,
  Duration? lineEnd,
  Duration? trackDuration,
  int? charCount,
}) {
  if (lineStart.isNegative) return 0;
  final startMs = lineStart.inMilliseconds;
  final positionMs = position.inMilliseconds;
  if (positionMs <= startMs) return 0;

  final int endMs;
  if (lineEnd != null) {
    endMs = lineEnd.inMilliseconds;
  } else if (trackDuration != null && trackDuration.inMilliseconds > startMs) {
    endMs = trackDuration.inMilliseconds;
  } else {
    final chars = charCount ?? 8;
    endMs = startMs + math.max(1200, chars * 220);
  }
  if (positionMs >= endMs) return 1;
  final span = endMs - startMs;
  if (span <= 0) return 1;
  return ((positionMs - startMs) / span).clamp(0.0, 1.0).toDouble();
}

/// 当前行的结束时间（逐词/整行进度终点）。
///
/// 规则：`lineEnd` 非空且晚于 `lineStart` 时取 `lineEnd`；否则
/// `trackDuration` 非空且晚于 `lineStart` 时取 `trackDuration`；否则
/// `lineStart + max(1200ms, charCount * 220ms)`（`charCount` 默认 8）。
Duration karaokeLineEnd({
  required Duration lineStart,
  Duration? lineEnd,
  Duration? trackDuration,
  int charCount = 8,
}) {
  if (lineEnd != null && lineEnd > lineStart) return lineEnd;
  if (trackDuration != null && trackDuration > lineStart) {
    return trackDuration;
  }
  return lineStart + Duration(milliseconds: math.max(1200, charCount * 220));
}

/// 任意时间区间 `[start, end]` 内的线性进度 0..1（按微秒计算）。
///
/// `end <= start` 时：`position >= start` 返回 1，否则 0；
/// `position <= start` 返回 0；`position >= end` 返回 1；其余按比例并
/// clamp 到 0..1。
double karaokeRangeProgress(Duration position, Duration start, Duration end) {
  if (end <= start) return position >= start ? 1.0 : 0.0;
  if (position <= start) return 0.0;
  if (position >= end) return 1.0;
  final span = end.inMicroseconds - start.inMicroseconds;
  final elapsed = position.inMicroseconds - start.inMicroseconds;
  return (elapsed / span).clamp(0.0, 1.0).toDouble();
}

/// 歌词样式与播放背景的持久化门面。
///
/// 通知先于持久化：任何存储失败只会被吞掉，不影响当前会话的视觉状态。
class MusicAppearanceStore {
  /// 应用级共享实例（供桌面歌词等后台模块与页面共用同一状态）。
  static final MusicAppearanceStore instance = MusicAppearanceStore(
    library: MusicLibraryStore.instance,
  );

  MusicAppearanceStore({
    required this.library,
    MusicLyricsStyle? initialStyle,
    MusicBackground? initialBackground,
    MusicPlaybackStyle? initialPlaybackStyle,
    MusicSpectrumStyle? initialSpectrumStyle,
    MusicDesktopLyricsStyle? initialDesktopLyricsStyle,
    bool? initialVinylDisc,
  }) : lyricsStyle = ValueNotifier<MusicLyricsStyle>(
         initialStyle ?? const MusicLyricsStyle(),
       ),
       background = ValueNotifier<MusicBackground>(
         initialBackground ?? const MusicBackground(),
       ),
       playbackStyle = ValueNotifier<MusicPlaybackStyle>(
         initialPlaybackStyle ?? MusicPlaybackStyle.immersive,
       ),
       spectrumStyle = ValueNotifier<MusicSpectrumStyle>(
         initialSpectrumStyle ?? const MusicSpectrumStyle(),
       ),
       desktopLyricsStyle = ValueNotifier<MusicDesktopLyricsStyle>(
         initialDesktopLyricsStyle?.normalized() ??
             const MusicDesktopLyricsStyle(),
       ),
       vinylDisc = ValueNotifier<bool>(initialVinylDisc ?? false);

  final MusicLibraryStore library;

  final ValueNotifier<MusicLyricsStyle> lyricsStyle;
  final ValueNotifier<MusicBackground> background;
  final ValueNotifier<MusicPlaybackStyle> playbackStyle;
  final ValueNotifier<MusicSpectrumStyle> spectrumStyle;

  /// 独立于全屏 [lyricsStyle] 的桌面歌词样式。
  final ValueNotifier<MusicDesktopLyricsStyle> desktopLyricsStyle;

  /// 全屏播放页是否默认展示黑胶唱片界面。
  final ValueNotifier<bool> vinylDisc;

  bool _loaded = false;
  bool _disposed = false;
  bool _playbackStyleTouched = false;
  bool _desktopLyricsStyleTouched = false;
  bool _vinylDiscTouched = false;

  bool get loaded => _loaded;

  /// 从库中加载已保存的歌词样式、背景、播放样式、频谱样式、桌面歌词样式
  /// 与黑胶唱片开关；幂等，读取/解析异常全部吞掉。
  ///
  /// 六条记录都缺失且读取抛错或库尚未就绪（`isReady == false`）时不置
  /// [loaded]，允许调用方在库就绪后重试；库就绪且确实无配置时才锁定；
  /// 任一记录非 null 时正常加载并锁定。若用户在重试前已手动选择播放样式/
  /// 桌面歌词样式/黑胶唱片开关，延迟加载不会用旧记录覆盖该选择。
  Future<void> load() async {
    if (_loaded || _disposed) return;
    var readFailed = false;
    Map<String, dynamic>? rawStyle;
    try {
      rawStyle = library.lyricsStyleConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawBackground;
    try {
      rawBackground = library.playerBackgroundConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawPlaybackStyle;
    try {
      rawPlaybackStyle = library.playbackStyleConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawSpectrum;
    try {
      rawSpectrum = library.spectrumStyleConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawDesktopLyricsStyle;
    try {
      rawDesktopLyricsStyle = library.desktopLyricsStyleConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    Map<String, dynamic>? rawVinylDisc;
    try {
      rawVinylDisc = library.vinylDiscConfig();
    } catch (_) {
      readFailed = true;
      // 读取失败保持当前值。
    }
    if (rawStyle != null && !_disposed) {
      try {
        lyricsStyle.value = MusicLyricsStyle.fromMap(rawStyle);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawBackground != null && !_disposed) {
      try {
        background.value = MusicBackground.fromMap(rawBackground);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawPlaybackStyle != null && !_playbackStyleTouched && !_disposed) {
      try {
        playbackStyle.value = musicPlaybackStyleFromName(
          rawPlaybackStyle['style'],
        );
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawSpectrum != null && !_disposed) {
      try {
        spectrumStyle.value = MusicSpectrumStyle.fromMap(rawSpectrum);
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawDesktopLyricsStyle != null &&
        !_desktopLyricsStyleTouched &&
        !_disposed) {
      try {
        desktopLyricsStyle.value = MusicDesktopLyricsStyle.fromMap(
          rawDesktopLyricsStyle,
        );
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawVinylDisc != null && !_vinylDiscTouched && !_disposed) {
      try {
        vinylDisc.value = rawVinylDisc['enabled'] == true;
      } catch (_) {
        // 解析/通知失败保持当前值。
      }
    }
    if (rawStyle == null &&
        rawBackground == null &&
        rawPlaybackStyle == null &&
        rawSpectrum == null &&
        rawDesktopLyricsStyle == null &&
        rawVinylDisc == null) {
      if (readFailed) return;
      var ready = false;
      try {
        ready = library.isReady;
      } catch (_) {
        ready = false;
      }
      if (!ready) return;
    }
    _loaded = true;
  }

  /// 先更新 [lyricsStyle]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setLyricsStyle(MusicLyricsStyle style) async {
    if (_disposed) return;
    try {
      lyricsStyle.value = style;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveLyricsStyleConfig(style.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 先更新 [background]，再尽力持久化；持久化失败被吞掉。
  ///
  /// 旧背景为 custom 且路径变化时，fire-and-forget 清理旧文件。
  /// dispose 后为 no-op。
  Future<void> setBackground(MusicBackground background) async {
    if (_disposed) return;
    final previous = this.background.value;
    try {
      this.background.value = background;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    if (previous.kind == MusicBackgroundKind.custom &&
        previous.customPath.isNotEmpty &&
        previous.customPath != background.customPath) {
      final stalePath = previous.customPath;
      try {
        unawaited(
          library
              .deleteBackgroundImage(stalePath)
              .catchError((Object _) => false),
        );
      } catch (_) {
        // 清理旧背景失败不影响背景切换。
      }
    }
    try {
      await library.savePlayerBackgroundConfig(background.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  static const Set<String> _allowedExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
  };

  static String? _backgroundExtensionFromName(String fileName) {
    var base = fileName;
    final slash = base.lastIndexOf(RegExp(r'[/\\]'));
    if (slash >= 0) base = base.substring(slash + 1);
    final dot = base.lastIndexOf('.');
    if (dot <= 0 || dot == base.length - 1) return null;
    final extension = base.substring(dot + 1).toLowerCase();
    return _allowedExtensions.contains(extension) ? extension : null;
  }

  static bool _matchesMagic(List<int> bytes, int offset, List<int> magic) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  /// 按魔数识别背景图格式（仅用于文件名扩展名缺失或不在白名单时）。
  static String? _sniffBackgroundExtension(List<int> bytes) {
    if (_matchesMagic(bytes, 0, const [0xFF, 0xD8, 0xFF])) return 'jpg';
    if (_matchesMagic(bytes, 0, const [0x89, 0x50, 0x4E, 0x47])) return 'png';
    if (_matchesMagic(bytes, 0, const [0x47, 0x49, 0x46, 0x38])) return 'gif';
    if (_matchesMagic(bytes, 0, const [0x42, 0x4D])) return 'bmp';
    if (bytes.length >= 12 &&
        _matchesMagic(bytes, 0, const [0x52, 0x49, 0x46, 0x46]) &&
        _matchesMagic(bytes, 8, const [0x57, 0x45, 0x42, 0x50])) {
      return 'webp';
    }
    return null;
  }

  /// 校验字节数并解析格式后导入自定义背景图。
  ///
  /// 扩展名取 [fileName]，缺失或不在白名单时按字节魔数嗅探；识别不了返回
  /// null。成功：保存文件、切换为 custom 背景并返回文件路径；任何失败返回
  /// null。dispose 后为 no-op。
  Future<String?> importCustomBackground(
    List<int> bytes,
    String fileName,
  ) async {
    if (_disposed) return null;
    try {
      if (bytes.isEmpty || bytes.length > kMaxMusicBackgroundBytes) return null;
      final extension =
          _backgroundExtensionFromName(fileName) ??
          _sniffBackgroundExtension(bytes);
      if (extension == null) return null;
      final path = await library.saveBackgroundImage(bytes, extension);
      if (path == null || path.isEmpty) return null;
      await setBackground(
        MusicBackground(kind: MusicBackgroundKind.custom, customPath: path),
      );
      return path;
    } catch (_) {
      return null;
    }
  }

  /// 先更新 [playbackStyle]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setPlaybackStyle(MusicPlaybackStyle style) async {
    if (_disposed) return;
    _playbackStyleTouched = true;
    try {
      playbackStyle.value = style;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.savePlaybackStyleConfig(<String, dynamic>{
        'style': style.name,
      });
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 先更新 [spectrumStyle]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setSpectrumStyle(MusicSpectrumStyle style) async {
    if (_disposed) return;
    try {
      spectrumStyle.value = style;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveSpectrumStyleConfig(style.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 先更新 [desktopLyricsStyle]，再尽力持久化；持久化失败被吞掉。
  /// 写入前统一规范化字号/行数，保证内存值与存储/原生载荷一致。
  /// dispose 后为 no-op。
  Future<void> setDesktopLyricsStyle(MusicDesktopLyricsStyle style) async {
    if (_disposed) return;
    final normalized = style.normalized();
    _desktopLyricsStyleTouched = true;
    try {
      desktopLyricsStyle.value = normalized;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveDesktopLyricsStyleConfig(normalized.toMap());
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 先更新 [vinylDisc]，再尽力持久化；持久化失败被吞掉。
  /// dispose 后为 no-op。
  Future<void> setVinylDisc(bool enabled) async {
    if (_disposed) return;
    _vinylDiscTouched = true;
    try {
      vinylDisc.value = enabled;
    } catch (_) {
      // 通知失败不阻断持久化。
    }
    try {
      await library.saveVinylDiscConfig(<String, dynamic>{'enabled': enabled});
    } catch (_) {
      // 持久化失败不影响当前会话。
    }
  }

  /// 释放六个 notifier；重复调用安全。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    lyricsStyle.dispose();
    background.dispose();
    playbackStyle.dispose();
    spectrumStyle.dispose();
    desktopLyricsStyle.dispose();
    vinylDisc.dispose();
  }
}
