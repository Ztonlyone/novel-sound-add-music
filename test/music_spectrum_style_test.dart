import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/music_spectrum.dart';
import 'package:fqapp/services/music_spectrum_style.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/spectrum_visualizer.dart';

import 'support/temp_dir.dart';

Uint8List _rgba(List<List<int>> pixels) {
  final bytes = Uint8List(pixels.length * 4);
  for (var i = 0; i < pixels.length; i++) {
    final pixel = pixels[i];
    bytes[i * 4] = pixel[0];
    bytes[i * 4 + 1] = pixel[1];
    bytes[i * 4 + 2] = pixel[2];
    bytes[i * 4 + 3] = pixel.length > 3 ? pixel[3] : 255;
  }
  return bytes;
}

Color _rgb(int r, int g, int b, [int a = 255]) => Color.fromARGB(a, r, g, b);

void _paintSmoke(SpectrumVisualizerPainter painter, ui.Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, size.width, size.height),
  );
  painter.paint(canvas, size);
  final picture = recorder.endRecording();
  picture.dispose();
}

Future<int> _countOpaquePixels(
  SpectrumVisualizerPainter painter,
  int width,
  int height,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  painter.paint(canvas, ui.Size(width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return 0;
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    var count = 0;
    for (var i = 3; i < bytes.length; i += 4) {
      if (bytes[i] > 0) count++;
    }
    return count;
  } finally {
    image.dispose();
  }
}

Future<Uint8List> _renderRgba(
  SpectrumVisualizerPainter painter,
  int width,
  int height,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  painter.paint(canvas, ui.Size(width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return Uint8List(0);
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    image.dispose();
  }
}

int _alphaAt(Uint8List rgba, int width, int x, int y) =>
    rgba[(y * width + x) * 4 + 3];

int _maxAlpha(Uint8List rgba) {
  var maxA = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > maxA) maxA = rgba[i];
  }
  return maxA;
}

({int r, int g, int b, int a}) _straightPixelAt(
  Uint8List rgba,
  int width,
  int x,
  int y,
) {
  final i = (y * width + x) * 4;
  final a = rgba[i + 3];
  if (a == 0) return (r: 0, g: 0, b: 0, a: 0);
  return (
    r: (rgba[i] * 255 / a).round().clamp(0, 255),
    g: (rgba[i + 1] * 255 / a).round().clamp(0, 255),
    b: (rgba[i + 2] * 255 / a).round().clamp(0, 255),
    a: a,
  );
}

