import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// 播放页/面板频谱的可视形态。
enum SpectrumForm { neonBars, classicMirror, dotMatrix, flowWave, radialAurora }

/// 频谱配色来源。
enum SpectrumColorMode { theme, neon, rainbow, aurora, cover }

/// 持久化的频谱样式（形态 + 配色）。
@immutable
class MusicSpectrumStyle {
  const MusicSpectrumStyle({
    this.form = SpectrumForm.neonBars,
    this.colorMode = SpectrumColorMode.neon,
  });

  final SpectrumForm form;
  final SpectrumColorMode colorMode;

  MusicSpectrumStyle copyWith({
    SpectrumForm? form,
    SpectrumColorMode? colorMode,
  }) => MusicSpectrumStyle(
    form: form ?? this.form,
    colorMode: colorMode ?? this.colorMode,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'form': form.name,
    'colorMode': colorMode.name,
  };

  /// 容错解析：非 Map / 非法或缺失字段回退默认值，保留另一合法字段。
  factory MusicSpectrumStyle.fromMap(Object? raw) {
    if (raw is! Map) return const MusicSpectrumStyle();
    try {
      return MusicSpectrumStyle(
        form: _enumByName(
          SpectrumForm.values,
          raw['form'],
          SpectrumForm.neonBars,
        ),
        colorMode: _enumByName(
          SpectrumColorMode.values,
          raw['colorMode'],
          SpectrumColorMode.neon,
        ),
      );
    } catch (_) {
      return const MusicSpectrumStyle();
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MusicSpectrumStyle &&
          other.form == form &&
          other.colorMode == colorMode;

  @override
  int get hashCode => Object.hash(form, colorMode);

  @override
  String toString() =>
      'MusicSpectrumStyle(form: ${form.name}, colorMode: ${colorMode.name})';
}

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
  if (raw is String) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
  }
  return fallback;
}

/// 从 RGBA 字节（每像素 4 字节，可含 alpha）提取最多 [maxColors] 个鲜艳且
/// 彼此有区分度的封面主色；忽略 alpha<128 / 过暗过灰像素。
///
/// 纯函数、确定性：按颜色量化桶聚合权重（像素占比 × 饱和度 × 亮度），按
/// 权重降序（同权重按桶键升序）贪心选出与已选颜色区分度足够的主色；返回
/// 顺序即权重从高到低。无有效像素或参数非法返回 const []。
List<ui.Color> extractSpectrumCoverColors(
  Uint8List rgba, {
  required int width,
  required int height,
  int maxColors = 3,
}) {
  if (maxColors <= 0 || width <= 0 || height <= 0) {
    return const <ui.Color>[];
  }
  final totalBytes = rgba.length;
  if (totalBytes < 4) return const <ui.Color>[];
  final int pixelCount;
  try {
    final area = width * height;
    final available = totalBytes ~/ 4;
    pixelCount = area < available ? area : available;
  } catch (_) {
    return const <ui.Color>[];
  }
  if (pixelCount <= 0) return const <ui.Color>[];

  // 4 bit/通道量化桶（4096 个）。
  const bucketCount = 4096;
  final weights = Float64List(bucketCount);
  final counts = Int32List(bucketCount);
  // 64 位累加，避免大图同桶求和溢出（255 × 8.5M 像素 > 2^31-1）。
  final sumR = Int64List(bucketCount);
  final sumG = Int64List(bucketCount);
  final sumB = Int64List(bucketCount);

  for (var p = 0; p < pixelCount; p++) {
    final offset = p * 4;
    final a = rgba[offset + 3];
    if (a < 128) continue;
    final r = rgba[offset];
    final g = rgba[offset + 1];
    final b = rgba[offset + 2];
    final maxC = r >= g ? (r >= b ? r : b) : (g >= b ? g : b);
    final minC = r <= g ? (r <= b ? r : b) : (g <= b ? g : b);
    if (maxC < 56 || maxC - minC < 32) continue; // 过暗 / 过灰
    final delta = maxC - minC;
    final saturation = delta / maxC;
    if (saturation < 0.18) continue;
    final value = maxC / 255.0;
    // 权重：饱和度 × 亮度（越亮、越鲜艳越优先）。
    final weight = saturation * (0.35 + 0.65 * value);
    final bucket = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
    weights[bucket] += weight;
    counts[bucket] += 1;
    sumR[bucket] += r;
    sumG[bucket] += g;
    sumB[bucket] += b;
  }

  final buckets = <int>[];
  for (var i = 0; i < bucketCount; i++) {
    if (counts[i] > 0) buckets.add(i);
  }
  if (buckets.isEmpty) return const <ui.Color>[];
  buckets.sort((a, b) {
    final byWeight = weights[b].compareTo(weights[a]);
    return byWeight != 0 ? byWeight : a.compareTo(b);
  });

  const minDistanceSq = 64 * 64;
  final selected = <List<int>>[];
  final result = <ui.Color>[];
  for (final bucket in buckets) {
    if (result.length >= maxColors) break;
    final count = counts[bucket];
    final avgR = (sumR[bucket] / count).round().clamp(0, 255);
    final avgG = (sumG[bucket] / count).round().clamp(0, 255);
    final avgB = (sumB[bucket] / count).round().clamp(0, 255);
    var distinct = true;
    for (final other in selected) {
      final dr = avgR - other[0];
      final dg = avgG - other[1];
      final db = avgB - other[2];
      if (dr * dr + dg * dg + db * db < minDistanceSq) {
        distinct = false;
        break;
      }
    }
    if (!distinct) continue;
    selected.add(<int>[avgR, avgG, avgB]);
    result.add(ui.Color.fromARGB(255, avgR, avgG, avgB));
  }
  return result;
}

