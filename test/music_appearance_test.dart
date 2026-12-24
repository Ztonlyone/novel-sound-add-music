import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_appearance.dart';
import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_spectrum_style.dart';

import 'support/temp_dir.dart';

Map<String, dynamic>? _copyConfig(Map<String, dynamic>? source) {
  if (source == null) return null;
  return <String, dynamic>{
    for (final entry in source.entries)
      entry.key: entry.value is List
          ? List<Object?>.of(entry.value as List)
          : entry.value,
  };
}

class _FakeLibrary extends Fake implements MusicLibraryStore {
  Map<String, dynamic>? styleConfig;
  Map<String, dynamic>? backgroundConfig;
  Map<String, dynamic>? playbackConfig;
  Map<String, dynamic>? spectrumConfig;
  Map<String, dynamic>? desktopStyleConfig;
  Map<String, dynamic>? vinylDiscConfigData;

  bool ready = true;
  bool throwOnIsReady = false;

  int styleReads = 0;
  int backgroundReads = 0;
  int playbackReads = 0;
  int spectrumReads = 0;
  int desktopStyleReads = 0;
  int vinylDiscReads = 0;
  int styleSaves = 0;
  int backgroundSaves = 0;
  int playbackSaves = 0;
  int spectrumSaves = 0;
  int desktopStyleSaves = 0;
  int vinylDiscSaves = 0;
  int imageSaves = 0;
  final List<String> deletedBackgrounds = <String>[];

  bool throwStyleRead = false;
  bool throwBackgroundRead = false;
  bool throwPlaybackRead = false;
  bool throwSpectrumRead = false;
  bool throwDesktopStyleRead = false;
  bool throwVinylDiscRead = false;
  bool throwStyleSave = false;
  bool throwBackgroundSave = false;
  bool throwPlaybackSave = false;
  bool throwSpectrumSave = false;
  bool throwDesktopStyleSave = false;
  bool throwVinylDiscSave = false;
  bool throwOnDeleteBackground = false;

  Completer<void>? styleSaveGate;
  Completer<void>? backgroundSaveGate;
  Completer<void>? spectrumSaveGate;
  Completer<void>? desktopStyleSaveGate;
  Completer<void>? vinylDiscSaveGate;
  void Function()? onStyleSave;
  void Function()? onBackgroundSave;
  void Function()? onSpectrumSave;

  Object? imageError;
  String? saveImageResult;
  bool imageReturnsNull = false;
  List<int>? savedBytes;
  String? savedExtension;

  @override
  bool get isReady {
    if (throwOnIsReady) throw StateError('readiness unavailable');
    return ready;
  }

  @override
  Map<String, dynamic>? lyricsStyleConfig() {
    styleReads++;
    if (throwStyleRead) throw StateError('style read failed');
    return _copyConfig(styleConfig);
  }

  @override
  Future<bool> deleteBackgroundImage(String path) async {
    if (throwOnDeleteBackground) throw StateError('delete failed');
    deletedBackgrounds.add(path);
    return true;
  }

  @override
  Map<String, dynamic>? playerBackgroundConfig() {
    backgroundReads++;
    if (throwBackgroundRead) throw StateError('background read failed');
    return _copyConfig(backgroundConfig);
  }

  @override
  Future<void> saveLyricsStyleConfig(Map<String, dynamic> config) async {
    styleSaves++;
    onStyleSave?.call();
    final gate = styleSaveGate;
    if (gate != null) await gate.future;
    if (throwStyleSave) throw StateError('style save failed');
    styleConfig = _copyConfig(config);
  }

  @override
  Future<void> savePlayerBackgroundConfig(Map<String, dynamic> config) async {
    backgroundSaves++;
    onBackgroundSave?.call();
    final gate = backgroundSaveGate;
    if (gate != null) await gate.future;
    if (throwBackgroundSave) throw StateError('background save failed');
    backgroundConfig = _copyConfig(config);
  }

  @override
  Map<String, dynamic>? playbackStyleConfig() {
    playbackReads++;
    if (throwPlaybackRead) throw StateError('playback style read failed');
    return _copyConfig(playbackConfig);
  }

  @override
  Future<void> savePlaybackStyleConfig(Map<String, dynamic> config) async {
    playbackSaves++;
    if (throwPlaybackSave) throw StateError('playback style save failed');
    playbackConfig = _copyConfig(config);
  }

  @override
  Map<String, dynamic>? spectrumStyleConfig() {
    spectrumReads++;
    if (throwSpectrumRead) throw StateError('spectrum read failed');
    return _copyConfig(spectrumConfig);
  }

  @override
  Future<void> saveSpectrumStyleConfig(Map<String, dynamic> config) async {
    spectrumSaves++;
    onSpectrumSave?.call();
    final gate = spectrumSaveGate;
    if (gate != null) await gate.future;
    if (throwSpectrumSave) throw StateError('spectrum save failed');
    spectrumConfig = _copyConfig(config);
  }

  @override
  Map<String, dynamic>? desktopLyricsStyleConfig() {
    desktopStyleReads++;
    if (throwDesktopStyleRead) throw StateError('desktop style read failed');
    return _copyConfig(desktopStyleConfig);
  }

  @override
  Future<void> saveDesktopLyricsStyleConfig(Map<String, dynamic> config) async {
    desktopStyleSaves++;
    final gate = desktopStyleSaveGate;
    if (gate != null) await gate.future;
    if (throwDesktopStyleSave) throw StateError('desktop style save failed');
    desktopStyleConfig = _copyConfig(config);
  }

  @override
  Map<String, dynamic>? vinylDiscConfig() {
    vinylDiscReads++;
    if (throwVinylDiscRead) throw StateError('vinyl disc read failed');
    return _copyConfig(vinylDiscConfigData);
  }

  @override
  Future<void> saveVinylDiscConfig(Map<String, dynamic> config) async {
    vinylDiscSaves++;
    final gate = vinylDiscSaveGate;
    if (gate != null) await gate.future;
    if (throwVinylDiscSave) throw StateError('vinyl disc save failed');
    vinylDiscConfigData = _copyConfig(config);
  }

  @override
  Future<String?> saveBackgroundImage(List<int> bytes, String extension) async {
    imageSaves++;
    final failure = imageError;
    if (failure != null) throw failure;
    savedBytes = List<int>.of(bytes);
    savedExtension = extension;
    if (imageReturnsNull) return null;
    return saveImageResult ?? '/fake/backgrounds/bg_1.$extension';
  }
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('MusicLyricsStyle', () {
    test('defaults and toMap use enum names', () {
      const style = MusicLyricsStyle();
      expect(style.fontFamily, MusicLyricFontFamily.system);
      expect(style.fontSize, MusicLyricFontSize.medium);
      expect(style.alignment, MusicLyricAlignment.center);
      expect(style.backgroundTransparency, 0.0);
      expect(style.baseColor, MusicLyricColor.auto);
      expect(style.highlightColor, MusicLyricColor.auto);
      expect(style.karaokeGradient, isTrue);
      expect(style.toMap(), {
        'fontFamily': 'system',
        'fontSize': 'medium',
        'alignment': 'center',
        'backgroundTransparency': 0.0,
        'baseColor': 'auto',
        'highlightColor': 'auto',
        'karaokeGradient': true,
      });
      expect(musicLyricFontFamilyName(MusicLyricFontFamily.system), isNull);
      expect(
        musicLyricFontFamilyName(MusicLyricFontFamily.serif),
        'Home Serif',
      );
      expect(musicLyricFontFamilyName(MusicLyricFontFamily.mono), 'Home Mono');
      expect(
        musicLyricFontFamilyName(MusicLyricFontFamily.serif, traditional: true),
        isNull,
      );
      expect(
        musicLyricFontFamilyName(MusicLyricFontFamily.mono, traditional: true),
        'Home Mono',
      );
      expect(musicLyricFontFamilyFallback(MusicLyricFontFamily.system), isNull);
      expect(
        musicLyricFontFamilyFallback(MusicLyricFontFamily.serif),
        kMusicLyricSerifFallback,
      );
      expect(
        musicLyricFontFamilyFallback(
          MusicLyricFontFamily.serif,
          traditional: true,
        ),
        kMusicLyricSerifTraditionalFallback,
      );
      expect(
        musicLyricFontFamilyFallback(
          MusicLyricFontFamily.mono,
          traditional: true,
        ),
        kMusicLyricMonoFallback,
      );
      expect(
        kMusicLyricSerifTraditionalFallback,
        contains('Noto Serif CJK TC'),
      );
      expect(kMusicLyricMonoFallback, contains('Roboto Mono'));
    });

    test('copyWith and toMap normalize background transparency', () {
      const base = MusicLyricsStyle();
      expect(
        base
            .copyWith(backgroundTransparency: double.nan)
            .backgroundTransparency,
        0.0,
      );
      expect(
        base.copyWith(backgroundTransparency: -0.5).backgroundTransparency,
        0.0,
      );
      expect(
        base.copyWith(backgroundTransparency: 2.0).backgroundTransparency,
        1.0,
      );
      expect(
        const MusicLyricsStyle(
          backgroundTransparency: 2.0,
        ).toMap()['backgroundTransparency'],
        1.0,
      );
      expect(
        const MusicLyricsStyle(
          backgroundTransparency: double.nan,
        ).toMap()['backgroundTransparency'],
        0.0,
      );
    });

    test('round-trips font family, alignment and background transparency', () {
      for (final family in MusicLyricFontFamily.values) {
        for (final alignment in MusicLyricAlignment.values) {
          for (final transparency in <double>[0.0, 0.25, 0.5, 1.0]) {
            final style = MusicLyricsStyle(
              fontFamily: family,
              alignment: alignment,
              backgroundTransparency: transparency,
            );
            expect(MusicLyricsStyle.fromMap(style.toMap()), style);
          }
        }
      }
    });

    test('fromMap clamps transparency and tolerates invalid new fields', () {
      expect(
        MusicLyricsStyle.fromMap({
          'fontFamily': 'fancy',
          'alignment': 'justify',
          'backgroundTransparency': 'half',
        }),
        const MusicLyricsStyle(),
      );
      expect(
        MusicLyricsStyle.fromMap({
          'backgroundTransparency': -0.5,
        }).backgroundTransparency,
        0.0,
      );
      expect(
        MusicLyricsStyle.fromMap({
          'backgroundTransparency': 3,
        }).backgroundTransparency,
        1.0,
      );
      expect(
        MusicLyricsStyle.fromMap({
          'backgroundTransparency': double.nan,
        }).backgroundTransparency,
        0.0,
      );
      expect(
        MusicLyricsStyle.fromMap({
          'backgroundTransparency': double.infinity,
        }).backgroundTransparency,
        0.0,
      );
      expect(
        MusicLyricsStyle.fromMap({
          'fontFamily': 'serif',
          'alignment': 'right',
          'backgroundTransparency': 0.7,
        }),
        const MusicLyricsStyle(
          fontFamily: MusicLyricFontFamily.serif,
          alignment: MusicLyricAlignment.right,
          backgroundTransparency: 0.7,
        ),
      );
    });

    test('copyWith, equality and toString cover the new style fields', () {
      const base = MusicLyricsStyle();
      final styled = base.copyWith(
        fontFamily: MusicLyricFontFamily.mono,
        alignment: MusicLyricAlignment.left,
        backgroundTransparency: 0.6,
      );
      expect(styled.fontFamily, MusicLyricFontFamily.mono);
      expect(styled.alignment, MusicLyricAlignment.left);
      expect(styled.backgroundTransparency, 0.6);
      expect(styled.fontSize, base.fontSize);
      expect(styled.baseColor, base.baseColor);
      expect(styled.highlightColor, base.highlightColor);
      expect(styled.karaokeGradient, base.karaokeGradient);
      expect(styled == base, isFalse);
      expect(styled == base.copyWith(), isFalse);
      expect(
        styled,
        const MusicLyricsStyle(
          fontFamily: MusicLyricFontFamily.mono,
          alignment: MusicLyricAlignment.left,
          backgroundTransparency: 0.6,
        ),
      );
      expect(
        styled.hashCode,
        const MusicLyricsStyle(
          fontFamily: MusicLyricFontFamily.mono,
          alignment: MusicLyricAlignment.left,
          backgroundTransparency: 0.6,
        ).hashCode,
      );
      expect(
        styled == styled.copyWith(fontFamily: MusicLyricFontFamily.serif),
        isFalse,
      );
      expect(
        styled == styled.copyWith(alignment: MusicLyricAlignment.right),
        isFalse,
      );
      expect(styled == styled.copyWith(backgroundTransparency: 0.5), isFalse);
      final text = styled.toString();
      expect(text, contains('fontFamily: mono'));
      expect(text, contains('alignment: left'));
      expect(text, contains('backgroundTransparency: 0.6'));
      final resized = styled.copyWith(fontSize: MusicLyricFontSize.large);
      expect(resized.fontFamily, MusicLyricFontFamily.mono);
      expect(resized.alignment, MusicLyricAlignment.left);
      expect(resized.backgroundTransparency, 0.6);
      expect(resized.fontSize, MusicLyricFontSize.large);
    });

    test('toMap/fromMap round-trips every font size and color', () {
      for (final size in MusicLyricFontSize.values) {
        for (final base in MusicLyricColor.values) {
          for (final highlight in MusicLyricColor.values) {
            for (final gradient in [true, false]) {
              final style = MusicLyricsStyle(
                fontSize: size,
                baseColor: base,
                highlightColor: highlight,
                karaokeGradient: gradient,
              );
              expect(MusicLyricsStyle.fromMap(style.toMap()), style);
            }
          }
        }
      }
    });

    test('fromMap falls back to defaults for non-map input', () {
      for (final raw in <Object?>[null, 'large', 42, <Object?>[], true]) {
        expect(
          MusicLyricsStyle.fromMap(raw),
          const MusicLyricsStyle(),
          reason: '$raw',
        );
      }
    });

    test('fromMap tolerates invalid and missing fields', () {
      expect(
        MusicLyricsStyle.fromMap({
          'fontSize': 'huge',
          'baseColor': 42,
          'highlightColor': null,
          'karaokeGradient': 'yes',
        }),
        const MusicLyricsStyle(),
      );
      expect(
        MusicLyricsStyle.fromMap({
          'fontSize': 'large',
          'baseColor': 'pink',
          'highlightColor': true,
          'karaokeGradient': false,
        }),
        const MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.auto,
          karaokeGradient: false,
        ),
      );
      expect(
        MusicLyricsStyle.fromMap({'baseColor': 'purple'}),
        const MusicLyricsStyle(baseColor: MusicLyricColor.purple),
      );
    });

    test('copyWith replaces only the requested fields', () {
      const base = MusicLyricsStyle(
        fontSize: MusicLyricFontSize.small,
        baseColor: MusicLyricColor.red,
        highlightColor: MusicLyricColor.yellow,
        karaokeGradient: false,
      );
      expect(base.copyWith(), base);
      expect(
        base.copyWith(fontSize: MusicLyricFontSize.large),
        const MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
          baseColor: MusicLyricColor.red,
          highlightColor: MusicLyricColor.yellow,
          karaokeGradient: false,
        ),
      );
      expect(
        base.copyWith(baseColor: MusicLyricColor.cyan).baseColor,
        MusicLyricColor.cyan,
      );
      expect(
        base.copyWith(highlightColor: MusicLyricColor.green).highlightColor,
        MusicLyricColor.green,
      );
      expect(base.copyWith(karaokeGradient: true).karaokeGradient, isTrue);
    });

