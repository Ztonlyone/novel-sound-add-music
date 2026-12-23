import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../services/music_spectrum.dart';
import '../services/music_spectrum_style.dart';
import 'home/home_design.dart';

const List<Color> _kNeonSpectrumColors = <Color>[
  Color(0xFF22D3EE),
  Color(0xFF818CF8),
  Color(0xFFE879F9),
  Color(0xFFFB7185),
];

const List<Color> _kAuroraSpectrumColors = <Color>[
  Color(0xFF34D399),
  Color(0xFF22D3EE),
  Color(0xFF60A5FA),
  Color(0xFFA78BFA),
];

/// 按配色模式解析 [count] 个频谱柱颜色。
///
/// - 墨水屏（`palette.eink`）恒为黑色（忽略其它模式）；
/// - `theme` 用 `palette.accentFill`；
/// - `neon` / `aurora` 为 4 停靠点线性插值；
/// - `rainbow` 为频段色轮（hue 0..330）；
/// - `cover` 使用封面主色（单色重复 / 多色插值），空则回退 `neon`。
List<Color> resolveSpectrumColors(
  SpectrumColorMode mode,
  HomePalette palette, {
  List<Color>? coverColors,
  int count = kSpectrumBarCount,
}) {
  if (count <= 0) return const <Color>[];
  if (palette.eink) return List<Color>.filled(count, Colors.black);
  switch (mode) {
    case SpectrumColorMode.theme:
      return List<Color>.filled(count, palette.accentFill);
    case SpectrumColorMode.rainbow:
      return List<Color>.generate(count, (index) {
        final hue = (index / count) * 330;
        return HSVColor.fromAHSV(1, hue, 0.78, 1).toColor();
      });
    case SpectrumColorMode.neon:
      return _sampleStops(_kNeonSpectrumColors, count);
    case SpectrumColorMode.aurora:
      return _sampleStops(_kAuroraSpectrumColors, count);
    case SpectrumColorMode.cover:
      final cover = coverColors;
      if (cover == null || cover.isEmpty) {
        return _sampleStops(_kNeonSpectrumColors, count);
      }
      return _sampleStops(cover, count);
  }
}

List<Color> _sampleStops(List<Color> stops, int count) {
  if (count <= 0) return const <Color>[];
  if (stops.isEmpty) return const <Color>[];
  if (stops.length == 1) return List<Color>.filled(count, stops.first);
  if (count == 1) return <Color>[stops.first];
  return List<Color>.generate(count, (index) {
    final t = (index / (count - 1)) * (stops.length - 1);
    final low = t.floor().clamp(0, stops.length - 1);
    if (low >= stops.length - 1) return stops.last;
    final local = t - low;
    if (local <= 0) return stops[low];
    return Color.lerp(stops[low], stops[low + 1], local) ?? stops[low];
  });
}

/// 多彩频谱绘制器：5 种形态（霓虹柱状 / 经典镜像 / 圆点矩阵 / 流光曲线 /
/// 环形极光）。
///
/// 对任意尺寸、空/不足/越界/非有限 bars 与空 colors 均安全不抛。
class SpectrumVisualizerPainter extends CustomPainter {
  const SpectrumVisualizerPainter({
    required this.form,
    required this.bars,
    required this.colors,
    this.opacity = 1.0,
    this.baselineColor = Colors.transparent,
  });