void main() {
  tearDown(() {
    clearSpectrumCoverPaletteCache();
    debugSpectrumCoverPaletteDecoder = null;
  });

  group('MusicSpectrumStyle', () {
    test('defaults are neonBars + neon', () {
      const style = MusicSpectrumStyle();
      expect(style.form, SpectrumForm.neonBars);
      expect(style.colorMode, SpectrumColorMode.neon);
      expect(SpectrumForm.values, const <SpectrumForm>[
        SpectrumForm.neonBars,
        SpectrumForm.classicMirror,
        SpectrumForm.dotMatrix,
        SpectrumForm.flowWave,
        SpectrumForm.radialAurora,
      ]);
      expect(SpectrumColorMode.values, const <SpectrumColorMode>[
        SpectrumColorMode.theme,
        SpectrumColorMode.neon,
        SpectrumColorMode.rainbow,
        SpectrumColorMode.aurora,
        SpectrumColorMode.cover,
      ]);
    });

    test('toMap and fromMap use enum names for every combination', () {
      for (final form in SpectrumForm.values) {
        for (final mode in SpectrumColorMode.values) {
          final style = MusicSpectrumStyle(form: form, colorMode: mode);
          expect(style.toMap(), <String, dynamic>{
            'form': form.name,
            'colorMode': mode.name,
          });
          expect(MusicSpectrumStyle.fromMap(style.toMap()), style);
        }
      }
    });

    test('fromMap falls back to defaults for non-map input', () {
      for (final raw in <Object?>[
        null,
        'neonBars',
        42,
        <Object?>[],
        true,
        #symbol,
      ]) {
        expect(
          MusicSpectrumStyle.fromMap(raw),
          const MusicSpectrumStyle(),
          reason: '$raw',
        );
      }
    });

    test(
      'fromMap tolerates invalid/missing fields and keeps the valid one',
      () {
        expect(
          MusicSpectrumStyle.fromMap(<String, dynamic>{
            'form': 'bogus',
            'colorMode': 'rainbow',
          }),
          const MusicSpectrumStyle(colorMode: SpectrumColorMode.rainbow),
        );
        expect(
          MusicSpectrumStyle.fromMap(<String, dynamic>{
            'form': 'dotMatrix',
            'colorMode': 42,
          }),
          const MusicSpectrumStyle(form: SpectrumForm.dotMatrix),
        );
        expect(
          MusicSpectrumStyle.fromMap(<String, dynamic>{'form': null}),
          const MusicSpectrumStyle(),
        );
        expect(
          MusicSpectrumStyle.fromMap(<String, dynamic>{
            'form': true,
            'colorMode': 'cover',
          }),
          const MusicSpectrumStyle(colorMode: SpectrumColorMode.cover),
        );
        expect(
          MusicSpectrumStyle.fromMap(const <String, dynamic>{}),
          const MusicSpectrumStyle(),
        );
      },
    );

    test('copyWith replaces only the requested fields', () {
      const base = MusicSpectrumStyle(
        form: SpectrumForm.flowWave,
        colorMode: SpectrumColorMode.aurora,
      );
      expect(base.copyWith(), base);
      expect(
        base.copyWith(form: SpectrumForm.radialAurora),
        const MusicSpectrumStyle(
          form: SpectrumForm.radialAurora,
          colorMode: SpectrumColorMode.aurora,
        ),
      );
      expect(
        base.copyWith(colorMode: SpectrumColorMode.cover),
        const MusicSpectrumStyle(
          form: SpectrumForm.flowWave,
          colorMode: SpectrumColorMode.cover,
        ),
      );
      expect(
        base.copyWith(
          form: SpectrumForm.classicMirror,
          colorMode: SpectrumColorMode.theme,
        ),
        const MusicSpectrumStyle(
          form: SpectrumForm.classicMirror,
          colorMode: SpectrumColorMode.theme,
        ),
      );
    });

    test('equality, hashCode and toString reflect both fields', () {
      const a = MusicSpectrumStyle(
        form: SpectrumForm.dotMatrix,
        colorMode: SpectrumColorMode.cover,
      );
      const b = MusicSpectrumStyle(
        form: SpectrumForm.dotMatrix,
        colorMode: SpectrumColorMode.cover,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(form: SpectrumForm.neonBars), isFalse);
      expect(a == a.copyWith(colorMode: SpectrumColorMode.neon), isFalse);
      expect(a == const MusicSpectrumStyle(), isFalse);
      final text = a.toString();
      expect(text, contains('MusicSpectrumStyle'));
      expect(text, contains('dotMatrix'));
      expect(text, contains('cover'));
    });
  });

  group('extractSpectrumCoverColors', () {
    test('returns empty for transparent, too dark, and gray pixels', () {
      final transparent = _rgba(
        List<List<int>>.generate(16, (_) => <int>[255, 0, 0, 127]),
      );
      expect(
        extractSpectrumCoverColors(transparent, width: 4, height: 4),
        isEmpty,
      );

      final black = _rgba(
        List<List<int>>.generate(16, (_) => <int>[0, 0, 0, 255]),
      );
      expect(extractSpectrumCoverColors(black, width: 4, height: 4), isEmpty);

      final dark = _rgba(<List<int>>[
        <int>[40, 0, 0],
        <int>[0, 40, 0],
        <int>[0, 0, 40],
        <int>[30, 30, 30],
      ]);
      expect(extractSpectrumCoverColors(dark, width: 2, height: 2), isEmpty);

      final gray = _rgba(<List<int>>[
        <int>[128, 128, 128],
        <int>[255, 255, 255],
        <int>[200, 200, 200],
        <int>[230, 230, 230],
      ]);
      expect(extractSpectrumCoverColors(gray, width: 2, height: 2), isEmpty);
    });

    test('returns empty for bad dimensions and empty/short buffers', () {
      final empty = Uint8List(0);
      expect(extractSpectrumCoverColors(empty, width: 0, height: 0), isEmpty);
      expect(extractSpectrumCoverColors(empty, width: 4, height: 4), isEmpty);
      expect(extractSpectrumCoverColors(empty, width: -1, height: 4), isEmpty);
      expect(extractSpectrumCoverColors(empty, width: 4, height: 0), isEmpty);
      final vivid = _rgba(<List<int>>[
        <int>[255, 0, 0],
        <int>[0, 255, 0],
      ]);
      expect(
        extractSpectrumCoverColors(vivid, width: 64, height: 64),
        isNotEmpty,
      );
      final short = Uint8List.fromList(<int>[255, 0, 0]);
      expect(extractSpectrumCoverColors(short, width: 1, height: 1), isEmpty);
    });

    test('returns one color for uniform vivid pixels', () {
      final red = _rgba(
        List<List<int>>.generate(25, (_) => <int>[255, 0, 0, 255]),
      );
      final colors = extractSpectrumCoverColors(red, width: 5, height: 5);
      expect(colors, <Color>[_rgb(255, 0, 0)]);
    });

    test('ignores alpha below 128 and keeps alpha at or above 128', () {
      final below = _rgba(
        List<List<int>>.generate(9, (_) => <int>[0, 200, 0, 127]),
      );
      expect(extractSpectrumCoverColors(below, width: 3, height: 3), isEmpty);
      final atThreshold = _rgba(
        List<List<int>>.generate(9, (_) => <int>[0, 200, 0, 128]),
      );
      expect(
        extractSpectrumCoverColors(atThreshold, width: 3, height: 3),
        <Color>[_rgb(0, 200, 0)],
      );
    });

    test('orders colors by dominance weight', () {
      final pixels = <List<int>>[
        ...List<List<int>>.generate(8, (_) => <int>[0, 0, 255]),
        ...List<List<int>>.generate(2, (_) => <int>[255, 0, 0]),
      ];
      final colors = extractSpectrumCoverColors(
        _rgba(pixels),
        width: pixels.length,
        height: 1,
      );
      expect(colors, <Color>[_rgb(0, 0, 255), _rgb(255, 0, 0)]);
    });

    test('caps at maxColors and keeps deterministic order', () {
      final pixels = <List<int>>[
        ...List<List<int>>.generate(4, (_) => <int>[255, 0, 0]),
        ...List<List<int>>.generate(3, (_) => <int>[0, 255, 0]),
        ...List<List<int>>.generate(2, (_) => <int>[0, 0, 255]),
        ...List<List<int>>.generate(1, (_) => <int>[255, 255, 0]),
      ];
      final bytes = _rgba(pixels);
      final all = extractSpectrumCoverColors(
        bytes,
        width: pixels.length,
        height: 1,
      );
      expect(all, <Color>[_rgb(255, 0, 0), _rgb(0, 255, 0), _rgb(0, 0, 255)]);
      expect(
        extractSpectrumCoverColors(
          bytes,
          width: pixels.length,
          height: 1,
          maxColors: 2,
        ),
        <Color>[_rgb(255, 0, 0), _rgb(0, 255, 0)],
      );
      expect(
        extractSpectrumCoverColors(
          bytes,
          width: pixels.length,
          height: 1,
          maxColors: 1,
        ),
        <Color>[_rgb(255, 0, 0)],
      );
      expect(
        extractSpectrumCoverColors(bytes, width: pixels.length, height: 1),
        all,
      );
    });

    test('merges near-identical shades and keeps distinct colors', () {
      final pixels = <List<int>>[
        ...List<List<int>>.generate(5, (_) => <int>[255, 0, 0]),
        ...List<List<int>>.generate(3, (_) => <int>[200, 0, 0]),
        ...List<List<int>>.generate(4, (_) => <int>[0, 0, 255]),
      ];
      final colors = extractSpectrumCoverColors(
        _rgba(pixels),
        width: pixels.length,
        height: 1,
      );
      expect(colors.length, 2);
      expect(colors.first, _rgb(255, 0, 0));
      expect(colors.last, _rgb(0, 0, 255));
    });

    test('returns empty for non-positive maxColors', () {
      final bytes = _rgba(<List<int>>[
        <int>[255, 0, 0],
        <int>[0, 0, 255],
      ]);
      expect(
        extractSpectrumCoverColors(bytes, width: 2, height: 1, maxColors: 0),
        isEmpty,
      );
      expect(
        extractSpectrumCoverColors(bytes, width: 2, height: 1, maxColors: -3),
        isEmpty,
      );
    });

    test('averages pixels within a quantization bucket', () {
      final pixels = List<List<int>>.generate(
        8,
        (i) => i.isEven ? <int>[255, 0, 0] : <int>[240, 0, 0],
      );
      final colors = extractSpectrumCoverColors(
        _rgba(pixels),
        width: pixels.length,
        height: 1,
      );
      expect(colors.length, 1);
      final red = (colors.single.r * 255).round();
      expect(red, inInclusiveRange(244, 252));
    });

    test('uses only width*height pixels from oversized buffers', () {
      final pixels = <List<int>>[
        <int>[255, 0, 0],
        <int>[255, 0, 0],
        <int>[0, 0, 255],
        <int>[0, 255, 0],
      ];
      final colors = extractSpectrumCoverColors(
        _rgba(pixels),
        width: 2,
        height: 1,
      );
      expect(colors, <Color>[_rgb(255, 0, 0)]);
    });

    test(
      'reads only the given sublistView window and mixes transparent pixels',
      () {
        final raw = _rgba(<List<int>>[
          <int>[0, 0, 255, 100], // alpha<128 忽略
          <int>[255, 0, 0, 255],
          <int>[255, 0, 0, 255],
          <int>[0, 0, 255, 255],
          <int>[0, 255, 0, 0], // 全透明忽略
        ]);
        final padded = Uint8List(raw.length + 12);
        // 前后填充鲜艳黄，确保只读取 view 范围。
        for (var i = 0; i + 3 < padded.length; i += 4) {
          padded[i] = 255;
          padded[i + 1] = 255;
          padded[i + 3] = 255;
        }
        const offset = 7;
        padded.setRange(offset, offset + raw.length, raw);
        final view = Uint8List.sublistView(padded, offset, offset + raw.length);
        final colors = extractSpectrumCoverColors(view, width: 5, height: 1);
        expect(colors, <Color>[_rgb(255, 0, 0), _rgb(0, 0, 255)]);
        expect(extractSpectrumCoverColors(raw, width: 5, height: 1), colors);
      },
    );

    test('uses a 64 RGB distance threshold for distinct colors', () {
      final distinct = <List<int>>[
        ...List<List<int>>.generate(4, (_) => <int>[200, 0, 0]),
        ...List<List<int>>.generate(3, (_) => <int>[136, 0, 0]),
      ];
      expect(
        extractSpectrumCoverColors(
          _rgba(distinct),
          width: distinct.length,
          height: 1,
        ),
        <Color>[_rgb(200, 0, 0), _rgb(136, 0, 0)],
      );
      final merged = <List<int>>[
        ...List<List<int>>.generate(4, (_) => <int>[199, 0, 0]),
        ...List<List<int>>.generate(3, (_) => <int>[136, 0, 0]),
      ];
      expect(
        extractSpectrumCoverColors(
          _rgba(merged),
          width: merged.length,
          height: 1,
        ),
        <Color>[_rgb(199, 0, 0)],
      );
    });

    test(
      'accumulates channel sums without 32-bit overflow on large images',
      () {
        // 255 × 8.5M > 2^31-1：若用 32 位累加会溢出为负并算出黑色。
        const pixelCount = 8500000;
        final bytes = Uint8List(pixelCount * 4);
        // 小端：0xFF00FFFF → 字节 [FF, FF, 00, FF] = 黄 (255,255,0,255)。
        bytes.buffer.asUint32List().fillRange(0, pixelCount, 0xFF00FFFF);
        final colors = extractSpectrumCoverColors(
          bytes,
          width: 8500,
          height: 1000,
        );
        expect(colors, <Color>[_rgb(255, 255, 0)]);
      },
    );
  });

  group('loadSpectrumCoverPalette', () {
    late Directory temp;
    late File pngFile;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fqapp-spectrum-palette-');
      pngFile = File('${temp.path}/cover.png');
    });

    tearDown(() async {
      await deleteTempDir(temp);
    });

    test('empty path and missing files return const []', () async {
      expect(await loadSpectrumCoverPalette(''), isEmpty);
      expect(await loadSpectrumCoverPalette('   '), isEmpty);
      expect(
        await loadSpectrumCoverPalette('${temp.path}/does-not-exist.png'),
        isEmpty,
      );
    });

    test('non-image file returns empty and caches the failure', () async {
      await pngFile.writeAsString('not an image');
      expect(await loadSpectrumCoverPalette(pngFile.path), isEmpty);

      // 覆盖成合法 PNG 但不清缓存：仍返回缓存的失败结果。
      final image = img.Image(width: 8, height: 8);
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          image.setPixelRgb(x, y, 255, 0, 0);
        }
      }
      await pngFile.writeAsBytes(img.encodePng(image));
      expect(await loadSpectrumCoverPalette(pngFile.path), isEmpty);

      clearSpectrumCoverPaletteCache();
      final colors = await loadSpectrumCoverPalette(pngFile.path);
      expect(colors.length, 1);
      expect((colors.single.r * 255).round(), greaterThan(200));
      expect((colors.single.g * 255).round(), lessThan(40));
    });

    test('decodes a real PNG and caches by path', () async {
      // 32×32 与 targetWidth=32 同宽，避免缩放插值产生额外过渡色。
      final image = img.Image(width: 32, height: 32);
      for (var y = 0; y < 32; y++) {
        for (var x = 0; x < 32; x++) {
          if (y < 16) {
            image.setPixelRgb(x, y, 255, 0, 0);
          } else {
            image.setPixelRgb(x, y, 0, 0, 255);
          }
        }
      }
      await pngFile.writeAsBytes(img.encodePng(image));

      final first = await loadSpectrumCoverPalette(pngFile.path);
      expect(first.length, 2);
      expect(
        first.any((c) => (c.r * 255).round() > 200 && (c.b * 255).round() < 40),
        isTrue,
      );
      expect(
        first.any((c) => (c.b * 255).round() > 200 && (c.r * 255).round() < 40),
        isTrue,
      );

      // 删除文件后命中缓存，仍返回相同颜色。
      await pngFile.delete();
      final cached = await loadSpectrumCoverPalette(pngFile.path);
      expect(cached, first);

      // 清缓存后重新读取，文件已不存在 → 空。
      clearSpectrumCoverPaletteCache();
      expect(await loadSpectrumCoverPalette(pngFile.path), isEmpty);
    });

    test('keeps straight colors for semi-transparent PNG pixels', () async {
      final image = img.Image(width: 32, height: 32);
      for (var y = 0; y < 32; y++) {
        for (var x = 0; x < 32; x++) {
          image.setPixelRgba(x, y, 255, 0, 0, 128);
        }
      }
      await pngFile.writeAsBytes(img.encodePng(image));

      final colors = await loadSpectrumCoverPalette(pngFile.path);
      expect(colors.length, 1);
      // 未预乘：应为鲜红 255 而非预乘压暗后的 ~128。
      expect((colors.single.r * 255).round(), greaterThan(230));
      expect((colors.single.g * 255).round(), lessThan(30));
      expect((colors.single.b * 255).round(), lessThan(30));
    });

    test(
      'downscales a 256x128 PNG proportionally, dedupes concurrent loads and returns immutable lists',
      () async {
        final image = img.Image(width: 256, height: 128);
        for (var y = 0; y < 128; y++) {
          for (var x = 0; x < 256; x++) {
            if (y < 96) {
              image.setPixelRgb(x, y, 255, 0, 0);
            } else {
              image.setPixelRgb(x, y, 0, 0, 255);
            }
          }
        }
        final file = File('${temp.path}/cover_256x128.png');
        await file.writeAsBytes(img.encodePng(image));

        final first = loadSpectrumCoverPalette(file.path);
        final second = loadSpectrumCoverPalette(file.path);
        expect(identical(first, second), isTrue);
        final results = await Future.wait(<Future<List<Color>>>[first, second]);
        expect(results[0], results[1]);
        expect(results[0].length, 2);
        // 上方 75% 红色为主导色，下方 25% 蓝色次之（等比缩放后权重顺序不变）。
        expect((results[0].first.r * 255).round(), greaterThan(200));
        expect((results[0].first.b * 255).round(), lessThan(40));
        expect((results[0].last.b * 255).round(), greaterThan(200));
        expect((results[0].last.r * 255).round(), lessThan(40));
        expect(
          () => results[0].add(const Color(0xFF000000)),
          throwsUnsupportedError,
        );
        expect(() => results[0].clear(), throwsUnsupportedError);

        final missing = await loadSpectrumCoverPalette(
          '${temp.path}/missing.png',
        );
        expect(missing, isEmpty);
        expect(
          () => missing.add(const Color(0xFF000000)),
          throwsUnsupportedError,
        );
      },
    );

    test(
      'clear during an in-flight load does not cache stale results',
      () async {
        const red = <Color>[Color(0xFFFF0000)];
        const blue = <Color>[Color(0xFF0000FF)];
        final firstGate = Completer<List<Color>>();
        final secondGate = Completer<List<Color>>();
        var calls = 0;
        debugSpectrumCoverPaletteDecoder = (String path) {
          calls++;
          return calls == 1 ? firstGate.future : secondGate.future;
        };

        const path = '/virtual/spectrum-race.png';
        final first = loadSpectrumCoverPalette(path);
        expect(calls, 1);
        // 在途请求去重：同路径第二次调用复用同一 Future。
        expect(identical(first, loadSpectrumCoverPalette(path)), isTrue);

        clearSpectrumCoverPaletteCache();
        final second = loadSpectrumCoverPalette(path);
        expect(calls, 2);
        expect(identical(first, second), isFalse);

        firstGate.complete(red);
        expect(await first, red);

        // 过期请求不写缓存：第二次请求仍在途时，新调用应复用第二个 Future，
        // 而不是命中过期的红色缓存。
        final mid = loadSpectrumCoverPalette(path);
        expect(identical(mid, second), isTrue);

        secondGate.complete(blue);
        expect(await second, blue);
        debugSpectrumCoverPaletteDecoder = null;

        // 缓存命中（文件并不存在），且返回列表不可变。
        final cached = await loadSpectrumCoverPalette(path);
        expect(cached, blue);
        expect(
          () => cached.add(const Color(0xFF000000)),
          throwsUnsupportedError,
        );
      },
    );
  });

  group('resolveSpectrumColors', () {
    const light = HomePalette(false);
    const dark = HomePalette(true);
    const eink = HomePalette(false, eink: true);
    const neonFirst = Color(0xFF22D3EE);
    const neonLast = Color(0xFFFB7185);
    const auroraFirst = Color(0xFF34D399);
    const auroraLast = Color(0xFFA78BFA);

    test('theme mode fills with palette accentFill', () {
      for (final palette in <HomePalette>[light, dark]) {
        final colors = resolveSpectrumColors(
          SpectrumColorMode.theme,
          palette,
          count: 32,
        );
        expect(colors.length, 32);
        expect(colors.every((c) => c == palette.accentFill), isTrue);
      }
    });

    test('neon and aurora sample four stops linearly', () {
      final neon = resolveSpectrumColors(
        SpectrumColorMode.neon,
        light,
        count: 32,
      );
      expect(neon.length, 32);
      expect(neon.first, neonFirst);
      expect(neon.last, neonLast);
      expect(neon[16], isNot(neonFirst));
      expect(neon[16], isNot(neonLast));

      final aurora = resolveSpectrumColors(
        SpectrumColorMode.aurora,
        light,
        count: 32,
      );
      expect(aurora.length, 32);
      expect(aurora.first, auroraFirst);
      expect(aurora.last, auroraLast);

      expect(
        resolveSpectrumColors(SpectrumColorMode.neon, light, count: 4),
        const <Color>[
          Color(0xFF22D3EE),
          Color(0xFF818CF8),
          Color(0xFFE879F9),
          Color(0xFFFB7185),
        ],
      );
      expect(
        resolveSpectrumColors(SpectrumColorMode.aurora, light, count: 4),
        const <Color>[
          Color(0xFF34D399),
          Color(0xFF22D3EE),
          Color(0xFF60A5FA),
          Color(0xFFA78BFA),
        ],
      );
      expect(
        resolveSpectrumColors(SpectrumColorMode.neon, light, count: 1),
        <Color>[neonFirst],
      );
      expect(
        resolveSpectrumColors(SpectrumColorMode.neon, light, count: 2),
        <Color>[neonFirst, neonLast],
      );
    });

    test('rainbow walks the hue wheel per bar', () {
      const count = 32;
      final colors = resolveSpectrumColors(
        SpectrumColorMode.rainbow,
        light,
        count: count,
      );
      expect(colors.length, count);
      expect(colors.first, HSVColor.fromAHSV(1, 0, 0.78, 1).toColor());
      final lastHue = HSVColor.fromColor(colors.last).hue;
      expect(lastHue, closeTo(330 * (count - 1) / count, 0.5));
      final unique = colors.toSet();
      expect(unique.length, count);
      for (var i = 1; i < count; i++) {
        expect(colors[i], isNot(colors[i - 1]));
      }
    });

    test('cover mode uses given colors and falls back to neon', () {
      const single = <Color>[Color(0xFFFF0000)];
      final filled = resolveSpectrumColors(
        SpectrumColorMode.cover,
        light,
        coverColors: single,
        count: 8,
      );
      expect(filled, List<Color>.filled(8, const Color(0xFFFF0000)));

      const stops = <Color>[
        Color(0xFFFF0000),
        Color(0xFF00FF00),
        Color(0xFF0000FF),
      ];
      final sampled = resolveSpectrumColors(
        SpectrumColorMode.cover,
        light,
        coverColors: stops,
        count: 5,
      );
      expect(sampled.length, 5);
      expect(sampled.first, stops.first);
      expect(sampled.last, stops.last);
      expect(sampled[2], stops[1]);
      expect(sampled[1], isNot(stops.first));
      expect(sampled[1], isNot(stops[1]));

      expect(
        resolveSpectrumColors(SpectrumColorMode.cover, light, count: 8),
        resolveSpectrumColors(SpectrumColorMode.neon, light, count: 8),
      );
      expect(
        resolveSpectrumColors(
          SpectrumColorMode.cover,
          light,
          coverColors: const <Color>[],
          count: 8,
        ),
        resolveSpectrumColors(SpectrumColorMode.neon, light, count: 8),
      );
    });

    test('eink palette forces black regardless of mode', () {
      for (final mode in SpectrumColorMode.values) {
        final colors = resolveSpectrumColors(
          mode,
          eink,
          coverColors: const <Color>[Color(0xFFFF0000)],
          count: 16,
        );
        expect(colors.length, 16);
        expect(colors.every((c) => c == Colors.black), isTrue, reason: '$mode');
      }
    });

    test('non-positive count returns empty for every mode', () {
      for (final mode in SpectrumColorMode.values) {
        expect(
          resolveSpectrumColors(mode, light, count: 0),
          isEmpty,
          reason: '$mode',
        );
        expect(
          resolveSpectrumColors(mode, eink, count: -4),
          isEmpty,
          reason: '$mode eink',
        );
      }
    });

    test('samples counts 3 and 64 consistently across modes', () {
      final neon3 = resolveSpectrumColors(
        SpectrumColorMode.neon,
        light,
        count: 3,
      );
      expect(neon3.length, 3);
      expect(neon3.first, neonFirst);
      expect(neon3.last, neonLast);
      expect(
        neon3[1],
        Color.lerp(const Color(0xFF818CF8), const Color(0xFFE879F9), 0.5),
      );

      for (final mode in SpectrumColorMode.values) {
        final cover = mode == SpectrumColorMode.cover
            ? const <Color>[Color(0xFFFF0000), Color(0xFF0000FF)]
            : null;
        final c64 = resolveSpectrumColors(
          mode,
          light,
          coverColors: cover,
          count: 64,
        );
        expect(c64.length, 64, reason: '$mode');
        if (mode == SpectrumColorMode.rainbow) {
          expect(c64.toSet().length, 64);
          final hue = HSVColor.fromColor(c64.last).hue;
          expect(hue, closeTo(330 * 63 / 64, 0.5));
        }
        if (mode == SpectrumColorMode.cover) {
          expect(c64.first, const Color(0xFFFF0000));
          expect(c64.last, const Color(0xFF0000FF));
        }
        if (mode == SpectrumColorMode.aurora) {
          expect(c64.first, auroraFirst);
          expect(c64.last, auroraLast);
        }
      }

      final theme1 = resolveSpectrumColors(
        SpectrumColorMode.theme,
        dark,
        count: 1,
      );
      expect(theme1, <Color>[dark.accentFill]);
      final rainbow3 = resolveSpectrumColors(
        SpectrumColorMode.rainbow,
        light,
        count: 3,
      );
      expect(rainbow3.length, 3);
      expect(rainbow3[1], HSVColor.fromAHSV(1, 110, 0.78, 1).toColor());
      expect(
        resolveSpectrumColors(
          SpectrumColorMode.cover,
          eink,
          count: 64,
        ).every((c) => c == Colors.black),
        isTrue,
      );
    });
  });

  group('SpectrumVisualizerPainter smoke', () {
    final neonColors = resolveSpectrumColors(
      SpectrumColorMode.neon,
      const HomePalette(false),
    );
    final bars = List<double>.generate(
      kSpectrumBarCount,
      (i) => 0.15 + 0.8 * ((i * 7) % kSpectrumBarCount) / kSpectrumBarCount,
    );
    final badBars = <double>[
      double.nan,
      double.infinity,
      double.negativeInfinity,
      -2.5,
      4.0,
      0.5,
      double.nan,
    ];
    final shortBars = <double>[0.2, 0.9, 0.4];
    final longBars = List<double>.generate(40, (i) => (i % 10) / 10);

    test('all forms paint across sizes and safety inputs without throwing', () {
      final sizes = <ui.Size>[
        ui.Size.zero,
        const ui.Size(1, 1),
        const ui.Size(120, 120),
        const ui.Size(320, 90),
        const ui.Size(390, 600),
        const ui.Size(1, 300),
        const ui.Size(500, 1),
      ];
      final barSets = <List<double>>[
        const <double>[],
        shortBars,
        bars,
        badBars,
        longBars,
      ];
      for (final form in SpectrumForm.values) {
        for (final size in sizes) {
          for (final barSet in barSets) {
            final painter = SpectrumVisualizerPainter(
              form: form,
              bars: barSet,
              colors: neonColors,
              baselineColor: const Color(0x33FFFFFF),
            );
            expect(
              () => _paintSmoke(painter, size),
              returnsNormally,
              reason: '$form $size bars=${barSet.length}',
            );
          }
        }
      }
    });

    test('non-finite sizes and edge opacity/color inputs are safe', () {
      for (final form in SpectrumForm.values) {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder, const ui.Rect.fromLTWH(0, 0, 8, 8));
        for (final size in <ui.Size>[
          const ui.Size(double.nan, 100),
          const ui.Size(100, double.infinity),
          const ui.Size(-10, -10),
        ]) {
          final painter = SpectrumVisualizerPainter(
            form: form,
            bars: bars,
            colors: neonColors,
          );
          expect(
            () => painter.paint(canvas, size),
            returnsNormally,
            reason: '$form $size',
          );
        }
        recorder.endRecording().dispose();

        for (final opacity in <double>[0.0, -1.0, 2.0, double.nan]) {
          expect(
            () => _paintSmoke(
              SpectrumVisualizerPainter(
                form: form,
                bars: bars,
                colors: neonColors,
                opacity: opacity,
              ),
              const ui.Size(120, 120),
            ),
            returnsNormally,
            reason: '$form opacity=$opacity',
          );
        }
        for (final colors in <List<Color>>[
          const <Color>[],
          const <Color>[Color(0xFFFF0000)],
          const <Color>[Color(0xFFFF0000), Color(0xFF00FF00)],
        ]) {
          expect(
            () => _paintSmoke(
              SpectrumVisualizerPainter(
                form: form,
                bars: shortBars,
                colors: colors,
              ),
              const ui.Size(120, 120),
            ),
            returnsNormally,
            reason: '$form colors=${colors.length}',
          );
        }
      }
    });

    test('each form renders visible pixels at 120x120', () async {
      for (final form in SpectrumForm.values) {
        final opacity = form == SpectrumForm.radialAurora ? 1.0 : 0.8;
        final painter = SpectrumVisualizerPainter(
          form: form,
          bars: bars,
          colors: neonColors,
          opacity: opacity,
          baselineColor: const Color(0xFF888888),
        );
        final painted = await _countOpaquePixels(painter, 120, 120);
        expect(painted, greaterThan(0), reason: '$form');
      }
    });

    test('eink black palette paints for all forms', () async {
      const eink = HomePalette(false, eink: true);
      final black = resolveSpectrumColors(SpectrumColorMode.neon, eink);
      expect(black.every((c) => c == Colors.black), isTrue);
      for (final form in SpectrumForm.values) {
        final painter = SpectrumVisualizerPainter(
          form: form,
          bars: bars,
          colors: black,
          baselineColor: eink.line,
        );
        expect(
          () => _paintSmoke(painter, const ui.Size(300, 120)),
          returnsNormally,
          reason: '$form',
        );
        expect(
          await _countOpaquePixels(painter, 120, 120),
          greaterThan(0),
          reason: '$form',
        );
      }
    });

    test('eink renders grayscale dark pixels for every form', () async {
      const eink = HomePalette(false, eink: true);
      final black = resolveSpectrumColors(SpectrumColorMode.neon, eink);
      for (final form in SpectrumForm.values) {
        final data = await _renderRgba(
          SpectrumVisualizerPainter(
            form: form,
            bars: bars,
            colors: black,
            baselineColor: eink.line,
          ),
          120,
          120,
        );
        var painted = 0;
        var colored = 0;
        var bright = 0;
        for (var i = 0; i + 3 < data.length; i += 4) {
          final a = data[i + 3];
          if (a <= 0) continue;
          painted++;
          final r = data[i];
          final g = data[i + 1];
          final b = data[i + 2];
          if ((r - g).abs() > 2 || (g - b).abs() > 2 || (r - b).abs() > 2) {
            colored++;
          }
          if (r > 96 || g > 96 || b > 96) bright++;
        }
        expect(painted, greaterThan(0), reason: '$form');
        expect(colored, 0, reason: '$form');
        expect(bright, 0, reason: '$form');
      }
    });

    test('opacity scales rendered alpha for every form', () async {
      for (final form in SpectrumForm.values) {
        final full = await _renderRgba(
          SpectrumVisualizerPainter(
            form: form,
            bars: bars,
            colors: neonColors,
            opacity: 1.0,
          ),
          120,
          120,
        );
        final dim = await _renderRgba(
          SpectrumVisualizerPainter(
            form: form,
            bars: bars,
            colors: neonColors,
            opacity: 0.25,
          ),
          120,
          120,
        );
        final fullMax = _maxAlpha(full);
        final dimMax = _maxAlpha(dim);
        expect(fullMax, greaterThan(40), reason: '$form full');
        expect(dimMax, greaterThan(0), reason: '$form dim');
        expect(
          dimMax,
          lessThan(fullMax * 0.6),
          reason: '$form dim=$dimMax full=$fullMax',
        );
      }
    });

    test('radialAurora ink is centered around the canvas middle', () async {
      const size = 240;
      final data = await _renderRgba(
        SpectrumVisualizerPainter(
          form: SpectrumForm.radialAurora,
          bars: List<double>.filled(kSpectrumBarCount, 0.8),
          colors: neonColors,
        ),
        size,
        size,
      );
      var sumA = 0.0;
      var sumX = 0.0;
      var sumY = 0.0;
      for (var y = 0; y < size; y++) {
        for (var x = 0; x < size; x++) {
          final a = _alphaAt(data, size, x, y);
          if (a == 0) continue;
          sumA += a;
          sumX += a * (x + 0.5);
          sumY += a * (y + 0.5);
        }
      }
      expect(sumA, greaterThan(0));
      expect(sumX / sumA, closeTo(size / 2, 6));
      expect(sumY / sumA, closeTo(size / 2, 6));
    });

    test('radialAurora ring colors align with the bar angles', () async {
      const size = 400;
      const red = Color(0xFFFF0000);
      const green = Color(0xFF00FF00);
      const blue = Color(0xFF0000FF);
      const yellow = Color(0xFFFFFF00);
      final blocks = List<Color>.generate(kSpectrumBarCount, (i) {
        if (i < 8) return red;
        if (i < 16) return green;
        if (i < 24) return blue;
        return yellow;
      });
      final data = await _renderRgba(
        SpectrumVisualizerPainter(
          form: SpectrumForm.radialAurora,
          bars: List<double>.filled(kSpectrumBarCount, 0.0),
          colors: blocks,
        ),
        size,
        size,
      );
      // baseRadius = 400 * 0.22 = 88，中心 (200, 200)。
      ({int r, int g, int b, int a}) ringPixel(int dx, int dy) {
        var best = (r: 0, g: 0, b: 0, a: 0);
        for (var y = 200 + dy - 4; y <= 200 + dy + 4; y++) {
          for (var x = 200 + dx - 4; x <= 200 + dx + 4; x++) {
            final pixel = _straightPixelAt(data, size, x, y);
            if (pixel.a > best.a) best = pixel;
          }
        }
        return best;
      }

      final top = ringPixel(0, -88); // 12 点 → colors[0] 红
      expect(top.a, greaterThan(0));
      expect(top.r, greaterThan(200), reason: 'top=$top');
      expect(top.g, lessThan(80), reason: 'top=$top');
      expect(top.b, lessThan(80), reason: 'top=$top');

      final right = ringPixel(88, 0); // 3 点 → 第 count/4 柱（绿）
      expect(right.a, greaterThan(0));
      expect(right.g, greaterThan(200), reason: 'right=$right');
      expect(right.r, lessThan(80), reason: 'right=$right');
      expect(right.b, lessThan(80), reason: 'right=$right');

      final bottom = ringPixel(0, 88); // 6 点 → 第 count/2 柱（蓝）
      expect(bottom.a, greaterThan(0));
      expect(bottom.b, greaterThan(200), reason: 'bottom=$bottom');
      expect(bottom.r, lessThan(80), reason: 'bottom=$bottom');
      expect(bottom.g, lessThan(80), reason: 'bottom=$bottom');

      final left = ringPixel(-88, 0); // 9 点 → 第 3count/4 柱（黄）
      expect(left.a, greaterThan(0));
      expect(left.r, greaterThan(200), reason: 'left=$left');
      expect(left.g, greaterThan(200), reason: 'left=$left');
      expect(left.b, lessThan(100), reason: 'left=$left');
    });

    test(
      'classicMirror is vertically symmetric around the center line',
      () async {
        const width = 160;
        const height = 120;
        final data = await _renderRgba(
          SpectrumVisualizerPainter(
            form: SpectrumForm.classicMirror,
            bars: bars,
            colors: neonColors,
          ),
          width,
          height,
        );
        var lit = 0;
        var mismatched = 0;
        for (var y = 0; y < height ~/ 2; y++) {
          for (var x = 0; x < width; x++) {
            final top = _alphaAt(data, width, x, y);
            final bottom = _alphaAt(data, width, x, height - 1 - y);
            if (top > 0) lit++;
            if ((top - bottom).abs() > 3) mismatched++;
          }
        }
        expect(lit, greaterThan(0));
        expect(mismatched, 0);
      },
    );

    test('flowWave rests and fills back to its baseline', () async {
      const width = 200;
      const height = 100;
      final flat = await _renderRgba(
        SpectrumVisualizerPainter(
          form: SpectrumForm.flowWave,
          bars: List<double>.filled(kSpectrumBarCount, 0.0),
          colors: neonColors,
        ),
        width,
        height,
      );
      // baselineY = 82：静音时波线落在基线上，底部无溢出。
      var baselineInk = 0;
      for (var y = 80; y <= 84; y++) {
        for (var x = 0; x < width; x++) {
          if (_alphaAt(flat, width, x, y) > 0) baselineInk++;
        }
      }
      expect(baselineInk, greaterThan(0));
      var bottomInk = 0;
      for (var y = 95; y < height; y++) {
        for (var x = 0; x < width; x++) {
          if (_alphaAt(flat, width, x, y) > 0) bottomInk++;
        }
      }
      expect(bottomInk, 0);

      final peakedBars = List<double>.filled(kSpectrumBarCount, 0.0);
      peakedBars[kSpectrumBarCount ~/ 2] = 1.0;
      final peaked = await _renderRgba(
        SpectrumVisualizerPainter(
          form: SpectrumForm.flowWave,
          bars: peakedBars,
          colors: neonColors,
        ),
        width,
        height,
      );
      const peakX = width ~/ 2; // bar 16 位于 x ≈ 16/31 * 200 ≈ 103
      // 峰值下方（波线与基线之间）有填充，远离峰值的同一高度为透明。
      var peakFilled = false;
      for (var y = 50; y <= 70; y++) {
        for (var x = peakX - 2; x <= peakX + 2; x++) {
          if (_alphaAt(peaked, width, x, y) > 0) peakFilled = true;
        }
      }
      expect(peakFilled, isTrue);
      var farEmpty = true;
      for (var y = 50; y <= 60; y++) {
        for (var x = 0; x <= 2; x++) {
          if (_alphaAt(peaked, width, x, y) > 0) farEmpty = false;
        }
      }
      expect(farEmpty, isTrue);
    });

    test('shouldRepaint compares form, opacity, baseline, bars and colors', () {
      SpectrumVisualizerPainter make({
        SpectrumForm form = SpectrumForm.neonBars,
        List<double>? values,
        List<Color>? palette,
        double opacity = 1.0,
        Color baseline = Colors.transparent,
      }) => SpectrumVisualizerPainter(
        form: form,
        bars: values ?? bars,
        colors: palette ?? neonColors,
        opacity: opacity,
        baselineColor: baseline,
      );

      final base = make();
      expect(base.shouldRepaint(make()), isFalse);
      expect(base.shouldRepaint(make(values: List<double>.of(bars))), isFalse);
      expect(
        base.shouldRepaint(make(palette: List<Color>.of(neonColors))),
        isFalse,
      );
      expect(
        base.shouldRepaint(make(form: SpectrumForm.classicMirror)),
        isTrue,
      );
      expect(base.shouldRepaint(make(form: SpectrumForm.dotMatrix)), isTrue);
      expect(base.shouldRepaint(make(form: SpectrumForm.flowWave)), isTrue);
      expect(base.shouldRepaint(make(form: SpectrumForm.radialAurora)), isTrue);
      expect(base.shouldRepaint(make(opacity: 0.5)), isTrue);
      expect(
        base.shouldRepaint(make(baseline: const Color(0xFF112233))),
        isTrue,
      );
      final changedBars = List<double>.of(bars);
      changedBars[3] = 0.01;
      expect(base.shouldRepaint(make(values: changedBars)), isTrue);
      expect(base.shouldRepaint(make(values: <double>[])), isTrue);
      final changedColors = List<Color>.of(neonColors);
      changedColors[0] = const Color(0xFF000000);
      expect(base.shouldRepaint(make(palette: changedColors)), isTrue);
      expect(base.shouldRepaint(make(palette: const <Color>[])), isTrue);
    });
  });
}