    test('equality, hashCode and toString reflect all fields', () {
      const a = MusicLyricsStyle(
        fontSize: MusicLyricFontSize.large,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        karaokeGradient: false,
      );
      const b = MusicLyricsStyle(
        fontSize: MusicLyricFontSize.large,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        karaokeGradient: false,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(fontSize: MusicLyricFontSize.small), isFalse);
      expect(a == a.copyWith(baseColor: MusicLyricColor.blue), isFalse);
      expect(a == a.copyWith(highlightColor: MusicLyricColor.blue), isFalse);
      expect(a == a.copyWith(karaokeGradient: true), isFalse);
      final text = a.toString();
      expect(text, contains('MusicLyricsStyle'));
      expect(text, contains('large'));
      expect(text, contains('pink'));
      expect(text, contains('cyan'));
      expect(text, contains('karaokeGradient: false'));
    });
  });

  group('MusicDesktopLyricsStyle', () {
    test('constants and defaults', () {
      expect(kMusicDesktopLyricsFontSizeMin, 12);
      expect(kMusicDesktopLyricsFontSizeMax, 40);
      expect(kMusicDesktopLyricsFontSizeDefault, 20);
      expect(kMusicDesktopLyricsLineCountMin, 1);
      expect(kMusicDesktopLyricsLineCountMax, 3);
      expect(kMusicDesktopLyricsLineCountDefault, 2);
      expect(kMusicDesktopLyricsStatusBarWidthFractionMin, 0.3);
      expect(kMusicDesktopLyricsStatusBarWidthFractionMax, 1.0);
      expect(kMusicDesktopLyricsStatusBarWidthFractionDefault, 0.6);
      expect(kMusicDesktopLyricsStatusBarHorizontalOffsetMin, -120.0);
      expect(kMusicDesktopLyricsStatusBarHorizontalOffsetMax, 120.0);
      expect(kMusicDesktopLyricsStatusBarHorizontalOffsetDefault, 0.0);
      expect(kMusicDesktopLyricsStatusBarVerticalOffsetMin, -12.0);
      expect(kMusicDesktopLyricsStatusBarVerticalOffsetMax, 12.0);
      expect(kMusicDesktopLyricsStatusBarVerticalOffsetDefault, 0.0);
      const style = MusicDesktopLyricsStyle();
      expect(style.fontSize, 20.0);
      expect(style.baseColor, MusicLyricColor.auto);
      expect(style.highlightColor, MusicLyricColor.auto);
      expect(style.gradientEndColor, MusicLyricColor.auto);
      expect(style.karaokeGradient, isTrue);
      expect(style.lineCount, 2);
      expect(style.position, MusicDesktopLyricsPosition.top);
      expect(style.statusBarWidthFraction, 0.6);
      expect(style.statusBarHorizontalOffset, 0.0);
      expect(style.statusBarVerticalOffset, 0.0);
      expect(style.toMap(), {
        'fontSize': 20.0,
        'baseColor': 'auto',
        'highlightColor': 'auto',
        'gradientEndColor': 'auto',
        'karaokeGradient': true,
        'lineCount': 2,
        'position': 'top',
        'statusBarWidthFraction': 0.6,
        'statusBarHorizontalOffset': 0.0,
        'statusBarVerticalOffset': 0.0,
      });
    });

    test(
      'normalize music desktop lyrics font size clamps, rounds and defaults',
      () {
        expect(normalizeMusicDesktopLyricsFontSize(20), 20.0);
        expect(normalizeMusicDesktopLyricsFontSize(12), 12.0);
        expect(normalizeMusicDesktopLyricsFontSize(40), 40.0);
        expect(normalizeMusicDesktopLyricsFontSize(17.4), 17.0);
        expect(normalizeMusicDesktopLyricsFontSize(17.6), 18.0);
        expect(normalizeMusicDesktopLyricsFontSize(8), 12.0);
        expect(normalizeMusicDesktopLyricsFontSize(-5), 12.0);
        expect(normalizeMusicDesktopLyricsFontSize(99), 40.0);
        expect(normalizeMusicDesktopLyricsFontSize(double.nan), 20.0);
        expect(normalizeMusicDesktopLyricsFontSize(double.infinity), 20.0);
        expect(
          normalizeMusicDesktopLyricsFontSize(double.negativeInfinity),
          20.0,
        );
      },
    );

    test(
      'normalize music desktop lyrics line count falls back to 2 when illegal',
      () {
        expect(normalizeMusicDesktopLyricsLineCount(1), 1);
        expect(normalizeMusicDesktopLyricsLineCount(2), 2);
        expect(normalizeMusicDesktopLyricsLineCount(3), 3);
        for (final bad in <int>[-5, 0, 4, 99]) {
          expect(normalizeMusicDesktopLyricsLineCount(bad), 2, reason: '$bad');
        }
      },
    );

    test('musicDesktopLyricsPositionFromName parses and defaults to top', () {
      expect(
        musicDesktopLyricsPositionFromName('top'),
        MusicDesktopLyricsPosition.top,
      );
      expect(
        musicDesktopLyricsPositionFromName('center'),
        MusicDesktopLyricsPosition.center,
      );
      expect(
        musicDesktopLyricsPositionFromName('bottom'),
        MusicDesktopLyricsPosition.bottom,
      );
      for (final raw in <Object?>[
        null,
        '',
        'TOP',
        'middle',
        'Top',
        42,
        true,
        <String, dynamic>{},
        <Object?>[],
      ]) {
        expect(
          musicDesktopLyricsPositionFromName(raw),
          MusicDesktopLyricsPosition.top,
          reason: '$raw',
        );
      }
    });

    test('copyWith replaces only requested fields and normalizes numbers', () {
      const base = MusicDesktopLyricsStyle(
        fontSize: 24,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        gradientEndColor: MusicLyricColor.orange,
        karaokeGradient: false,
        lineCount: 3,
        position: MusicDesktopLyricsPosition.bottom,
      );
      expect(base.copyWith(), base);
      expect(base.copyWith(fontSize: 30.2), base.copyWith(fontSize: 30));
      expect(base.copyWith(fontSize: 99).fontSize, 40.0);
      expect(base.copyWith(fontSize: 6).fontSize, 12.0);
      expect(base.copyWith(fontSize: double.nan).fontSize, 20.0);
      expect(base.copyWith(lineCount: 1).lineCount, 1);
      expect(base.copyWith(lineCount: 5).lineCount, 2);
      expect(
        base.copyWith(baseColor: MusicLyricColor.green).baseColor,
        MusicLyricColor.green,
      );
      expect(
        base.copyWith(highlightColor: MusicLyricColor.yellow).highlightColor,
        MusicLyricColor.yellow,
      );
      expect(
        base.copyWith(gradientEndColor: MusicLyricColor.red).gradientEndColor,
        MusicLyricColor.red,
      );
      expect(base.copyWith(karaokeGradient: true).karaokeGradient, isTrue);
      expect(
        base.copyWith(position: MusicDesktopLyricsPosition.center).position,
        MusicDesktopLyricsPosition.center,
      );
      final changed = base.copyWith(position: MusicDesktopLyricsPosition.top);
      expect(changed.fontSize, base.fontSize);
      expect(changed.baseColor, base.baseColor);
      expect(changed.highlightColor, base.highlightColor);
      expect(changed.gradientEndColor, base.gradientEndColor);
      expect(changed.karaokeGradient, base.karaokeGradient);
      expect(changed.lineCount, base.lineCount);
    });

    test('copyWith and normalized sanitize invalid constructor values', () {
      const invalid = MusicDesktopLyricsStyle(fontSize: 99, lineCount: 9);
      final copy = invalid.copyWith(baseColor: MusicLyricColor.green);
      expect(copy.fontSize, 40.0);
      expect(copy.lineCount, 2);
      expect(copy.baseColor, MusicLyricColor.green);
      final normalized = invalid.normalized();
      expect(normalized.fontSize, 40.0);
      expect(normalized.lineCount, 2);
      expect(
        const MusicDesktopLyricsStyle(fontSize: 3, lineCount: 0).normalized(),
        const MusicDesktopLyricsStyle(fontSize: 12, lineCount: 2),
      );
    });

    test('toMap normalizes invalid constructor values', () {
      expect(
        const MusicDesktopLyricsStyle(fontSize: 100).toMap()['fontSize'],
        40.0,
      );
      expect(
        const MusicDesktopLyricsStyle(fontSize: 2).toMap()['fontSize'],
        12.0,
      );
      expect(
        const MusicDesktopLyricsStyle(fontSize: double.nan).toMap()['fontSize'],
        20.0,
      );
      expect(
        const MusicDesktopLyricsStyle(lineCount: 9).toMap()['lineCount'],
        2,
      );
      expect(
        const MusicDesktopLyricsStyle(lineCount: 0).toMap()['lineCount'],
        2,
      );
    });

    test(
      'status bar layout normalizers clamp, round and fall back to defaults',
      () {
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.6), 0.6);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.3), 0.3);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(1.0), 1.0);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.57), 0.57);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.573), 0.57);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.576), 0.58);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(0.1), 0.3);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(2.0), 1.0);
        expect(normalizeMusicDesktopLyricsStatusBarWidthFraction(-0.5), 0.3);
        expect(
          normalizeMusicDesktopLyricsStatusBarWidthFraction(double.nan),
          0.6,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarWidthFraction(double.infinity),
          0.6,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarWidthFraction(
            double.negativeInfinity,
          ),
          0.6,
        );

        expect(normalizeMusicDesktopLyricsStatusBarHorizontalOffset(0.0), 0.0);
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(12.4),
          12.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(12.5),
          13.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(-12.5),
          -13.0,
        );
        expect(normalizeMusicDesktopLyricsStatusBarHorizontalOffset(0.4), 0.0);
        expect(normalizeMusicDesktopLyricsStatusBarHorizontalOffset(-0.4), 0.0);
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(999),
          120.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(-999),
          -120.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(double.nan),
          0.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarHorizontalOffset(double.infinity),
          0.0,
        );

        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(0.0), 0.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(5.4), 5.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(5.5), 6.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(-5.5), -6.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(0.4), 0.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(-0.4), 0.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(99), 12.0);
        expect(normalizeMusicDesktopLyricsStatusBarVerticalOffset(-99), -12.0);
        expect(
          normalizeMusicDesktopLyricsStatusBarVerticalOffset(double.nan),
          0.0,
        );
        expect(
          normalizeMusicDesktopLyricsStatusBarVerticalOffset(
            double.negativeInfinity,
          ),
          0.0,
        );
      },
    );

    test('status bar layout fields round-trip and normalize', () {
      const style = MusicDesktopLyricsStyle(
        fontSize: 26,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        gradientEndColor: MusicLyricColor.yellow,
        karaokeGradient: false,
        lineCount: 3,
        position: MusicDesktopLyricsPosition.bottom,
        statusBarWidthFraction: 0.75,
        statusBarHorizontalOffset: -36.0,
        statusBarVerticalOffset: 6.0,
      );
      expect(style.toMap()['statusBarWidthFraction'], 0.75);
      expect(style.toMap()['statusBarHorizontalOffset'], -36.0);
      expect(style.toMap()['statusBarVerticalOffset'], 6.0);
      expect(MusicDesktopLyricsStyle.fromMap(style.toMap()), style);

      // 非法构造值经 normalized/toMap/copyWith 规范化。
      const raw = MusicDesktopLyricsStyle(
        statusBarWidthFraction: 0.573,
        statusBarHorizontalOffset: 20.4,
        statusBarVerticalOffset: -3.6,
      );
      final normalized = raw.normalized();
      expect(normalized.statusBarWidthFraction, 0.57);
      expect(normalized.statusBarHorizontalOffset, 20.0);
      expect(normalized.statusBarVerticalOffset, -4.0);
      expect(raw.toMap()['statusBarWidthFraction'], 0.57);
      expect(raw.toMap()['statusBarHorizontalOffset'], 20.0);
      expect(raw.toMap()['statusBarVerticalOffset'], -4.0);
      expect(raw.copyWith(fontSize: 24).statusBarWidthFraction, 0.57);
      expect(raw.copyWith(fontSize: 24).statusBarHorizontalOffset, 20.0);
      expect(raw.copyWith(fontSize: 24).statusBarVerticalOffset, -4.0);

      const clamped = MusicDesktopLyricsStyle(
        statusBarWidthFraction: 5.0,
        statusBarHorizontalOffset: -999.0,
        statusBarVerticalOffset: 999.0,
      );
      expect(clamped.normalized().statusBarWidthFraction, 1.0);
      expect(clamped.normalized().statusBarHorizontalOffset, -120.0);
      expect(clamped.normalized().statusBarVerticalOffset, 12.0);
      expect(clamped.toMap()['statusBarWidthFraction'], 1.0);
      expect(clamped.toMap()['statusBarHorizontalOffset'], -120.0);
      expect(clamped.toMap()['statusBarVerticalOffset'], 12.0);

      expect(
        raw.copyWith(statusBarWidthFraction: 0.1).statusBarWidthFraction,
        0.3,
      );
      expect(
        raw
            .copyWith(statusBarHorizontalOffset: 999.0)
            .statusBarHorizontalOffset,
        120.0,
      );
      expect(
        raw.copyWith(statusBarVerticalOffset: -999.0).statusBarVerticalOffset,
        -12.0,
      );
      expect(
        raw.copyWith(statusBarWidthFraction: double.nan).statusBarWidthFraction,
        0.6,
      );
      expect(
        raw
            .copyWith(statusBarHorizontalOffset: double.infinity)
            .statusBarHorizontalOffset,
        0.0,
      );
      expect(
        raw
            .copyWith(statusBarVerticalOffset: double.nan)
            .statusBarVerticalOffset,
        0.0,
      );
      expect(
        raw.copyWith(statusBarWidthFraction: 0.8).statusBarWidthFraction,
        0.8,
      );
      expect(
        raw.copyWith(statusBarHorizontalOffset: 24).statusBarHorizontalOffset,
        24.0,
      );
      expect(
        raw.copyWith(statusBarVerticalOffset: -8).statusBarVerticalOffset,
        -8.0,
      );
    });

    test('fromMap defaults missing or invalid status bar layout fields', () {
      // 旧记录缺新键 → 默认。
      final legacy = MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
        'fontSize': 24,
        'baseColor': 'pink',
        'highlightColor': 'cyan',
        'gradientEndColor': 'yellow',
        'karaokeGradient': false,
        'lineCount': 3,
        'position': 'bottom',
      });
      expect(
        legacy,
        const MusicDesktopLyricsStyle(
          fontSize: 24,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.yellow,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        ),
      );
      expect(legacy.statusBarWidthFraction, 0.6);
      expect(legacy.statusBarHorizontalOffset, 0.0);
      expect(legacy.statusBarVerticalOffset, 0.0);

      // 非法类型/非有限值 → 各自回退默认。
      final invalid = MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
        'statusBarWidthFraction': 'wide',
        'statusBarHorizontalOffset': double.nan,
        'statusBarVerticalOffset': double.infinity,
      });
      expect(
        invalid,
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.6,
          statusBarHorizontalOffset: 0.0,
          statusBarVerticalOffset: 0.0,
        ),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
          'statusBarWidthFraction': true,
          'statusBarHorizontalOffset': <Object?>[],
          'statusBarVerticalOffset': null,
        }),
        const MusicDesktopLyricsStyle(),
      );

      // 合法值解析后规范化（clamp + 取整/2 位小数）。
      expect(
        MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
          'statusBarWidthFraction': 0.573,
          'statusBarHorizontalOffset': 20.4,
          'statusBarVerticalOffset': -3.6,
        }),
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.57,
          statusBarHorizontalOffset: 20.0,
          statusBarVerticalOffset: -4.0,
        ),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
          'statusBarWidthFraction': 5,
          'statusBarHorizontalOffset': -999,
          'statusBarVerticalOffset': 999,
        }),
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 1.0,
          statusBarHorizontalOffset: -120.0,
          statusBarVerticalOffset: 12.0,
        ),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap(<String, dynamic>{
          'statusBarWidthFraction': 0.1,
          'statusBarHorizontalOffset': 12.5,
          'statusBarVerticalOffset': -5.5,
        }),
        const MusicDesktopLyricsStyle(
          statusBarWidthFraction: 0.3,
          statusBarHorizontalOffset: 13.0,
          statusBarVerticalOffset: -6.0,
        ),
      );
    });

    test('toMap/fromMap round-trips every field', () {
      for (final position in MusicDesktopLyricsPosition.values) {
        for (final lineCount in <int>[1, 2, 3]) {
          for (final gradient in <bool>[true, false]) {
            final style = MusicDesktopLyricsStyle(
              fontSize: 12.0 + lineCount * 4,
              baseColor: MusicLyricColor.pink,
              highlightColor: MusicLyricColor.cyan,
              gradientEndColor: MusicLyricColor.yellow,
              karaokeGradient: gradient,
              lineCount: lineCount,
              position: position,
              statusBarWidthFraction: lineCount == 1
                  ? 0.3
                  : lineCount == 2
                  ? 0.55
                  : 0.75,
              statusBarHorizontalOffset: lineCount * 10.0,
              statusBarVerticalOffset: lineCount * 2.0,
            );
            expect(MusicDesktopLyricsStyle.fromMap(style.toMap()), style);
          }
        }
      }
      for (final base in MusicLyricColor.values) {
        for (final highlight in MusicLyricColor.values) {
          for (final end in MusicLyricColor.values) {
            final style = MusicDesktopLyricsStyle(
              baseColor: base,
              highlightColor: highlight,
              gradientEndColor: end,
            );
            expect(MusicDesktopLyricsStyle.fromMap(style.toMap()), style);
          }
        }
      }
    });

    test('fromMap falls back to defaults for non-map input', () {
      for (final raw in <Object?>[null, 'top', 42, <Object?>[], true]) {
        expect(
          MusicDesktopLyricsStyle.fromMap(raw),
          const MusicDesktopLyricsStyle(),
          reason: '$raw',
        );
      }
    });

    test('fromMap tolerates invalid and missing fields', () {
      expect(
        MusicDesktopLyricsStyle.fromMap({
          'fontSize': 'huge',
          'baseColor': 42,
          'highlightColor': null,
          'gradientEndColor': true,
          'karaokeGradient': 'yes',
          'lineCount': 'two',
          'position': 'middle',
        }),
        const MusicDesktopLyricsStyle(),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({
          'fontSize': '30',
          'lineCount': double.nan,
          'position': 7,
        }),
        const MusicDesktopLyricsStyle(),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({
          'fontSize': 33.6,
          'baseColor': 'pink',
          'highlightColor': 'cyan',
          'gradientEndColor': 'purple',
          'karaokeGradient': false,
          'lineCount': 3,
          'position': 'bottom',
        }),
        const MusicDesktopLyricsStyle(
          fontSize: 34,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.purple,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        ),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({'fontSize': 99, 'lineCount': 0}),
        const MusicDesktopLyricsStyle(fontSize: 40, lineCount: 2),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({'fontSize': 5, 'lineCount': 7}),
        const MusicDesktopLyricsStyle(fontSize: 12, lineCount: 2),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({'fontSize': double.infinity}),
        const MusicDesktopLyricsStyle(),
      );
      expect(
        MusicDesktopLyricsStyle.fromMap({'gradientEndColor': 'yellow'}),
        const MusicDesktopLyricsStyle(gradientEndColor: MusicLyricColor.yellow),
      );
    });

    test('equality, hashCode and toString reflect all fields', () {
      const a = MusicDesktopLyricsStyle(
        fontSize: 26,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        gradientEndColor: MusicLyricColor.yellow,
        karaokeGradient: false,
        lineCount: 3,
        position: MusicDesktopLyricsPosition.bottom,
        statusBarWidthFraction: 0.75,
        statusBarHorizontalOffset: 12.0,
        statusBarVerticalOffset: -4.0,
      );
      const b = MusicDesktopLyricsStyle(
        fontSize: 26,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        gradientEndColor: MusicLyricColor.yellow,
        karaokeGradient: false,
        lineCount: 3,
        position: MusicDesktopLyricsPosition.bottom,
        statusBarWidthFraction: 0.75,
        statusBarHorizontalOffset: 12.0,
        statusBarVerticalOffset: -4.0,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(fontSize: 27), isFalse);
      expect(a == a.copyWith(baseColor: MusicLyricColor.red), isFalse);
      expect(a == a.copyWith(highlightColor: MusicLyricColor.red), isFalse);
      expect(a == a.copyWith(gradientEndColor: MusicLyricColor.red), isFalse);
      expect(a == a.copyWith(karaokeGradient: true), isFalse);
      expect(a == a.copyWith(lineCount: 2), isFalse);
      expect(
        a == a.copyWith(position: MusicDesktopLyricsPosition.top),
        isFalse,
      );
      expect(a == a.copyWith(statusBarWidthFraction: 0.6), isFalse);
      expect(a == a.copyWith(statusBarHorizontalOffset: 0.0), isFalse);
      expect(a == a.copyWith(statusBarVerticalOffset: 0.0), isFalse);
      final text = a.toString();
      expect(text, contains('MusicDesktopLyricsStyle'));
      expect(text, contains('fontSize: 26.0'));
      expect(text, contains('pink'));
      expect(text, contains('cyan'));
      expect(text, contains('yellow'));
      expect(text, contains('karaokeGradient: false'));
      expect(text, contains('lineCount: 3'));
      expect(text, contains('position: bottom'));
      expect(text, contains('statusBarWidthFraction: 0.75'));
      expect(text, contains('statusBarHorizontalOffset: 12.0'));
      expect(text, contains('statusBarVerticalOffset: -4.0'));
    });
  });

  test(
    'musicPlaybackStyleFromName parses known names and defaults invalid',
    () {
      expect(
        musicPlaybackStyleFromName('immersive'),
        MusicPlaybackStyle.immersive,
      );
      expect(musicPlaybackStyleFromName('classic'), MusicPlaybackStyle.classic);
      expect(musicPlaybackStyleFromName('minimal'), MusicPlaybackStyle.minimal);
      for (final raw in <Object?>[null, 42, 'bogus', <String, String>{}]) {
        expect(musicPlaybackStyleFromName(raw), MusicPlaybackStyle.immersive);
      }
    },
  );

  group('MusicBackground', () {
    test('defaults, preset constants and toMap', () {
      const background = MusicBackground();
      expect(MusicBackground.defaultPresetId, 'aurora');
      expect(MusicBackground.presetIds, [
        'aurora',
        'dusk',
        'ocean',
        'forest',
        'sunset',
        'midnight',
        'sakura',
        'mist',
      ]);
      expect(background.kind, MusicBackgroundKind.preset);
      expect(background.presetId, 'aurora');
      expect(background.customPath, '');
      expect(background.toMap(), {
        'kind': 'preset',
        'presetId': 'aurora',
        'customPath': '',
      });
    });

    test('every preset id has a real bundled JPEG asset', () {
      for (final id in MusicBackground.presetIds) {
        final file = File('assets/music/backgrounds/$id.jpg');
        expect(file.existsSync(), isTrue, reason: id);
        final bytes = file.readAsBytesSync();
        expect(bytes.length, greaterThan(1000), reason: id);
        expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF], reason: id);
      }
    });

    test('toMap/fromMap round-trips preset, cover and custom', () {
      const samples = <MusicBackground>[
        MusicBackground(),
        MusicBackground(kind: MusicBackgroundKind.preset, presetId: 'dusk'),
        MusicBackground(kind: MusicBackgroundKind.preset, presetId: 'ocean'),
        MusicBackground(kind: MusicBackgroundKind.cover),
        MusicBackground(kind: MusicBackgroundKind.cover, presetId: 'ocean'),
        MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/data/backgrounds/bg_1.png',
        ),
        MusicBackground(
          kind: MusicBackgroundKind.custom,
          presetId: 'dusk',
          customPath: r'C:\pics\my bg.webp',
        ),
      ];
      for (final background in samples) {
        expect(MusicBackground.fromMap(background.toMap()), background);
      }
    });

    test('fromMap falls back to preset aurora for non-map or bad kind', () {
      for (final raw in <Object?>[
        null,
        'preset',
        42,
        <Object?>[],
        true,
        <String, dynamic>{},
        {'kind': 'bogus'},
        {'kind': 3},
        {'kind': null, 'presetId': 'dusk'},
      ]) {
        expect(
          MusicBackground.fromMap(raw),
          const MusicBackground(),
          reason: '$raw',
        );
      }
    });

    test('fromMap rejects unknown preset ids and falls back to aurora', () {
      expect(
        MusicBackground.fromMap({'kind': 'preset', 'presetId': 'neon'}),
        const MusicBackground(),
      );
      expect(
        MusicBackground.fromMap({'kind': 'preset', 'presetId': 42}),
        const MusicBackground(),
      );
      for (final id in MusicBackground.presetIds) {
        expect(
          MusicBackground.fromMap({'kind': 'preset', 'presetId': id}),
          MusicBackground(presetId: id),
        );
      }
    });

    test('fromMap custom with empty or invalid path falls back to preset', () {
      for (final raw in <Object?>[
        {'kind': 'custom'},
        {'kind': 'custom', 'customPath': ''},
        {'kind': 'custom', 'customPath': '   '},
        {'kind': 'custom', 'customPath': 42},
        {'kind': 'custom', 'customPath': <String>[]},
      ]) {
        expect(
          MusicBackground.fromMap(raw),
          const MusicBackground(),
          reason: '$raw',
        );
      }
      expect(
        MusicBackground.fromMap({
          'kind': 'custom',
          'presetId': 'dusk',
          'customPath': '/a/b.png',
        }),
        const MusicBackground(
          kind: MusicBackgroundKind.custom,
          presetId: 'dusk',
          customPath: '/a/b.png',
        ),
      );
      expect(
        MusicBackground.fromMap({
          'kind': 'custom',
          'presetId': 'bogus',
          'customPath': '/a/b.png',
        }),
        const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/a/b.png',
        ),
      );
    });

    test(
      'fromMap cover stays cover, ignores customPath, keeps valid preset',
      () {
        expect(
          MusicBackground.fromMap({
            'kind': 'cover',
            'presetId': 'bogus',
            'customPath': '/stale/path.png',
          }),
          const MusicBackground(kind: MusicBackgroundKind.cover),
        );
        expect(
          MusicBackground.fromMap({
            'kind': 'cover',
            'presetId': 'dusk',
            'customPath': '/stale/path.png',
          }),
          const MusicBackground(
            kind: MusicBackgroundKind.cover,
            presetId: 'dusk',
          ),
        );
      },
    );

    test('copyWith replaces only the requested fields', () {
      const base = MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'dusk',
        customPath: '/old.png',
      );
      expect(base.copyWith(), base);
      expect(
        base.copyWith(kind: MusicBackgroundKind.custom),
        const MusicBackground(
          kind: MusicBackgroundKind.custom,
          presetId: 'dusk',
          customPath: '/old.png',
        ),
      );
      expect(base.copyWith(presetId: 'ocean').presetId, 'ocean');
      expect(base.copyWith(customPath: '/new.png').customPath, '/new.png');
      expect(base.copyWith(customPath: '').customPath, '');
    });

    test('equality, hashCode and toString reflect all fields', () {
      const a = MusicBackground(
        kind: MusicBackgroundKind.custom,
        presetId: 'ocean',
        customPath: '/bg.png',
      );
      const b = MusicBackground(
        kind: MusicBackgroundKind.custom,
        presetId: 'ocean',
        customPath: '/bg.png',
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == a.copyWith(kind: MusicBackgroundKind.cover), isFalse);
      expect(a == a.copyWith(presetId: 'dusk'), isFalse);
      expect(a == a.copyWith(customPath: '/other.png'), isFalse);
      final text = a.toString();
      expect(text, contains('MusicBackground'));
      expect(text, contains('custom'));
      expect(text, contains('ocean'));
      expect(text, contains('/bg.png'));
    });
  });

  group('karaokeLineProgress', () {
    test('returns 0 when lineStart is negative', () {
      expect(
        karaokeLineProgress(
          position: const Duration(seconds: 2),
          lineStart: const Duration(milliseconds: -1),
          lineEnd: const Duration(seconds: 4),
        ),
        0,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(seconds: 2),
          lineStart: const Duration(microseconds: -1),
        ),
        0,
      );
    });

    test('returns 0 when position is at or before lineStart', () {
      const start = Duration(seconds: 3);
      expect(
        karaokeLineProgress(
          position: start,
          lineStart: start,
          lineEnd: const Duration(seconds: 5),
        ),
        0,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(seconds: 2),
          lineStart: start,
          lineEnd: const Duration(seconds: 5),
        ),
        0,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(seconds: -1),
          lineStart: Duration.zero,
          lineEnd: const Duration(seconds: 2),
        ),
        0,
      );
    });

    test('prefers lineEnd over trackDuration and computes the ratio', () {
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 2000),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 3000),
          trackDuration: const Duration(seconds: 60),
        ),
        0.5,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 2500),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 3000),
          trackDuration: const Duration(seconds: 2),
        ),
        0.75,
      );
    });

    test('falls back to trackDuration only when it is after lineStart', () {
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 3000),
          lineStart: const Duration(milliseconds: 1000),
          trackDuration: const Duration(milliseconds: 5000),
        ),
        0.5,
      );
      // trackDuration <= lineStart 时忽略，改走启发式：10000 + 1200 = 11200。
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 10600),
          lineStart: const Duration(milliseconds: 10000),
          trackDuration: const Duration(milliseconds: 5000),
          charCount: 3,
        ),
        0.5,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 10600),
          lineStart: const Duration(milliseconds: 10000),
          trackDuration: const Duration(milliseconds: 10000),
          charCount: 3,
        ),
        0.5,
      );
    });

    test('heuristic duration uses max(1200ms, chars * 220ms)', () {
      // 默认 charCount = 8 → 1760ms；中点 880ms。
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 880),
          lineStart: Duration.zero,
        ),
        0.5,
      );
      // 3 * 220 = 660 < 1200 → 1200ms；中点 600ms。
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 600),
          lineStart: Duration.zero,
          charCount: 3,
        ),
        0.5,
      );
      // 10 * 220 = 2200ms；中点 1100ms。
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 1100),
          lineStart: Duration.zero,
          charCount: 10,
        ),
        0.5,
      );
      // 0 或负数仍保底 1200ms。
      for (final chars in [0, -5]) {
        expect(
          karaokeLineProgress(
            position: const Duration(milliseconds: 600),
            lineStart: Duration.zero,
            charCount: chars,
          ),
          0.5,
        );
      }
    });

    test('returns 1 at or after the end, including degenerate spans', () {
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 3000),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 3000),
        ),
        1,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(seconds: 10),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 3000),
        ),
        1,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 1500),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 1000),
        ),
        1,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 1500),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 500),
        ),
        1,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 5000),
          lineStart: Duration.zero,
          charCount: 5,
        ),
        1,
      );
    });

    test('uses integer millisecond arithmetic and truncates sub-ms parts', () {
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 2000),
          lineStart: const Duration(milliseconds: 1000, microseconds: 999),
          lineEnd: const Duration(milliseconds: 3000),
        ),
        0.5,
      );
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 1),
          lineStart: Duration.zero,
          lineEnd: const Duration(milliseconds: 3),
        ),
        1 / 3,
      );
      // 2001.5ms 截断为 2001ms：(2001 - 1000) / 2000 = 0.5005。
      expect(
        karaokeLineProgress(
          position: const Duration(milliseconds: 2001, microseconds: 500),
          lineStart: const Duration(milliseconds: 1000),
          lineEnd: const Duration(milliseconds: 3000),
        ),
        1001 / 2000,
      );
    });

    test('stays within 0..1 and is monotonic across a position sweep', () {
      const start = Duration(milliseconds: 1500);
      const end = Duration(milliseconds: 3500);
      var previous = 0.0;
      for (var ms = 0; ms <= 5000; ms += 125) {
        final progress = karaokeLineProgress(
          position: Duration(milliseconds: ms),
          lineStart: start,
          lineEnd: end,
        );
        expect(progress, inInclusiveRange(0.0, 1.0));
        expect(progress, greaterThanOrEqualTo(previous));
        previous = progress;
      }
      for (final charCount in [null, -3, 0, 1, 100]) {
        for (var ms = 0; ms <= 30000; ms += 500) {
          final progress = karaokeLineProgress(
            position: Duration(milliseconds: ms),
            lineStart: const Duration(milliseconds: 200),
            charCount: charCount,
          );
          expect(progress, inInclusiveRange(0.0, 1.0));
        }
      }
    });
  });

  group('karaokeLineEnd 与 karaokeRangeProgress', () {
    test('karaokeLineEnd 优先取晚于 lineStart 的 lineEnd', () {
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 1),
          lineEnd: const Duration(seconds: 3),
          trackDuration: const Duration(seconds: 10),
          charCount: 100,
        ),
        const Duration(seconds: 3),
      );
      expect(
        karaokeLineEnd(
          lineStart: Duration.zero,
          lineEnd: const Duration(seconds: 5),
        ),
        const Duration(seconds: 5),
      );
    });

    test('karaokeLineEnd 在 lineEnd 为空或不晚于 lineStart 时回退 trackDuration', () {
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 1),
          trackDuration: const Duration(seconds: 10),
        ),
        const Duration(seconds: 10),
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 1),
          lineEnd: const Duration(seconds: 1),
          trackDuration: const Duration(seconds: 10),
        ),
        const Duration(seconds: 10),
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 1),
          lineEnd: const Duration(milliseconds: 500),
          trackDuration: const Duration(seconds: 10),
        ),
        const Duration(seconds: 10),
      );
    });

    test('karaokeLineEnd 在 trackDuration 为空或不晚于 lineStart 时按字符数回退', () {
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 2), charCount: 5),
        const Duration(milliseconds: 3200),
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 2),
          trackDuration: const Duration(seconds: 2),
          charCount: 8,
        ),
        const Duration(milliseconds: 3760),
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: 2),
          lineEnd: Duration.zero,
          trackDuration: const Duration(seconds: 1),
          charCount: 10,
        ),
        const Duration(milliseconds: 4200),
      );
    });

    test('karaokeLineEnd 默认 charCount=8 且最小回退时长为 1200ms', () {
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 1)),
        const Duration(milliseconds: 2760),
      );
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 1), charCount: 0),
        const Duration(milliseconds: 2200),
      );
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 1), charCount: -5),
        const Duration(milliseconds: 2200),
      );
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 1), charCount: 5),
        const Duration(milliseconds: 2200),
      );
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: 1), charCount: 6),
        const Duration(milliseconds: 2320),
      );
    });

    test('karaokeLineEnd 负 lineStart 仍按同一优先级计算', () {
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: -5),
          lineEnd: const Duration(seconds: -2),
          trackDuration: const Duration(seconds: 1),
        ),
        const Duration(seconds: -2),
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: -5),
          lineEnd: const Duration(seconds: -6),
          trackDuration: Duration.zero,
        ),
        Duration.zero,
      );
      expect(
        karaokeLineEnd(
          lineStart: const Duration(seconds: -5),
          lineEnd: const Duration(seconds: -6),
          charCount: 10,
        ),
        const Duration(milliseconds: -2800),
      );
      expect(
        karaokeLineEnd(lineStart: const Duration(seconds: -5)),
        const Duration(milliseconds: -3240),
      );
    });

    test('karaokeRangeProgress 在区间内线性插值', () {
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1500),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        0.25,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 2000),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        0.5,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 2500),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        0.75,
      );
    });

    test('karaokeRangeProgress 按微秒而非截断毫秒计算', () {
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1000, microseconds: 500),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 2000),
        ),
        0.0005,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1000, microseconds: 500),
          const Duration(milliseconds: 1000, microseconds: 250),
          const Duration(milliseconds: 1000, microseconds: 750),
        ),
        0.5,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1),
          Duration.zero,
          const Duration(milliseconds: 3),
        ),
        1 / 3,
      );
    });

    test('karaokeRangeProgress 在 position <= start 时返回 0', () {
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 500),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        0.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        0.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: -500),
          Duration.zero,
          const Duration(seconds: 1),
        ),
        0.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: -1000),
          const Duration(milliseconds: -1000),
          const Duration(seconds: 1),
        ),
        0.0,
      );
    });

    test('karaokeRangeProgress 在 position >= end 时返回 1', () {
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 3000),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        1.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(seconds: 5),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 3000),
        ),
        1.0,
      );
    });

    test('karaokeRangeProgress 处理 end <= start 的退化区间', () {
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 999),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 1000),
        ),
        0.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 1000),
        ),
        1.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1500),
          const Duration(milliseconds: 1000),
          const Duration(milliseconds: 1000),
        ),
        1.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1999),
          const Duration(milliseconds: 2000),
          const Duration(milliseconds: 1000),
        ),
        0.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 2000),
          const Duration(milliseconds: 2000),
          const Duration(milliseconds: 1000),
        ),
        1.0,
      );
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 2500),
          const Duration(milliseconds: 2000),
          const Duration(milliseconds: 1000),
        ),
        1.0,
      );
    });

    test('karaokeRangeProgress 始终 clamp 在 0..1 且随位置单调不减', () {
      const start = Duration(milliseconds: 1500);
      const end = Duration(milliseconds: 3500);
      var previous = 0.0;
      for (var ms = 0; ms <= 5000; ms += 125) {
        final progress = karaokeRangeProgress(
          Duration(milliseconds: ms),
          start,
          end,
        );
        expect(progress, inInclusiveRange(0.0, 1.0));
        expect(progress, greaterThanOrEqualTo(previous));
        previous = progress;
      }
      expect(karaokeRangeProgress(start, start, end), 0.0);
      expect(karaokeRangeProgress(end, start, end), 1.0);
    });

    test('karaokeLineEnd 与 karaokeRangeProgress 组合计算末词进度', () {
      const lineStart = Duration(milliseconds: 1000);
      final end = karaokeLineEnd(lineStart: lineStart);
      expect(end, const Duration(milliseconds: 2760));
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 1880),
          lineStart,
          end,
        ),
        0.5,
      );

      final explicitEnd = karaokeLineEnd(
        lineStart: lineStart,
        lineEnd: const Duration(milliseconds: 3000),
        trackDuration: const Duration(seconds: 10),
      );
      expect(explicitEnd, const Duration(milliseconds: 3000));
      expect(
        karaokeRangeProgress(
          const Duration(milliseconds: 2250),
          const Duration(milliseconds: 1500),
          explicitEnd,
        ),
        0.5,
      );
    });
  });

  group('MusicAppearanceStore (fake library)', () {
    test('starts with default or injected values before load', () {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      expect(store.library, same(fake));
      expect(store.loaded, isFalse);
      expect(store.lyricsStyle.value, const MusicLyricsStyle());
      expect(store.background.value, const MusicBackground());
      expect(store.playbackStyle.value, MusicPlaybackStyle.immersive);
      expect(store.spectrumStyle.value, const MusicSpectrumStyle());
      expect(store.desktopLyricsStyle.value, const MusicDesktopLyricsStyle());
      expect(store.vinylDisc.value, isFalse);
      expect(fake.styleReads, 0);
      expect(fake.backgroundReads, 0);
      expect(fake.playbackReads, 0);
      expect(fake.spectrumReads, 0);
      expect(fake.desktopStyleReads, 0);
      expect(fake.vinylDiscReads, 0);

      const style = MusicLyricsStyle(fontSize: MusicLyricFontSize.small);
      const background = MusicBackground(presetId: 'dusk');
      const spectrum = MusicSpectrumStyle(
        form: SpectrumForm.flowWave,
        colorMode: SpectrumColorMode.cover,
      );
      const desktop = MusicDesktopLyricsStyle(
        fontSize: 28,
        baseColor: MusicLyricColor.pink,
        position: MusicDesktopLyricsPosition.bottom,
      );
      final custom = MusicAppearanceStore(
        library: fake,
        initialStyle: style,
        initialBackground: background,
        initialPlaybackStyle: MusicPlaybackStyle.classic,
        initialSpectrumStyle: spectrum,
        initialDesktopLyricsStyle: desktop,
        initialVinylDisc: true,
      );
      addTearDown(custom.dispose);
      expect(custom.lyricsStyle.value, style);
      expect(custom.background.value, background);
      expect(custom.playbackStyle.value, MusicPlaybackStyle.classic);
      expect(custom.spectrumStyle.value, spectrum);
      expect(custom.desktopLyricsStyle.value, desktop);
      expect(custom.vinylDisc.value, isTrue);
      expect(custom.loaded, isFalse);
    });

    test(
      'load reads saved configs, notifies listeners and marks loaded',
      () async {
        final fake = _FakeLibrary()
          ..styleConfig = const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.large,
            baseColor: MusicLyricColor.cyan,
          ).toMap()
          ..backgroundConfig = const MusicBackground(
            kind: MusicBackgroundKind.cover,
          ).toMap()
          ..playbackConfig = const <String, dynamic>{'style': 'minimal'};
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var styleNotices = 0;
        var backgroundNotices = 0;
        var playbackNotices = 0;
        store.lyricsStyle.addListener(() => styleNotices++);
        store.background.addListener(() => backgroundNotices++);
        store.playbackStyle.addListener(() => playbackNotices++);

        await store.load();

        expect(store.loaded, isTrue);
        expect(fake.styleReads, 1);
        expect(fake.backgroundReads, 1);
        expect(fake.playbackReads, 1);
        expect(store.playbackStyle.value, MusicPlaybackStyle.minimal);
        expect(playbackNotices, 1);
        expect(
          store.lyricsStyle.value,
          const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.large,
            baseColor: MusicLyricColor.cyan,
          ),
        );
        expect(
          store.background.value,
          const MusicBackground(kind: MusicBackgroundKind.cover),
        );
        expect(styleNotices, 1);
        expect(backgroundNotices, 1);
      },
    );

    test('load keeps initial values when stored records are missing', () async {
      final fake = _FakeLibrary();
      const style = MusicLyricsStyle(baseColor: MusicLyricColor.pink);
      const background = MusicBackground(presetId: 'dusk');
      final store = MusicAppearanceStore(
        library: fake,
        initialStyle: style,
        initialBackground: background,
      );
      addTearDown(store.dispose);

      await store.load();

      expect(store.loaded, isTrue);
      expect(store.lyricsStyle.value, style);
      expect(store.background.value, background);
    });

    test(
      'load is idempotent and does not re-read after the first call',
      () async {
        final fake = _FakeLibrary()
          ..styleConfig = const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.small,
          ).toMap();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        await store.load();
        expect(fake.styleReads, 1);
        expect(fake.backgroundReads, 1);

        // 之后的修改不会被二次 load 覆盖，也不再触发读取。
        const updated = MusicLyricsStyle(fontSize: MusicLyricFontSize.large);
        store.lyricsStyle.value = updated;
        fake.styleConfig = const MusicLyricsStyle().toMap();
        await store.load();
        expect(fake.styleReads, 1);
        expect(store.lyricsStyle.value, updated);
      },
    );

    test(
      'load retries after the library becomes ready with saved configs',
      () async {
        final fake = _FakeLibrary()..ready = false;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(fake.styleReads, 1);
        expect(fake.backgroundReads, 1);
        expect(store.lyricsStyle.value, const MusicLyricsStyle());
        expect(store.background.value, const MusicBackground());

        fake
          ..styleConfig = const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.large,
          ).toMap()
          ..backgroundConfig = const MusicBackground(presetId: 'ocean').toMap()
          ..ready = true;
        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.lyricsStyle.value,
          const MusicLyricsStyle(fontSize: MusicLyricFontSize.large),
        );
        expect(
          store.background.value,
          const MusicBackground(presetId: 'ocean'),
        );
        expect(fake.styleReads, 2);
        expect(fake.backgroundReads, 2);
      },
    );

    test(
      'load treats isReady errors as not ready and stays retryable',
      () async {
        final fake = _FakeLibrary()..throwOnIsReady = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);

        fake
          ..throwOnIsReady = false
          ..styleConfig = const MusicLyricsStyle(
            baseColor: MusicLyricColor.pink,
          ).toMap();
        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.lyricsStyle.value,
          const MusicLyricsStyle(baseColor: MusicLyricColor.pink),
        );
      },
    );

    test(
      'load swallows style read errors and still loads background',
      () async {
        final fake = _FakeLibrary()
          ..throwStyleRead = true
          ..backgroundConfig = const MusicBackground(
            kind: MusicBackgroundKind.cover,
          ).toMap();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(store.lyricsStyle.value, const MusicLyricsStyle());
        expect(
          store.background.value,
          const MusicBackground(kind: MusicBackgroundKind.cover),
        );
      },
    );

    test(
      'load swallows background read errors and still loads style',
      () async {
        final fake = _FakeLibrary()
          ..throwBackgroundRead = true
          ..styleConfig = const MusicLyricsStyle(
            highlightColor: MusicLyricColor.yellow,
          ).toMap();
        final store = MusicAppearanceStore(
          library: fake,
          initialBackground: const MusicBackground(presetId: 'ocean'),
        );
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.lyricsStyle.value,
          const MusicLyricsStyle(highlightColor: MusicLyricColor.yellow),
        );
        expect(
          store.background.value,
          const MusicBackground(presetId: 'ocean'),
        );
      },
    );

    test(
      'setLyricsStyle updates notifier before persistence finishes',
      () async {
        final fake = _FakeLibrary()..styleSaveGate = Completer<void>();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.lyricsStyle.addListener(() => notices++);
        const next = MusicLyricsStyle(
          fontSize: MusicLyricFontSize.large,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.yellow,
          karaokeGradient: false,
        );

        final future = store.setLyricsStyle(next);

        expect(store.lyricsStyle.value, next);
        expect(notices, 1);
        expect(fake.styleSaves, 1);
        expect(fake.styleConfig, isNull);

        fake.styleSaveGate!.complete();
        await future;
        expect(fake.styleConfig, next.toMap());
        expect(store.lyricsStyle.value, next);
      },
    );

    test('setLyricsStyle swallows persistence failures', () async {
      final fake = _FakeLibrary()..throwStyleSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      const next = MusicLyricsStyle(baseColor: MusicLyricColor.green);

      await expectLater(store.setLyricsStyle(next), completes);

      expect(fake.styleSaves, 1);
      expect(fake.styleConfig, isNull);
      expect(store.lyricsStyle.value, next);
    });

    test(
      'setBackground updates notifier before persistence finishes',
      () async {
        final fake = _FakeLibrary()..backgroundSaveGate = Completer<void>();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.background.addListener(() => notices++);
        const next = MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/bgs/bg_1.png',
        );

        final future = store.setBackground(next);

        expect(store.background.value, next);
        expect(notices, 1);
        expect(fake.backgroundSaves, 1);
        expect(fake.backgroundConfig, isNull);

        fake.backgroundSaveGate!.complete();
        await future;
        expect(fake.backgroundConfig, next.toMap());
        expect(store.background.value, next);
      },
    );

    test('setBackground swallows persistence failures', () async {
      final fake = _FakeLibrary()..throwBackgroundSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      const next = MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'dusk',
      );

      await expectLater(store.setBackground(next), completes);

      expect(fake.backgroundSaves, 1);
      expect(fake.backgroundConfig, isNull);
      expect(store.background.value, next);
    });

    test('importCustomBackground rejects empty and oversized bytes', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);

      expect(await store.importCustomBackground(<int>[], 'a.png'), isNull);
      expect(
        await store.importCustomBackground(
          List<int>.filled(kMaxMusicBackgroundBytes + 1, 1),
          'a.png',
        ),
        isNull,
      );
      expect(fake.imageSaves, 0);
      expect(store.background.value, const MusicBackground());
    });

    test(
      'importCustomBackground accepts the 1 byte and 8 MiB boundaries',
      () async {
        final fake = _FakeLibrary();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        final minPath = await store.importCustomBackground(<int>[42], 'a.png');
        expect(minPath, isNotNull);
        expect(fake.savedBytes, [42]);
        expect(fake.savedExtension, 'png');

        final maxBytes = List<int>.filled(kMaxMusicBackgroundBytes, 3);
        final maxPath = await store.importCustomBackground(maxBytes, 'b.jpg');
        expect(maxPath, isNotNull);
        expect(fake.imageSaves, 2);
        expect(fake.savedBytes!.length, kMaxMusicBackgroundBytes);
        expect(fake.savedBytes!.first, 3);
        expect(fake.savedBytes!.last, 3);
        expect(fake.savedExtension, 'jpg');
        expect(
          store.background.value,
          MusicBackground(
            kind: MusicBackgroundKind.custom,
            customPath: maxPath!,
          ),
        );
      },
    );

    test('importCustomBackground validates extensions from fileName', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);

      final valid = <String, String>{
        'photo.jpg': 'jpg',
        'B.JPEG': 'jpeg',
        'c.PnG': 'png',
        r'C:\pics\my track.WEBP': 'webp',
        'anim.GIF': 'gif',
        'pixel.bmp': 'bmp',
        '/tmp/dir.with.dots/name.v2.Jpg': 'jpg',
      };
      var index = 0;
      for (final entry in valid.entries) {
        fake.saveImageResult = '/fake/bg_$index.${entry.value}';
        index++;
        final path = await store.importCustomBackground(<int>[
          1,
          2,
          3,
        ], entry.key);
        expect(path, '/fake/bg_${index - 1}.${entry.value}', reason: entry.key);
        expect(fake.savedExtension, entry.value, reason: entry.key);
      }
      expect(fake.imageSaves, valid.length);

      final callsBefore = fake.imageSaves;
      for (final name in <String>[
        '',
        'photo',
        'photo.',
        'photo.txt',
        'photo.heic',
        'photo.jpg.txt',
        'photo.png ',
        r'dir.jpg\',
        r'dir.jpg\noext',
      ]) {
        expect(
          await store.importCustomBackground(<int>[1, 2, 3], name),
          isNull,
          reason: name,
        );
      }
      expect(fake.imageSaves, callsBefore);
    });

    test(
      'importCustomBackground sniffs bytes when the extension is missing or unsupported',
      () async {
        final fake = _FakeLibrary();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        const jpeg = <int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2];
        const png = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 1];
        const gif = <int>[0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1];
        const bmp = <int>[0x42, 0x4D, 1, 2, 3];
        const webp = <int>[
          0x52,
          0x49,
          0x46,
          0x46,
          0x10,
          0,
          0,
          0,
          0x57,
          0x45,
          0x42,
          0x50,
          1,
        ];
        final cases = <(String, List<int>, String)>[
          ('photo', jpeg, 'jpg'),
          ('photo.', png, 'png'),
          ('photo.txt', jpeg, 'jpg'),
          ('photo.heic', webp, 'webp'),
          ('', gif, 'gif'),
          (r'C:\pics\untitled', bmp, 'bmp'),
          ('anim.gif', gif, 'gif'),
          ('pixel.bmp', bmp, 'bmp'),
        ];
        var index = 0;
        for (final (name, bytes, expectedExtension) in cases) {
          fake.saveImageResult = '/fake/bg_$index.$expectedExtension';
          index++;
          final path = await store.importCustomBackground(bytes, name);
          expect(path, isNotNull, reason: name);
          expect(fake.savedExtension, expectedExtension, reason: name);
          expect(fake.savedBytes, bytes, reason: name);
        }
        expect(fake.imageSaves, cases.length);

        // 明确的扩展名优先于字节魔数。
        fake.saveImageResult = '/fake/bg_named.jpg';
        expect(await store.importCustomBackground(png, 'photo.jpg'), isNotNull);
        expect(fake.savedExtension, 'jpg');

        final callsBefore = fake.imageSaves;
        for (final bytes in <List<int>>[
          <int>[1, 2, 3],
          <int>[0xFF, 0xD8],
          <int>[0x89, 0x50, 0x4E],
          <int>[0x47, 0x49, 0x46],
          <int>[0x42],
          <int>[0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 0x57, 0x45, 0x42, 0x41],
        ]) {
          expect(
            await store.importCustomBackground(bytes, 'photo.heic'),
            isNull,
            reason: '$bytes',
          );
          expect(
            await store.importCustomBackground(bytes, 'photo'),
            isNull,
            reason: '$bytes',
          );
        }
        expect(fake.imageSaves, callsBefore);
      },
    );

    test(
      'importCustomBackground returns null when save fails or returns null',
      () async {
        final fake = _FakeLibrary()
          ..imageError = const FileSystemException('disk full');
        final store = MusicAppearanceStore(
          library: fake,
          initialBackground: const MusicBackground(presetId: 'dusk'),
        );
        addTearDown(store.dispose);

        expect(
          await store.importCustomBackground(<int>[1, 2], 'a.png'),
          isNull,
        );
        expect(fake.imageSaves, 1);
        expect(store.background.value, const MusicBackground(presetId: 'dusk'));

        fake
          ..imageError = null
          ..imageReturnsNull = true;
        expect(
          await store.importCustomBackground(<int>[1, 2], 'a.png'),
          isNull,
        );
        expect(fake.imageSaves, 2);
        expect(store.background.value, const MusicBackground(presetId: 'dusk'));
      },
    );

    test('importCustomBackground switches to custom and persists', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(presetId: 'dusk'),
      );
      addTearDown(store.dispose);
      var notices = 0;
      store.background.addListener(() => notices++);

      final path = await store.importCustomBackground(<int>[
        9,
        8,
        7,
      ], 'My Photo.PNG');

      expect(path, '/fake/backgrounds/bg_1.png');
      expect(fake.savedBytes, [9, 8, 7]);
      expect(fake.savedExtension, 'png');
      expect(fake.imageSaves, 1);
      expect(fake.backgroundSaves, 1);
      final expected = MusicBackground(
        kind: MusicBackgroundKind.custom,
        customPath: path!,
      );
      expect(store.background.value, expected);
      expect(fake.backgroundConfig, expected.toMap());
      expect(notices, 1);
    });

    test('importCustomBackground succeeds even if persistence fails', () async {
      final fake = _FakeLibrary()..throwBackgroundSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);

      final path = await store.importCustomBackground(<int>[1], 'a.webp');

      expect(path, '/fake/backgrounds/bg_1.webp');
      expect(fake.backgroundSaves, 1);
      expect(
        store.background.value,
        MusicBackground(kind: MusicBackgroundKind.custom, customPath: path!),
      );
    });

    test('setBackground deletes stale custom background files', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/old/bg_1.png',
        ),
      );
      addTearDown(store.dispose);

      // 切到预设：删除旧自定义文件。
      const preset = MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'dusk',
      );
      await store.setBackground(preset);
      expect(fake.deletedBackgrounds, ['/old/bg_1.png']);
      expect(store.background.value, preset);
      expect(fake.backgroundConfig, preset.toMap());

      // 从自定义切到新自定义：删除旧文件、保留新文件。
      final customStore = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/bgs/old.png',
        ),
      );
      addTearDown(customStore.dispose);
      const next = MusicBackground(
        kind: MusicBackgroundKind.custom,
        customPath: '/bgs/new.png',
      );
      await customStore.setBackground(next);
      expect(fake.deletedBackgrounds, ['/old/bg_1.png', '/bgs/old.png']);
      expect(customStore.background.value, next);
      expect(fake.backgroundConfig, next.toMap());

      // 相同路径不删除。
      await customStore.setBackground(next.copyWith(presetId: 'ocean'));
      expect(fake.deletedBackgrounds, ['/old/bg_1.png', '/bgs/old.png']);
    });

    test('setBackground skips cleanup for non-custom or empty paths', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(presetId: 'dusk'),
      );
      addTearDown(store.dispose);

      await store.setBackground(
        const MusicBackground(kind: MusicBackgroundKind.cover),
      );
      await store.setBackground(
        const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/new.png',
        ),
      );
      expect(fake.deletedBackgrounds, isEmpty);

      // 旧背景是 custom 但路径为空时不清理。
      final emptyCustom = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
        ),
      );
      addTearDown(emptyCustom.dispose);
      await emptyCustom.setBackground(
        const MusicBackground(kind: MusicBackgroundKind.cover),
      );
      expect(fake.deletedBackgrounds, isEmpty);
    });

    test('setBackground swallows cleanup failures', () async {
      final fake = _FakeLibrary()..throwOnDeleteBackground = true;
      final store = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/old/bg_1.png',
        ),
      );
      addTearDown(store.dispose);
      const next = MusicBackground(presetId: 'aurora');

      await expectLater(store.setBackground(next), completes);

      expect(store.background.value, next);
      expect(fake.backgroundConfig, next.toMap());
    });

    test('dispose is idempotent and later mutators are no-ops', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(
        library: fake,
        initialBackground: const MusicBackground(
          kind: MusicBackgroundKind.custom,
          customPath: '/old/bg_1.png',
        ),
      );
      var notices = 0;
      store.lyricsStyle.addListener(() => notices++);
      store.background.addListener(() => notices++);
      store.spectrumStyle.addListener(() => notices++);
      store.desktopLyricsStyle.addListener(() => notices++);
      store.vinylDisc.addListener(() => notices++);

      store.dispose();
      expect(store.dispose, returnsNormally);
      expect(notices, 0);
      final disposedError = anyOf(isA<StateError>(), isA<FlutterError>());
      expect(
        () => store.lyricsStyle.addListener(() {}),
        throwsA(disposedError),
      );
      expect(() => store.background.addListener(() {}), throwsA(disposedError));
      expect(
        () => store.playbackStyle.addListener(() {}),
        throwsA(disposedError),
      );
      expect(
        () => store.spectrumStyle.addListener(() {}),
        throwsA(disposedError),
      );
      expect(
        () => store.desktopLyricsStyle.addListener(() {}),
        throwsA(disposedError),
      );
      expect(() => store.vinylDisc.addListener(() {}), throwsA(disposedError));

      await expectLater(
        store.setLyricsStyle(
          const MusicLyricsStyle(fontSize: MusicLyricFontSize.large),
        ),
        completes,
      );
      await expectLater(
        store.setBackground(const MusicBackground(presetId: 'ocean')),
        completes,
      );
      await expectLater(
        store.setPlaybackStyle(MusicPlaybackStyle.classic),
        completes,
      );
      await expectLater(
        store.setSpectrumStyle(
          const MusicSpectrumStyle(form: SpectrumForm.radialAurora),
        ),
        completes,
      );
      await expectLater(
        store.setDesktopLyricsStyle(
          const MusicDesktopLyricsStyle(fontSize: 30),
        ),
        completes,
      );
      await expectLater(store.setVinylDisc(true), completes);
      expect(
        await store.importCustomBackground(<int>[1, 2, 3], 'a.png'),
        isNull,
      );
      expect(fake.styleSaves, 0);
      expect(fake.backgroundSaves, 0);
      expect(fake.playbackSaves, 0);
      expect(fake.spectrumSaves, 0);
      expect(fake.desktopStyleSaves, 0);
      expect(fake.vinylDiscSaves, 0);
      expect(fake.imageSaves, 0);
      expect(fake.deletedBackgrounds, isEmpty);
      expect(fake.styleConfig, isNull);
      expect(fake.backgroundConfig, isNull);
      expect(fake.spectrumConfig, isNull);
      expect(fake.desktopStyleConfig, isNull);
      expect(fake.vinylDiscConfigData, isNull);
    });

    test(
      'load restores spectrum style and locks even if the library is not ready',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..spectrumConfig = const MusicSpectrumStyle(
            form: SpectrumForm.dotMatrix,
            colorMode: SpectrumColorMode.cover,
          ).toMap();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.spectrumStyle.addListener(() => notices++);

        await store.load();

        expect(store.loaded, isTrue);
        expect(fake.spectrumReads, 1);
        expect(notices, 1);
        expect(
          store.spectrumStyle.value,
          const MusicSpectrumStyle(
            form: SpectrumForm.dotMatrix,
            colorMode: SpectrumColorMode.cover,
          ),
        );
      },
    );

    test(
      'load falls back to the default spectrum style for invalid config',
      () async {
        final fake = _FakeLibrary()
          ..spectrumConfig = <String, dynamic>{
            'form': 'bogus',
            'colorMode': 42,
          };
        final store = MusicAppearanceStore(
          library: fake,
          initialSpectrumStyle: const MusicSpectrumStyle(
            form: SpectrumForm.flowWave,
            colorMode: SpectrumColorMode.rainbow,
          ),
        );
        addTearDown(store.dispose);
        var notices = 0;
        store.spectrumStyle.addListener(() => notices++);

        await store.load();

        expect(store.loaded, isTrue);
        expect(store.spectrumStyle.value, const MusicSpectrumStyle());
        expect(notices, 1);

        fake.spectrumConfig = <String, dynamic>{
          'form': 'radialAurora',
          'colorMode': 7,
        };
        final partial = MusicAppearanceStore(library: fake);
        addTearDown(partial.dispose);
        await partial.load();
        expect(
          partial.spectrumStyle.value,
          const MusicSpectrumStyle(form: SpectrumForm.radialAurora),
        );
      },
    );

    test(
      'load stays retryable until ready when all three configs are missing',
      () async {
        final fake = _FakeLibrary()..ready = false;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(fake.styleReads, 1);
        expect(fake.backgroundReads, 1);
        expect(fake.spectrumReads, 1);

        fake
          ..ready = true
          ..spectrumConfig = const MusicSpectrumStyle(
            form: SpectrumForm.classicMirror,
            colorMode: SpectrumColorMode.rainbow,
          ).toMap();
        await store.load();

        expect(store.loaded, isTrue);
        expect(fake.spectrumReads, 2);
        expect(
          store.spectrumStyle.value,
          const MusicSpectrumStyle(
            form: SpectrumForm.classicMirror,
            colorMode: SpectrumColorMode.rainbow,
          ),
        );
      },
    );

    test(
      'load swallows spectrum read errors and stays retryable when nothing loads',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..throwSpectrumRead = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(store.spectrumStyle.value, const MusicSpectrumStyle());

        fake
          ..throwSpectrumRead = false
          ..ready = true
          ..spectrumConfig = const MusicSpectrumStyle(
            colorMode: SpectrumColorMode.theme,
          ).toMap();
        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.spectrumStyle.value,
          const MusicSpectrumStyle(colorMode: SpectrumColorMode.theme),
        );
      },
    );

    test(
      'load swallows spectrum read errors and still loads other records',
      () async {
        final fake = _FakeLibrary()
          ..throwSpectrumRead = true
          ..backgroundConfig = const MusicBackground(
            kind: MusicBackgroundKind.cover,
          ).toMap();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(store.spectrumStyle.value, const MusicSpectrumStyle());
        expect(
          store.background.value,
          const MusicBackground(kind: MusicBackgroundKind.cover),
        );
      },
    );

    test(
      'load restores playback style and falls back on invalid config',
      () async {
        final fake = _FakeLibrary()
          ..playbackConfig = const <String, dynamic>{'style': 'classic'};
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        await store.load();
        expect(store.playbackStyle.value, MusicPlaybackStyle.classic);

        fake.playbackConfig = const <String, dynamic>{'style': 'bogus'};
        final fallback = MusicAppearanceStore(
          library: fake,
          initialPlaybackStyle: MusicPlaybackStyle.minimal,
        );
        addTearDown(fallback.dispose);
        await fallback.load();
        expect(fallback.playbackStyle.value, MusicPlaybackStyle.immersive);
      },
    );

    test(
      'delayed load retry does not overwrite locally selected playback style',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..throwPlaybackSave = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        await store.load();
        expect(store.loaded, isFalse);
        await store.setPlaybackStyle(MusicPlaybackStyle.classic);
        expect(store.playbackStyle.value, MusicPlaybackStyle.classic);
        expect(fake.playbackConfig, isNull);

        fake
          ..ready = true
          ..throwPlaybackSave = false
          ..playbackConfig = const <String, dynamic>{'style': 'minimal'};
        await store.load();
        expect(store.loaded, isTrue);
        expect(store.playbackStyle.value, MusicPlaybackStyle.classic);
      },
    );

    test('setPlaybackStyle updates notifier and persists', () async {
      final fake = _FakeLibrary();
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      var notices = 0;
      store.playbackStyle.addListener(() => notices++);

      await store.setPlaybackStyle(MusicPlaybackStyle.classic);

      expect(store.playbackStyle.value, MusicPlaybackStyle.classic);
      expect(notices, 1);
      expect(fake.playbackSaves, 1);
      expect(fake.playbackConfig, const <String, dynamic>{'style': 'classic'});
    });

    test(
      'setPlaybackStyle swallows persistence failures and no-ops after dispose',
      () async {
        final fake = _FakeLibrary()..throwPlaybackSave = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        await expectLater(
          store.setPlaybackStyle(MusicPlaybackStyle.minimal),
          completes,
        );
        expect(store.playbackStyle.value, MusicPlaybackStyle.minimal);
        expect(fake.playbackConfig, isNull);

        final disposed = MusicAppearanceStore(library: fake);
        disposed.dispose();
        await expectLater(
          disposed.setPlaybackStyle(MusicPlaybackStyle.classic),
          completes,
        );
        expect(fake.playbackSaves, 1);
      },
    );

    test(
      'setSpectrumStyle updates notifier before persistence finishes',
      () async {
        final fake = _FakeLibrary()..spectrumSaveGate = Completer<void>();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.spectrumStyle.addListener(() => notices++);
        const next = MusicSpectrumStyle(
          form: SpectrumForm.radialAurora,
          colorMode: SpectrumColorMode.aurora,
        );

        final future = store.setSpectrumStyle(next);

        expect(store.spectrumStyle.value, next);
        expect(notices, 1);
        expect(fake.spectrumSaves, 1);
        expect(fake.spectrumConfig, isNull);

        fake.spectrumSaveGate!.complete();
        await future;
        expect(fake.spectrumConfig, next.toMap());
        expect(store.spectrumStyle.value, next);
      },
    );

    test('setSpectrumStyle swallows persistence failures', () async {
      final fake = _FakeLibrary()..throwSpectrumSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      const next = MusicSpectrumStyle(
        form: SpectrumForm.flowWave,
        colorMode: SpectrumColorMode.cover,
      );

      await expectLater(store.setSpectrumStyle(next), completes);

      expect(fake.spectrumSaves, 1);
      expect(fake.spectrumConfig, isNull);
      expect(store.spectrumStyle.value, next);
    });

    test(
      'load reads desktop lyrics style and vinyl disc configs and notifies',
      () async {
        const desktop = MusicDesktopLyricsStyle(
          fontSize: 30,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.yellow,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        );
        final fake = _FakeLibrary()
          ..desktopStyleConfig = desktop.toMap()
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': true};
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var desktopNotices = 0;
        var vinylNotices = 0;
        store.desktopLyricsStyle.addListener(() => desktopNotices++);
        store.vinylDisc.addListener(() => vinylNotices++);

        await store.load();

        expect(store.loaded, isTrue);
        expect(fake.desktopStyleReads, 1);
        expect(fake.vinylDiscReads, 1);
        expect(desktopNotices, 1);
        expect(vinylNotices, 1);
        expect(store.desktopLyricsStyle.value, desktop);
        expect(store.vinylDisc.value, isTrue);
        // 全屏歌词样式保持原默认值，不受桌面样式影响。
        expect(store.lyricsStyle.value, const MusicLyricsStyle());
      },
    );

    test(
      'load falls back to defaults for invalid desktop style and vinyl configs',
      () async {
        final fake = _FakeLibrary()
          ..desktopStyleConfig = <String, dynamic>{
            'fontSize': 'huge',
            'baseColor': 9,
            'highlightColor': null,
            'gradientEndColor': false,
            'karaokeGradient': 'yes',
            'lineCount': 9,
            'position': 'middle',
          }
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': 'yes'};
        final store = MusicAppearanceStore(
          library: fake,
          initialDesktopLyricsStyle: const MusicDesktopLyricsStyle(
            fontSize: 28,
          ),
          initialVinylDisc: true,
        );
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(store.desktopLyricsStyle.value, const MusicDesktopLyricsStyle());
        expect(store.vinylDisc.value, isFalse);

        fake
          ..desktopStyleConfig = <String, dynamic>{
            'fontSize': 33.6,
            'baseColor': 'pink',
            'highlightColor': 'cyan',
            'gradientEndColor': 'purple',
            'karaokeGradient': false,
            'lineCount': 3,
            'position': 'center',
          }
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': true};
        final partial = MusicAppearanceStore(library: fake);
        addTearDown(partial.dispose);
        await partial.load();
        expect(
          partial.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(
            fontSize: 34,
            baseColor: MusicLyricColor.pink,
            highlightColor: MusicLyricColor.cyan,
            gradientEndColor: MusicLyricColor.purple,
            karaokeGradient: false,
            lineCount: 3,
            position: MusicDesktopLyricsPosition.center,
          ),
        );
        expect(partial.vinylDisc.value, isTrue);
      },
    );

    test(
      'load stays retryable until ready when only new configs are missing',
      () async {
        final fake = _FakeLibrary()..ready = false;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(fake.desktopStyleReads, 1);
        expect(fake.vinylDiscReads, 1);

        // 仅桌面样式记录存在（库仍未就绪）→ 加载并锁定，不等待 ready。
        fake.desktopStyleConfig = const MusicDesktopLyricsStyle(
          fontSize: 16,
          position: MusicDesktopLyricsPosition.center,
        ).toMap();
        await store.load();
        expect(store.loaded, isTrue);
        expect(
          store.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(
            fontSize: 16,
            position: MusicDesktopLyricsPosition.center,
          ),
        );
        expect(store.vinylDisc.value, isFalse);
      },
    );

    test(
      'load treats vinyl record as existing config even when library is not ready',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': true};
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(store.vinylDisc.value, isTrue);
      },
    );

    test(
      'load swallows desktop style and vinyl read errors and stays retryable when nothing loads',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..throwDesktopStyleRead = true
          ..throwVinylDiscRead = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(store.desktopLyricsStyle.value, const MusicDesktopLyricsStyle());
        expect(store.vinylDisc.value, isFalse);

        fake
          ..throwDesktopStyleRead = false
          ..throwVinylDiscRead = false
          ..ready = true
          ..desktopStyleConfig = const MusicDesktopLyricsStyle(
            fontSize: 22,
            lineCount: 3,
          ).toMap()
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': true};
        await store.load();
        expect(store.loaded, isTrue);
        expect(
          store.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(fontSize: 22, lineCount: 3),
        );
        expect(store.vinylDisc.value, isTrue);
      },
    );

    test(
      'load swallows desktop style read errors and still loads other records',
      () async {
        final fake = _FakeLibrary()
          ..throwDesktopStyleRead = true
          ..throwVinylDiscRead = true
          ..styleConfig = const MusicLyricsStyle(
            fontSize: MusicLyricFontSize.large,
          ).toMap();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.lyricsStyle.value,
          const MusicLyricsStyle(fontSize: MusicLyricFontSize.large),
        );
        expect(store.desktopLyricsStyle.value, const MusicDesktopLyricsStyle());
        expect(store.vinylDisc.value, isFalse);
      },
    );

    test(
      'load stays retryable when all configs are missing after read errors even if ready',
      () async {
        final fake = _FakeLibrary()
          ..ready = true
          ..throwDesktopStyleRead = true
          ..throwVinylDiscRead = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();
        expect(store.loaded, isFalse);
        expect(store.desktopLyricsStyle.value, const MusicDesktopLyricsStyle());
        expect(store.vinylDisc.value, isFalse);

        fake
          ..throwDesktopStyleRead = false
          ..throwVinylDiscRead = false
          ..desktopStyleConfig = const MusicDesktopLyricsStyle(
            fontSize: 26,
            lineCount: 3,
          ).toMap()
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': true};
        await store.load();
        expect(store.loaded, isTrue);
        expect(
          store.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(fontSize: 26, lineCount: 3),
        );
        expect(store.vinylDisc.value, isTrue);
      },
    );

    test(
      'delayed load does not overwrite locally selected desktop style and vinyl disc',
      () async {
        final fake = _FakeLibrary()
          ..ready = false
          ..throwDesktopStyleSave = true
          ..throwVinylDiscSave = true;
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        await store.load();
        expect(store.loaded, isFalse);

        const localDesktop = MusicDesktopLyricsStyle(
          fontSize: 32,
          baseColor: MusicLyricColor.pink,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        );
        await store.setDesktopLyricsStyle(localDesktop);
        await store.setVinylDisc(true);
        expect(store.desktopLyricsStyle.value, localDesktop);
        expect(store.vinylDisc.value, isTrue);
        expect(fake.desktopStyleConfig, isNull);
        expect(fake.vinylDiscConfigData, isNull);

        fake
          ..ready = true
          ..throwDesktopStyleSave = false
          ..throwVinylDiscSave = false
          ..desktopStyleConfig = const MusicDesktopLyricsStyle(
            fontSize: 14,
            baseColor: MusicLyricColor.green,
          ).toMap()
          ..vinylDiscConfigData = const <String, dynamic>{'enabled': false};
        await store.load();
        expect(store.loaded, isTrue);
        expect(store.desktopLyricsStyle.value, localDesktop);
        expect(store.vinylDisc.value, isTrue);
      },
    );

    test(
      'setDesktopLyricsStyle updates notifier before persistence finishes',
      () async {
        final fake = _FakeLibrary()..desktopStyleSaveGate = Completer<void>();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.desktopLyricsStyle.addListener(() => notices++);
        const next = MusicDesktopLyricsStyle(
          fontSize: 28,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.yellow,
          gradientEndColor: MusicLyricColor.red,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.bottom,
        );

        final future = store.setDesktopLyricsStyle(next);

        expect(store.desktopLyricsStyle.value, next);
        expect(notices, 1);
        expect(fake.desktopStyleSaves, 1);
        expect(fake.desktopStyleConfig, isNull);

        fake.desktopStyleSaveGate!.complete();
        await future;
        expect(fake.desktopStyleConfig, next.toMap());
        expect(store.desktopLyricsStyle.value, next);
      },
    );

    test('setDesktopLyricsStyle swallows persistence failures', () async {
      final fake = _FakeLibrary()..throwDesktopStyleSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      const next = MusicDesktopLyricsStyle(
        fontSize: 30,
        baseColor: MusicLyricColor.green,
      );

      await expectLater(store.setDesktopLyricsStyle(next), completes);

      expect(fake.desktopStyleSaves, 1);
      expect(fake.desktopStyleConfig, isNull);
      expect(store.desktopLyricsStyle.value, next);
    });

    test(
      'setDesktopLyricsStyle normalizes before notifying and persisting',
      () async {
        final fake = _FakeLibrary();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.desktopLyricsStyle.addListener(() => notices++);
        const invalid = MusicDesktopLyricsStyle(fontSize: 99, lineCount: 9);
        const normalized = MusicDesktopLyricsStyle(fontSize: 40, lineCount: 2);

        await store.setDesktopLyricsStyle(invalid);

        expect(notices, 1);
        expect(store.desktopLyricsStyle.value, normalized);
        expect(fake.desktopStyleConfig, normalized.toMap());
      },
    );

    test(
      'setDesktopLyricsStyle normalizes status bar layout fields before persisting',
      () async {
        final fake = _FakeLibrary();
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);
        var notices = 0;
        store.desktopLyricsStyle.addListener(() => notices++);
        const raw = MusicDesktopLyricsStyle(
          fontSize: 26,
          statusBarWidthFraction: 0.573,
          statusBarHorizontalOffset: 20.4,
          statusBarVerticalOffset: -3.6,
        );
        const normalized = MusicDesktopLyricsStyle(
          fontSize: 26,
          statusBarWidthFraction: 0.57,
          statusBarHorizontalOffset: 20.0,
          statusBarVerticalOffset: -4.0,
        );

        await store.setDesktopLyricsStyle(raw);

        expect(notices, 1);
        expect(store.desktopLyricsStyle.value, normalized);
        expect(fake.desktopStyleConfig, normalized.toMap());
        expect(fake.desktopStyleConfig!['statusBarWidthFraction'], 0.57);
        expect(fake.desktopStyleConfig!['statusBarHorizontalOffset'], 20.0);
        expect(fake.desktopStyleConfig!['statusBarVerticalOffset'], -4.0);

        const clamped = MusicDesktopLyricsStyle(
          statusBarWidthFraction: 2.0,
          statusBarHorizontalOffset: -999.0,
          statusBarVerticalOffset: 999.0,
        );
        await store.setDesktopLyricsStyle(clamped);
        expect(
          store.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(
            statusBarWidthFraction: 1.0,
            statusBarHorizontalOffset: -120.0,
            statusBarVerticalOffset: 12.0,
          ),
        );
        expect(fake.desktopStyleConfig!['statusBarWidthFraction'], 1.0);
        expect(fake.desktopStyleConfig!['statusBarHorizontalOffset'], -120.0);
        expect(fake.desktopStyleConfig!['statusBarVerticalOffset'], 12.0);
      },
    );

    test(
      'load defaults missing status bar layout keys in legacy desktop styles',
      () async {
        final fake = _FakeLibrary()
          ..desktopStyleConfig = <String, dynamic>{
            'fontSize': 24.0,
            'baseColor': 'pink',
            'highlightColor': 'cyan',
            'gradientEndColor': 'auto',
            'karaokeGradient': true,
            'lineCount': 2,
            'position': 'top',
          };
        final store = MusicAppearanceStore(library: fake);
        addTearDown(store.dispose);

        await store.load();

        expect(store.loaded, isTrue);
        expect(
          store.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(
            fontSize: 24,
            baseColor: MusicLyricColor.pink,
            highlightColor: MusicLyricColor.cyan,
          ),
        );
        expect(store.desktopLyricsStyle.value.statusBarWidthFraction, 0.6);
        expect(store.desktopLyricsStyle.value.statusBarHorizontalOffset, 0.0);
        expect(store.desktopLyricsStyle.value.statusBarVerticalOffset, 0.0);

        fake.desktopStyleConfig = <String, dynamic>{
          'fontSize': 22.0,
          'statusBarWidthFraction': 0.573,
          'statusBarHorizontalOffset': 20.6,
          'statusBarVerticalOffset': -3.4,
        };
        final restored = MusicAppearanceStore(library: fake);
        addTearDown(restored.dispose);
        await restored.load();
        expect(
          restored.desktopLyricsStyle.value,
          const MusicDesktopLyricsStyle(
            fontSize: 22,
            statusBarWidthFraction: 0.57,
            statusBarHorizontalOffset: 21.0,
            statusBarVerticalOffset: -3.0,
          ),
        );
      },
    );

    test('setVinylDisc updates notifier before persistence finishes', () async {
      final fake = _FakeLibrary()..vinylDiscSaveGate = Completer<void>();
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);
      var notices = 0;
      store.vinylDisc.addListener(() => notices++);

      final future = store.setVinylDisc(true);

      expect(store.vinylDisc.value, isTrue);
      expect(notices, 1);
      expect(fake.vinylDiscSaves, 1);
      expect(fake.vinylDiscConfigData, isNull);

      fake.vinylDiscSaveGate!.complete();
      await future;
      expect(fake.vinylDiscConfigData, const <String, dynamic>{
        'enabled': true,
      });
      expect(store.vinylDisc.value, isTrue);
    });

    test('setVinylDisc swallows persistence failures', () async {
      final fake = _FakeLibrary()..throwVinylDiscSave = true;
      final store = MusicAppearanceStore(library: fake);
      addTearDown(store.dispose);

      await expectLater(store.setVinylDisc(true), completes);

      expect(fake.vinylDiscSaves, 1);
      expect(fake.vinylDiscConfigData, isNull);
      expect(store.vinylDisc.value, isTrue);
    });
  });

  group('MusicAppearanceStore (real library)', () {
    late Directory temp;
    late MusicLibraryStore library;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fqapp-music-appearance-');
      Hive.init(temp.path);
      library = MusicLibraryStore(
        hive: Hive,
        directoryResolver: () async => temp,
      );
      await library.warmUp();
    });

    tearDown(() async {
      try {
        await Hive.close();
      } catch (_) {}
      try {
        await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
      } catch (_) {}
      await deleteTempDir(temp);
    });

    test('persists style and background and restores on a new store', () async {
      final first = MusicAppearanceStore(library: library);
      addTearDown(first.dispose);
      await first.load();
      expect(first.loaded, isTrue);

      const style = MusicLyricsStyle(
        fontFamily: MusicLyricFontFamily.mono,
        fontSize: MusicLyricFontSize.large,
        alignment: MusicLyricAlignment.right,
        backgroundTransparency: 0.4,
        baseColor: MusicLyricColor.pink,
        highlightColor: MusicLyricColor.cyan,
        karaokeGradient: false,
      );
      const background = MusicBackground(
        kind: MusicBackgroundKind.preset,
        presetId: 'ocean',
      );
      await first.setLyricsStyle(style);
      await first.setBackground(background);

      expect(library.lyricsStyleConfig(), style.toMap());
      expect(library.playerBackgroundConfig(), background.toMap());
      expect(library.changes.value, 0);

      final second = MusicAppearanceStore(library: library);
      addTearDown(second.dispose);
      await second.load();
      expect(second.loaded, isTrue);
      expect(second.lyricsStyle.value, style);
      expect(second.background.value, background);
    });

    test('persists playback style and restores it on a new store', () async {
      final first = MusicAppearanceStore(library: library);
      addTearDown(first.dispose);
      await first.load();
      await first.setPlaybackStyle(MusicPlaybackStyle.classic);
      expect(library.playbackStyleConfig(), const <String, dynamic>{
        'style': 'classic',
      });
      expect(library.changes.value, 0);
      final second = MusicAppearanceStore(library: library);
      addTearDown(second.dispose);
      await second.load();
      expect(second.playbackStyle.value, MusicPlaybackStyle.classic);
    });

    test('persists spectrum style and restores it on a new store', () async {
      final first = MusicAppearanceStore(library: library);
      addTearDown(first.dispose);
      await first.load();
      expect(first.loaded, isTrue);
      const style = MusicSpectrumStyle(
        form: SpectrumForm.dotMatrix,
        colorMode: SpectrumColorMode.cover,
      );
      final changesBefore = library.changes.value;
      final schemaBefore = Hive.box<dynamic>(
        MusicLibraryStore.boxName,
      ).get('meta:schemaVersion');

      await first.setSpectrumStyle(style);

      expect(library.spectrumStyleConfig(), style.toMap());
      expect(library.changes.value, changesBefore);
      expect(
        Hive.box<dynamic>(MusicLibraryStore.boxName).get('meta:schemaVersion'),
        schemaBefore,
      );

      final second = MusicAppearanceStore(library: library);
      addTearDown(second.dispose);
      await second.load();
      expect(second.loaded, isTrue);
      expect(second.spectrumStyle.value, style);
    });

    test(
      'persists desktop lyrics style and vinyl disc and restores on a new store',
      () async {
        final first = MusicAppearanceStore(library: library);
        addTearDown(first.dispose);
        await first.load();
        expect(first.loaded, isTrue);
        const desktop = MusicDesktopLyricsStyle(
          fontSize: 31,
          baseColor: MusicLyricColor.pink,
          highlightColor: MusicLyricColor.cyan,
          gradientEndColor: MusicLyricColor.yellow,
          karaokeGradient: false,
          lineCount: 3,
          position: MusicDesktopLyricsPosition.center,
          statusBarWidthFraction: 0.75,
          statusBarHorizontalOffset: 15.0,
          statusBarVerticalOffset: -3.0,
        );
        final changesBefore = library.changes.value;
        final schemaBefore = Hive.box<dynamic>(
          MusicLibraryStore.boxName,
        ).get('meta:schemaVersion');

        await first.setDesktopLyricsStyle(desktop);
        await first.setVinylDisc(true);

        expect(library.desktopLyricsStyleConfig(), desktop.toMap());
        expect(library.vinylDiscConfig(), const <String, dynamic>{
          'enabled': true,
        });
        expect(library.changes.value, changesBefore);
        expect(
          Hive.box<dynamic>(
            MusicLibraryStore.boxName,
          ).get('meta:schemaVersion'),
          schemaBefore,
        );
        // 读取返回独立副本：修改副本不影响已存记录。
        final copy = library.desktopLyricsStyleConfig()!;
        copy['fontSize'] = 12.0;
        expect(library.desktopLyricsStyleConfig(), desktop.toMap());

        final second = MusicAppearanceStore(library: library);
        addTearDown(second.dispose);
        await second.load();
        expect(second.loaded, isTrue);
        expect(second.desktopLyricsStyle.value, desktop);
        expect(second.vinylDisc.value, isTrue);
        expect(second.lyricsStyle.value, const MusicLyricsStyle());

        await second.setVinylDisc(false);
        expect(library.vinylDiscConfig(), const <String, dynamic>{
          'enabled': false,
        });
        final third = MusicAppearanceStore(library: library);
        addTearDown(third.dispose);
        await third.load();
        expect(third.vinylDisc.value, isFalse);
        expect(third.desktopLyricsStyle.value, desktop);
      },
    );

    test('importCustomBackground writes a real file and restores it', () async {
      final appearance = MusicAppearanceStore(library: library);
      addTearDown(appearance.dispose);
      await appearance.load();
      const bytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 7];
      final changesBefore = library.changes.value;
      final schemaBefore = Hive.box<dynamic>(
        MusicLibraryStore.boxName,
      ).get('meta:schemaVersion');

      final path = await appearance.importCustomBackground(
        bytes,
        'My Photo.PNG',
      );

      expect(path, isNotNull);
      expect(p.isAbsolute(path!), isTrue);
      expect(p.dirname(path), p.join(temp.path, 'music', 'backgrounds'));
      expect(p.basename(path), matches(RegExp(r'^bg_\d+_[0-9a-f]+\.png$')));
      final file = File(path);
      expect(file.existsSync(), isTrue);
      expect(file.readAsBytesSync(), bytes);
      final expected = MusicBackground(
        kind: MusicBackgroundKind.custom,
        customPath: path,
      );
      expect(appearance.background.value, expected);
      expect(library.playerBackgroundConfig(), expected.toMap());
      expect(library.changes.value, changesBefore);
      expect(
        Hive.box<dynamic>(MusicLibraryStore.boxName).get('meta:schemaVersion'),
        schemaBefore,
      );

      final reloaded = MusicAppearanceStore(library: library);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.background.value, expected);
    });

    test(
      'switching background deletes the previous custom image file',
      () async {
        final appearance = MusicAppearanceStore(library: library);
        addTearDown(appearance.dispose);
        await appearance.load();

        final firstPath = await appearance.importCustomBackground(const <int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          1,
        ], 'first.png');
        expect(firstPath, isNotNull);
        expect(File(firstPath!).existsSync(), isTrue);

        const preset = MusicBackground(
          kind: MusicBackgroundKind.preset,
          presetId: 'dusk',
        );
        await appearance.setBackground(preset);
        await _waitUntil(() => !File(firstPath).existsSync());
        expect(File(firstPath).existsSync(), isFalse);
        expect(appearance.background.value, preset);

        final secondPath = await appearance.importCustomBackground(const <int>[
          0x42,
          0x4D,
          1,
          2,
          3,
        ], 'second.bmp');
        expect(secondPath, isNotNull);
        final thirdPath = await appearance.importCustomBackground(const <int>[
          0x47,
          0x49,
          0x46,
          0x38,
          1,
        ], 'third.gif');
        expect(thirdPath, isNotNull);
        await _waitUntil(() => !File(secondPath!).existsSync());
        expect(File(secondPath!).existsSync(), isFalse);
        expect(File(thirdPath!).existsSync(), isTrue);
        expect(
          appearance.background.value,
          MusicBackground(
            kind: MusicBackgroundKind.custom,
            customPath: thirdPath,
          ),
        );
      },
    );

    test(
      'importCustomBackground returns null when saving the file fails',
      () async {
        final failingLibrary = MusicLibraryStore(
          hive: Hive,
          directoryResolver: () async =>
              throw const FileSystemException('music directory missing'),
        );
        await failingLibrary.warmUp();
        final appearance = MusicAppearanceStore(
          library: failingLibrary,
          initialBackground: const MusicBackground(presetId: 'dusk'),
        );
        addTearDown(appearance.dispose);

        expect(
          await appearance.importCustomBackground(<int>[1, 2, 3], 'a.jpg'),
          isNull,
        );
        expect(
          appearance.background.value,
          const MusicBackground(presetId: 'dusk'),
        );
        expect(failingLibrary.playerBackgroundConfig(), isNull);
      },
    );
  });
}