final Map<String, List<ui.Color>> _coverPaletteCache =
    <String, List<ui.Color>>{};
final Map<String, Future<List<ui.Color>>> _coverPalettePending =
    <String, Future<List<ui.Color>>>{};
int _coverPaletteEpoch = 0;

/// 仅供测试：替换封面解码，便于用 Completer 受控模拟慢速解码与缓存竞态。
@visibleForTesting
Future<List<ui.Color>> Function(String coverPath)?
debugSpectrumCoverPaletteDecoder;

/// 读取封面文件并提取主色；按路径缓存结果（含失败结果 []）。任何异常都
/// 被吞掉并返回 const []，永不抛出；空路径/不存在/非图片 → []。
///
/// 解码使用 `targetWidth: 32` 控制内存占用（高度按比例缩放）。
Future<List<ui.Color>> loadSpectrumCoverPalette(String coverPath) {
  if (coverPath.trim().isEmpty) {
    return Future<List<ui.Color>>.value(const <ui.Color>[]);
  }
  final cached = _coverPaletteCache[coverPath];
  if (cached != null) return Future<List<ui.Color>>.value(cached);
  final pending = _coverPalettePending[coverPath];
  if (pending != null) return pending;
  final epoch = _coverPaletteEpoch;
  final completer = Completer<List<ui.Color>>();
  final future = completer.future;
  _coverPalettePending[coverPath] = future;
  unawaited(_loadCoverPaletteSafe(coverPath, epoch, completer, future));
  return future;
}

Future<void> _loadCoverPaletteSafe(
  String coverPath,
  int epoch,
  Completer<List<ui.Color>> completer,
  Future<List<ui.Color>> self,
) async {
  List<ui.Color> result = const <ui.Color>[];
  try {
    result = await _decodeCoverPalette(coverPath);
  } catch (_) {
    result = const <ui.Color>[];
  }
  result = result.isEmpty
      ? const <ui.Color>[]
      : List<ui.Color>.unmodifiable(result);
  // 仅在缓存未被清理（epoch 一致）时回写，避免过期结果覆盖/污染新缓存。
  if (epoch == _coverPaletteEpoch) {
    _coverPaletteCache[coverPath] = result;
  }
  if (identical(_coverPalettePending[coverPath], self)) {
    _coverPalettePending.remove(coverPath);
  }
  completer.complete(result);
}

Future<List<ui.Color>> _decodeCoverPalette(String coverPath) async {
  final override = debugSpectrumCoverPaletteDecoder;
  if (override != null) return override(coverPath);
  final file = File(coverPath);
  if (!await file.exists()) return const <ui.Color>[];
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) return const <ui.Color>[];
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes, targetWidth: 32);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final width = image.width;
    final height = image.height;
    if (width <= 0 || height <= 0) return const <ui.Color>[];
    // rawStraightRgba：未预乘 alpha（半透明像素保留原色，避免被压暗）。
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (data == null) return const <ui.Color>[];
    final rgba = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return extractSpectrumCoverColors(rgba, width: width, height: height);
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// 清空封面取色缓存（含失败结果与在途请求标记）；仅供测试与内存回收使用。
@visibleForTesting
void clearSpectrumCoverPaletteCache() {
  _coverPaletteEpoch++;
  _coverPaletteCache.clear();
  _coverPalettePending.clear();
}