  final SpectrumForm form;
  final List<double> bars;
  final List<Color> colors;
  final double opacity;
  final Color baselineColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (!size.width.isFinite || !size.height.isFinite) return;
    if (size.width <= 0 || size.height <= 0) return;
    final effectiveOpacity = _effectiveOpacity;
    if (effectiveOpacity <= 0) return;
    final count = _barCount;
    switch (form) {
      case SpectrumForm.neonBars:
        _paintNeonBars(canvas, size, count, effectiveOpacity);
        break;
      case SpectrumForm.classicMirror:
        _paintClassicMirror(canvas, size, count, effectiveOpacity);
        break;
      case SpectrumForm.dotMatrix:
        _paintDotMatrix(canvas, size, count, effectiveOpacity);
        break;
      case SpectrumForm.flowWave:
        _paintFlowWave(canvas, size, count, effectiveOpacity);
        break;
      case SpectrumForm.radialAurora:
        _paintRadialAurora(canvas, size, count, effectiveOpacity);
        break;
    }
  }

  double get _effectiveOpacity {
    final value = opacity;
    if (!value.isFinite) return 0;
    return value.clamp(0.0, 1.0).toDouble();
  }

  int get _barCount {
    final length = bars.length;
    return length > kSpectrumBarCount ? length : kSpectrumBarCount;
  }

  double _barValue(int index) {
    if (index < 0 || index >= bars.length) return 0;
    final value = bars[index];
    if (!value.isFinite) return 0;
    return value.clamp(0.0, 1.0).toDouble();
  }

  List<Color> get _sourceColors =>
      colors.isEmpty ? const <Color>[Colors.grey] : colors;

  /// 全黑调色板（墨水屏）：弱化向白色提亮，保持灰度且整体偏暗、可读。
  bool get _monochromeBlack =>
      colors.isNotEmpty &&
      colors.every((c) => c.r == 0 && c.g == 0 && c.b == 0);

  Color _colorAt(int index, int count) {
    final palette = _sourceColors;
    if (palette.length == 1) return palette.first;
    if (count <= 1) return palette.first;
    if (palette.length == count) return palette[index];
    final t = (index / (count - 1)) * (palette.length - 1);
    final low = t.floor().clamp(0, palette.length - 1);
    if (low >= palette.length - 1) return palette.last;
    final local = t - low;
    if (local <= 0) return palette[low];
    return Color.lerp(palette[low], palette[low + 1], local) ?? palette[low];
  }

  Color _applyAlpha(Color color, double opacity, [double factor = 1.0]) {
    final alpha = (color.a * opacity * factor).clamp(0.0, 1.0).toDouble();
    return color.withValues(alpha: alpha);
  }

  void _paintBaseline(Canvas canvas, Size size, double opacity) {
    if (baselineColor.a <= 0) return;
    final alpha = (baselineColor.a * opacity).clamp(0.0, 1.0).toDouble();
    if (alpha <= 0) return;
    final paint = Paint()
      ..color = baselineColor.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final y = size.height - 0.5;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
  }

  // 1) 霓虹柱状：圆角竖柱 + 柔和外晕 + 柱顶高光，底部对齐。
  // 仅用纯色填充/圆角矩形，不分配 Shader/MaskFilter（软件光栅模拟器稳定且更快）。
  void _paintNeonBars(Canvas canvas, Size size, int count, double opacity) {
    final w = size.width;
    final h = size.height;
    final slot = w / count;
    final barWidth = slot * 0.56;
    final topPadding = math.min(h * 0.08, 8.0);
    final maxBarHeight = math.max(h - topPadding - 1.0, 0.0);
    final baseY = h - 1.0;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final glowPaint = Paint()..style = PaintingStyle.fill;
    final capPaint = Paint()..style = PaintingStyle.fill;
    final minHeight = math.min(h * 0.025, 2.0);
    final mono = _monochromeBlack;

    for (var i = 0; i < count; i++) {
      final value = _barValue(i);
      final color = _colorAt(i, count);
      final x = (i + 0.5) * slot - barWidth / 2;
      final rawHeight = maxBarHeight * value;
      final barHeight = math.max(rawHeight, minHeight);
      final rect = Rect.fromLTWH(x, baseY - barHeight, barWidth, barHeight);
      final radius = Radius.circular(
        math.min(barWidth * 0.42, math.min(barHeight * 0.5, 4.0)),
      );

      if (value > 0.001 && w > 4) {
        // 半透明外扩晕圈替代 blur glow。
        glowPaint.color = _applyAlpha(color, opacity, 0.20);
        final glowRect = rect.inflate(math.min(slot * 0.16, 2.2));
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            glowRect,
            Radius.circular(math.min(glowRect.width * 0.42, 5.5)),
          ),
          glowPaint,
        );
      }

      fillPaint.color = _applyAlpha(color, opacity);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), fillPaint);

      if (value > 0.001) {
        final capColor =
            Color.lerp(color, Colors.white, mono ? 0.3 : 0.72) ?? Colors.white;
        final capHeight = math.min(
          barHeight * 0.5,
          math.max(math.min(barHeight * 0.22, 2.0), 0.6),
        );
        final capWidth = math.max(barWidth * 0.62, 0.5);
        final capRect = Rect.fromLTWH(
          x + (barWidth - capWidth) / 2,
          rect.top + math.min(0.4, barHeight * 0.12),
          capWidth,
          capHeight,
        );
        capPaint.color = _applyAlpha(capColor, opacity, 0.95);
        canvas.drawRRect(
          RRect.fromRectAndRadius(capRect, Radius.circular(capRect.height / 2)),
          capPaint,
        );
      }
    }
    _paintBaseline(canvas, size, opacity);
  }

  // 2) 经典镜像：以垂直中线为轴上下对称 LED 段，已亮段渐变提亮，未亮暗段。
  void _paintClassicMirror(
    Canvas canvas,
    Size size,
    int count,
    double opacity,
  ) {
    const segments = 10;
    final w = size.width;
    final h = size.height;
    final slot = w / count;
    final segWidth = math.max(slot * 0.68, math.min(slot * 0.9, 0.5));
    final centerY = h / 2;
    final halfHeight = h * 0.46;
    final segSlot = halfHeight / segments;
    final gap = math.min(segSlot * 0.22, 1.5);
    final segHeight = math.max(segSlot - gap, math.min(segSlot * 0.5, 0.5));
    final radius = Radius.circular(
      math.min(segWidth * 0.22, math.min(segHeight * 0.45, 1.6)),
    );
    final dimPaint = Paint()..style = PaintingStyle.fill;
    final litPaint = Paint()..style = PaintingStyle.fill;
    final mono = _monochromeBlack;

    for (var i = 0; i < count; i++) {
      final value = _barValue(i);
      final color = _colorAt(i, count);
      final litSegments = ((value * segments) - 1e-9)
          .ceil()
          .clamp(0, segments)
          .toInt();
      final x = (i + 0.5) * slot - segWidth / 2;

      // 暗段只画未点亮的段（已亮段不再先画暗再覆盖），并合并为单个 Path。
      if (litSegments < segments) {
        dimPaint.color = _applyAlpha(color, opacity, 0.12);
        final dimPath = Path();
        for (var j = litSegments; j < segments; j++) {
          final topY = centerY - segSlot * (j + 1) + gap / 2;
          final bottomY = centerY + segSlot * j + gap / 2;
          dimPath
            ..addRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(x, topY, segWidth, segHeight),
                radius,
              ),
            )
            ..addRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(x, bottomY, segWidth, segHeight),
                radius,
              ),
            );
        }
        canvas.drawPath(dimPath, dimPaint);
      }

      for (var j = 0; j < litSegments; j++) {
        final t = segments <= 1 ? 0.0 : j / (segments - 1);
        final litColor =
            Color.lerp(
              color,
              Colors.white,
              mono ? 0.04 + 0.14 * t : 0.06 + 0.34 * t,
            ) ??
            color;
        litPaint.color = _applyAlpha(litColor, opacity);
        final topY = centerY - segSlot * (j + 1) + gap / 2;
        final bottomY = centerY + segSlot * j + gap / 2;
        final litPath = Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, topY, segWidth, segHeight),
              radius,
            ),
          )
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, bottomY, segWidth, segHeight),
              radius,
            ),
          );
        canvas.drawPath(litPath, litPaint);
      }
    }
    _paintBaseline(canvas, size, opacity);
  }

  // 3) 圆点矩阵：每柱一列圆点（8..10 行），由下往上点亮，顶部亮点带辉光。
  void _paintDotMatrix(Canvas canvas, Size size, int count, double opacity) {
    final w = size.width;
    final h = size.height;
    final rows = (h / 18).round().clamp(8, 10).toInt();
    final slot = w / count;
    final stepY = (h * 0.92) / rows;
    final radius = math.min(slot, stepY) * 0.4;
    final bottomY = h * 0.96 - stepY * 0.5;
    final dotPaint = Paint()..style = PaintingStyle.fill;
    final glowPaint = Paint()..style = PaintingStyle.fill;
    final mono = _monochromeBlack;

    for (var i = 0; i < count; i++) {
      final value = _barValue(i);
      final color = _colorAt(i, count);
      final centerX = (i + 0.5) * slot;
      final litRows = ((value * rows) - 1e-9).ceil().clamp(0, rows).toInt();

      dotPaint.color = _applyAlpha(color, opacity, 0.14);
      final dimPath = Path();
      for (var j = 0; j < rows; j++) {
        final cy = bottomY - j * stepY;
        dimPath.addOval(
          Rect.fromCircle(center: Offset(centerX, cy), radius: radius),
        );
      }
      canvas.drawPath(dimPath, dotPaint);

      for (var j = 0; j < litRows; j++) {
        final cy = bottomY - j * stepY;
        final t = rows <= 1 ? 0.0 : j / (rows - 1);
        final litColor =
            Color.lerp(
              color,
              Colors.white,
              mono ? 0.04 + 0.12 * t : 0.08 + 0.3 * t,
            ) ??
            color;
        dotPaint.color = _applyAlpha(litColor, opacity);
        canvas.drawCircle(Offset(centerX, cy), radius, dotPaint);
      }

      if (litRows > 0 && w > 4) {
        final topRow = litRows - 1;
        final cy = bottomY - topRow * stepY;
        final t = rows <= 1 ? 0.0 : topRow / (rows - 1);
        final litColor =
            Color.lerp(
              color,
              Colors.white,
              mono ? 0.04 + 0.12 * t : 0.08 + 0.3 * t,
            ) ??
            color;
        // 半透明大圆替代 blur glow。
        glowPaint.color = _applyAlpha(litColor, opacity, 0.26);
        canvas.drawCircle(Offset(centerX, cy), radius * 1.65, glowPaint);
      }
    }
  }

  // 4) 流光曲线：32 柱幅值中点二次贝塞尔平滑波浪 + 横向多彩描边/填充/淡镜像。
  // 全部使用纯色分段绘制，不创建 Shader/MaskFilter（软件光栅稳定且省帧）。
  void _paintFlowWave(Canvas canvas, Size size, int count, double opacity) {
    if (count <= 0) return;
    final w = size.width;
    final h = size.height;
    final baselineY = h * 0.82;
    final amplitude = h * 0.66;
    double xAt(int i) => count <= 1 ? w / 2 : (i / (count - 1)) * w;
    double yAt(int i, {bool mirror = false}) {
      final value = _barValue(i);
      final offset = amplitude * value;
      if (!mirror) return baselineY - offset;
      return math.min(h, baselineY + offset * 0.26);
    }

    Path buildPath({bool mirror = false}) {
      final path = Path();
      final firstX = xAt(0);
      final firstY = yAt(0, mirror: mirror);
      path.moveTo(firstX, firstY);
      if (count == 1) {
        path.lineTo(firstX, firstY);
        return path;
      }
      for (var i = 1; i < count; i++) {
        final prevX = xAt(i - 1);
        final prevY = yAt(i - 1, mirror: mirror);
        final curX = xAt(i);
        final curY = yAt(i, mirror: mirror);
        final midX = (prevX + curX) / 2;
        final midY = (prevY + curY) / 2;
        path.quadraticBezierTo(prevX, prevY, midX, midY);
      }
      final lastX = xAt(count - 1);
      final lastY = yAt(count - 1, mirror: mirror);
      path.quadraticBezierTo(lastX, lastY, lastX, lastY);
      return path;
    }

    final wave = buildPath();
    final mirror = buildPath(mirror: true);
    final fillPath = Path.from(wave)
      ..lineTo(w, baselineY)
      ..lineTo(0, baselineY)
      ..close();
    final midColor = _colorAt(count ~/ 2, count);

    // 波浪下方填充：裁剪后按频段竖条着色（无渐变 shader）。
    canvas.save();
    canvas.clipPath(fillPath);
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final bandWidth = w / count;
    for (var i = 0; i < count; i++) {
      fillPaint.color = _applyAlpha(_colorAt(i, count), opacity, 0.24);
      canvas.drawRect(
        Rect.fromLTWH(i * bandWidth, 0, bandWidth + 0.5, h),
        fillPaint,
      );
    }
    canvas.restore();

    // 下方淡镜像描边。
    final mirrorPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = _applyAlpha(midColor, opacity, 0.16);
    canvas.drawPath(mirror, mirrorPaint);

    // 辉光：宽描边单色半透明（无 blur/shader）。
    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = _applyAlpha(midColor, opacity, 0.16);
    canvas.drawPath(wave, glowPaint);

    // 多彩描边：按频段切分二次贝塞尔中点平滑段，每段纯色。
    final segPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (count == 1) {
      segPaint.color = _applyAlpha(_colorAt(0, count), opacity);
      canvas.drawPath(wave, segPaint);
      return;
    }
    Offset pointAt(int i) => Offset(xAt(i), yAt(i));
    for (var i = 0; i < count; i++) {
      final p = pointAt(i);
      final prev = i == 0 ? p : pointAt(i - 1);
      final next = i == count - 1 ? p : pointAt(i + 1);
      final start = Offset((prev.dx + p.dx) / 2, (prev.dy + p.dy) / 2);
      final end = Offset((p.dx + next.dx) / 2, (p.dy + next.dy) / 2);
      final seg = Path()
        ..moveTo(start.dx, start.dy)
        ..quadraticBezierTo(p.dx, p.dy, end.dx, end.dy);
      segPaint.color = _applyAlpha(_colorAt(i, count), opacity);
      canvas.drawPath(seg, segPaint);
    }
  }

  // 5) 环形极光：柔光圆 + 32 段多彩内环 + 向外放射圆头短柱。
  // 内环与柱均用纯色，无 RadialGradient/SweepGradient（软件光栅稳定）。
  void _paintRadialAurora(Canvas canvas, Size size, int count, double opacity) {
    if (count <= 0) return;
    final w = size.width;
    final h = size.height;
    final minSide = math.min(w, h);
    final center = Offset(w / 2, h / 2);
    final baseRadius = minSide * 0.22;
    final maxBarLength = minSide * 0.24;
    if (baseRadius <= 0 || maxBarLength <= 0) return;
    final strokeWidth = (2 * math.pi * baseRadius / count * 0.5)
        .clamp(1.4, 6.0)
        .toDouble();
    final outerRadius = baseRadius + maxBarLength;

    // 柔光：同心半透明纯色圆（由外到内渐弱）替代径向渐变。
    final haloPaint = Paint()..style = PaintingStyle.fill;
    haloPaint.color = _applyAlpha(_colorAt(count ~/ 2, count), opacity, 0.10);
    canvas.drawCircle(center, outerRadius, haloPaint);
    haloPaint.color = _applyAlpha(_colorAt(count ~/ 2, count), opacity, 0.10);
    canvas.drawCircle(
      center,
      baseRadius + (outerRadius - baseRadius) * 0.55,
      haloPaint,
    );

    // 内环：32 段纯色圆弧，12 点方向 = colors[0]，顺时针与放射柱逐柱一致。
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(strokeWidth * 0.35, 0.8)
      ..strokeCap = StrokeCap.butt;
    final ringRect = Rect.fromCircle(center: center, radius: baseRadius);
    final sweep = 2 * math.pi / count;
    for (var i = 0; i < count; i++) {
      ringPaint.color = _applyAlpha(_colorAt(i, count), opacity, 0.85);
      final startAngle = -math.pi / 2 + i * sweep;
      canvas.drawArc(ringRect, startAngle, sweep + 0.01, false, ringPaint);
    }

    final barPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = strokeWidth;
    final barHaloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = strokeWidth * 1.9;
    final mono = _monochromeBlack;

    for (var i = 0; i < count; i++) {
      final value = _barValue(i);
      final color = _colorAt(i, count);
      final angle = -math.pi / 2 + (2 * math.pi * i) / count;
      final direction = Offset(math.cos(angle), math.sin(angle));
      final length = maxBarLength * (0.08 + 0.92 * value);
      final inner = center + direction * baseRadius;
      final outer = center + direction * (baseRadius + length);
      final litColor =
          Color.lerp(
            color,
            Colors.white,
            mono ? 0.05 + 0.1 * value : 0.1 + 0.18 * value,
          ) ??
          color;
      if (w > 4) {
        barHaloPaint.color = _applyAlpha(litColor, opacity, 0.24);
        canvas.drawLine(inner, outer, barHaloPaint);
      }
      barPaint.color = _applyAlpha(litColor, opacity);
      canvas.drawLine(inner, outer, barPaint);
    }
  }

  @override
  bool shouldRepaint(covariant SpectrumVisualizerPainter oldDelegate) {
    return oldDelegate.form != form ||
        oldDelegate.opacity != opacity ||
        oldDelegate.baselineColor != baselineColor ||
        !listEquals(oldDelegate.bars, bars) ||
        !listEquals(oldDelegate.colors, colors);
  }
}
