import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_formats.dart';
import 'package:fqapp/services/music_picker.dart';

import 'support/temp_dir.dart';

const _methodChannelName = 'fqapp/music_library';
const _eventChannelName = 'fqapp/music_library/import_progress';
const _fileSelectorChannelName = 'plugins.flutter.io/file_selector';

const MethodChannel _methodChannel = MethodChannel(_methodChannelName);
const MethodChannel _eventChannel = MethodChannel(_eventChannelName);
const MethodChannel _fileSelectorChannel = MethodChannel(
  _fileSelectorChannelName,
);
const StandardMethodCodec _codec = StandardMethodCodec();

/// Gives real async work (EventChannel stream delivery, method channel
/// replies) a few event-loop turns to settle in plain unit tests.
Future<void> _settle([int turns = 5]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitFor(
  bool Function() condition, {
  String? reason,
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(reason ?? 'Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestDefaultBinaryMessenger messenger;
  late List<MethodCall> eventChannelCalls;

  setUp(() {
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    eventChannelCalls = <MethodCall>[];
    MusicPicker.debugForPlatformOverride = null;
    MusicImagePicker.debugForPlatformOverride = null;
    // Mock the EventChannel's outgoing `listen`/`cancel` control calls so the
    // plugin never reaches a real platform channel.
    messenger.setMockMethodCallHandler(_eventChannel, (call) async {
      eventChannelCalls.add(call);
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    MusicPicker.debugForPlatformOverride = null;
    MusicImagePicker.debugForPlatformOverride = null;
    messenger.setMockMethodCallHandler(_methodChannel, null);
    messenger.setMockMethodCallHandler(_eventChannel, null);
    messenger.setMockMethodCallHandler(_fileSelectorChannel, null);
    messenger.setMessageHandler(_eventChannelName, null);
  });

  Future<void> pushProgressEvent(Object? event) async {
    await messenger.handlePlatformMessage(
      _eventChannelName,
      _codec.encodeSuccessEnvelope(event),
      (_) {},
    );
    await _settle();
  }

  group('MusicImportProgress', () {
    test('defaults describe an idle, empty import', () {
      const progress = MusicImportProgress();
      expect(progress.copiedBytes, 0);
      expect(progress.totalBytes, 0);
      expect(progress.done, 0);
      expect(progress.total, 0);
      expect(progress.stage, MusicImportStage.idle);
      expect(progress.fraction, isNull);
    });

    test('stage enum covers every import phase', () {
      expect(MusicImportStage.values.toSet(), {
        MusicImportStage.idle,
        MusicImportStage.picking,
        MusicImportStage.copying,
        MusicImportStage.importing,
        MusicImportStage.done,
      });
    });

    test('fraction is null when totalBytes <= 0', () {
      expect(
        const MusicImportProgress(copiedBytes: 0, totalBytes: 0).fraction,
        isNull,
      );
      expect(
        const MusicImportProgress(copiedBytes: 12, totalBytes: 0).fraction,
        isNull,
      );
      expect(
        const MusicImportProgress(copiedBytes: 12, totalBytes: -1).fraction,
        isNull,
      );
    });

    test('fraction is clamped to 0..1', () {
      expect(
        const MusicImportProgress(copiedBytes: 0, totalBytes: 100).fraction,
        0.0,
      );
      expect(
        const MusicImportProgress(copiedBytes: 25, totalBytes: 100).fraction,
        0.25,
      );
      expect(
        const MusicImportProgress(copiedBytes: 100, totalBytes: 100).fraction,
        1.0,
      );
      expect(
        const MusicImportProgress(copiedBytes: 150, totalBytes: 100).fraction,
        1.0,
      );
      expect(
        const MusicImportProgress(copiedBytes: -40, totalBytes: 100).fraction,
        0.0,
      );
    });

    test('importing stage falls back to done / total when no bytes known', () {
      expect(
        const MusicImportProgress(
          done: 1,
          total: 4,
          stage: MusicImportStage.importing,
        ).fraction,
        0.25,
      );
      expect(
        const MusicImportProgress(
          done: 0,
          total: 4,
          stage: MusicImportStage.importing,
        ).fraction,
        0.0,
      );
      expect(
        const MusicImportProgress(
          done: 6,
          total: 4,
          stage: MusicImportStage.importing,
        ).fraction,
        1.0,
      );
      expect(
        const MusicImportProgress(
          done: 1,
          total: 4,
          stage: MusicImportStage.copying,
        ).fraction,
        isNull,
      );
      expect(
        const MusicImportProgress(
          done: 1,
          total: 0,
          stage: MusicImportStage.importing,
        ).fraction,
        isNull,
      );
      // Byte totals take precedence over file counts.
      expect(
        const MusicImportProgress(
          copiedBytes: 30,
          totalBytes: 100,
          done: 1,
          total: 4,
          stage: MusicImportStage.importing,
        ).fraction,
        0.3,
      );
    });
  });

  group('MusicPickedFile / MusicRejectedFile / MusicPickOutcome', () {
    test('value objects expose their fields and defaults', () {
      const picked = MusicPickedFile(
        token: 'tok',
        name: 'song.mp3',
        stagedPath: '/cache/song.audio',
        sizeBytes: 42,
      );
      expect(picked.token, 'tok');
      expect(picked.name, 'song.mp3');
      expect(picked.stagedPath, '/cache/song.audio');
      expect(picked.sizeBytes, 42);
      expect(picked.mime, '');

      const withMime = MusicPickedFile(
        token: 'tok',
        name: 'song.flac',
        stagedPath: '/cache/song.audio',
        sizeBytes: 7,
        mime: 'audio/flac',
      );
      expect(withMime.mime, 'audio/flac');

      const rejected = MusicRejectedFile(name: 'x.ape', reason: 'unsupported');
      expect(rejected.name, 'x.ape');
      expect(rejected.reason, 'unsupported');

      const outcome = MusicPickOutcome();
      expect(outcome.files, isEmpty);
      expect(outcome.rejected, isEmpty);
      expect(outcome.cancelled, isFalse);

      final bytes = Uint8List.fromList(<int>[1, 2, 3]);
      final lyrics = MusicLyricsPick(name: 'a.lrc', bytes: bytes);
      expect(lyrics.name, 'a.lrc');
      expect(lyrics.bytes, same(bytes));
    });
  });

  group('AndroidMusicPicker.pickAudio', () {
    test('parses files, rejected entries and cancelled flag', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickAudio') {
          return <String, Object?>{
            'files': [
              <String, Object?>{
                'token': 'tok-1',
                'seq': 0,
                'name': '晴天.flac',
                'mime': 'audio/flac',
                'stagedPath': '/cache/music_pick_stage/tok-1-0.audio',
                'sizeBytes': 12345678,
              },
              <String, Object?>{
                'token': 'tok-1',
                'seq': 1,
                'name': '夜曲.mp3',
                'mime': 'audio/mpeg',
                'stagedPath': '/cache/music_pick_stage/tok-1-1.audio',
                'sizeBytes': 54321,
              },
            ],
            'rejected': [
              <String, Object?>{'name': 'xx.ape', 'reason': 'unsupported'},
            ],
            'cancelled': false,
          };
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      final outcome = await picker.pickAudio(chooserTitle: '导入音频');

      final pickCalls = calls.where((call) => call.method == 'pickAudio');
      expect(pickCalls, hasLength(1));
      final args = pickCalls.single.arguments;
      expect(args, isA<Map>());
      expect((args as Map)['chooserTitle'], '导入音频');
      expect(args['token'], isA<String>());
      expect((args['token'] as String), isNotEmpty);
      // No progress listener was attached, so the EventChannel stays idle.
      expect(eventChannelCalls, isEmpty);

      expect(outcome.cancelled, isFalse);
      expect(outcome.files, hasLength(2));

      final first = outcome.files[0];
      expect(first.token, 'tok-1');
      expect(first.name, '晴天.flac');
      expect(first.stagedPath, '/cache/music_pick_stage/tok-1-0.audio');
      expect(first.sizeBytes, 12345678);
      expect(first.mime, 'audio/flac');

      final second = outcome.files[1];
      expect(second.token, 'tok-1');
      expect(second.name, '夜曲.mp3');
      expect(second.stagedPath, '/cache/music_pick_stage/tok-1-1.audio');
      expect(second.sizeBytes, 54321);
      expect(second.mime, 'audio/mpeg');

      expect(outcome.rejected, hasLength(1));
      expect(outcome.rejected.single.name, 'xx.ape');
      expect(outcome.rejected.single.reason, 'unsupported');
    });

    test('pickAudio without a chooser title still calls the channel', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        return <String, Object?>{
          'files': <Object?>[],
          'rejected': <Object?>[],
          'cancelled': false,
        };
      });

      final outcome = await AndroidMusicPicker().pickAudio();

      expect(calls.single.method, 'pickAudio');
      final args = calls.single.arguments as Map;
      expect(args.containsKey('chooserTitle'), isTrue);
      expect(args['chooserTitle'], isNull);
      expect(outcome.files, isEmpty);
      expect(outcome.rejected, isEmpty);
      expect(outcome.cancelled, isFalse);
    });

    test(
      'null or non-map channel result maps to a cancelled outcome',
      () async {
        for (final result in <Object?>[null, 'not-a-map', 42]) {
          messenger.setMockMethodCallHandler(
            _methodChannel,
            (call) async => result,
          );

          final outcome = await AndroidMusicPicker().pickAudio();

          expect(outcome.files, isEmpty, reason: '$result');
          expect(outcome.rejected, isEmpty, reason: '$result');
          expect(outcome.cancelled, isTrue, reason: '$result');
        }
      },
    );

    test('propagates PlatformException codes from the native picker', () async {
      for (final code in ['PICKER_BUSY', 'NO_ACTIVITY', 'PICKER_UNAVAILABLE']) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          throw PlatformException(code: code, message: 'native failure');
        });

        Object? caught;
        try {
          await AndroidMusicPicker().pickAudio();
        } catch (error) {
          caught = error;
        }

        expect(caught, isA<PlatformException>(), reason: code);
        expect((caught! as PlatformException).code, code);
      }
    });

    test('missing rejected/cancelled keys default to empty/false', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{
          'files': [
            <String, Object?>{
              'token': 'tok-2',
              'name': 'track.m4a',
              'stagedPath': '/cache/track.audio',
              'sizeBytes': 99,
            },
          ],
        };
      });

      final outcome = await AndroidMusicPicker().pickAudio();

      expect(outcome.files, hasLength(1));
      expect(outcome.files.single.name, 'track.m4a');
      expect(outcome.files.single.mime, '');
      expect(outcome.rejected, isEmpty);
      expect(outcome.cancelled, isFalse);
    });

    test('tolerates wrong collection types and malformed entries', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{
          'files': <Object?>[
            'not-a-map',
            <String, Object?>{'name': 'ok.mp3'},
          ],
          'rejected': 'not-a-list',
          'cancelled': false,
        };
      });

      final outcome = await AndroidMusicPicker().pickAudio();

      expect(outcome.files, hasLength(1));
      expect(outcome.files.single.name, 'ok.mp3');
      expect(outcome.files.single.token, '');
      expect(outcome.files.single.stagedPath, '');
      expect(outcome.files.single.sizeBytes, 0);
      expect(outcome.rejected, isEmpty);
      expect(outcome.cancelled, isFalse);
    });

    test('coerces scalar types and clamps negative sizes', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{
          'files': <Object?>[
            <String, Object?>{
              'token': 123,
              'name': 456,
              'stagedPath': null,
              'sizeBytes': '42',
              'mime': 7,
            },
            <String, Object?>{'name': 'negative.mp3', 'sizeBytes': -5},
            <String, Object?>{'name': 'garbage.mp3', 'sizeBytes': 'huge'},
          ],
          'rejected': <Object?>[
            'oops',
            <String, Object?>{'name': 'bad.ape'},
          ],
          'cancelled': true,
        };
      });

      final outcome = await AndroidMusicPicker().pickAudio();

      expect(outcome.files, hasLength(3));
      expect(outcome.files[0].token, '123');
      expect(outcome.files[0].name, '456');
      expect(outcome.files[0].stagedPath, '');
      expect(outcome.files[0].sizeBytes, 42);
      expect(outcome.files[0].mime, '7');
      expect(outcome.files[1].sizeBytes, 0);
      expect(outcome.files[2].sizeBytes, 0);
      expect(outcome.rejected, hasLength(1));
      expect(outcome.rejected.single.name, 'bad.ape');
      expect(outcome.rejected.single.reason, 'read_failed');
      expect(outcome.cancelled, isTrue);
    });

    test(
      'an empty map is tolerated as an empty non-cancelled outcome',
      () async {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          return <String, Object?>{};
        });

        final outcome = await AndroidMusicPicker().pickAudio();

        expect(outcome.files, isEmpty);
        expect(outcome.rejected, isEmpty);
        expect(outcome.cancelled, isFalse);
      },
    );
  });

  group('AndroidMusicPicker.pickLyrics', () {
    test('parses name and Uint8List bytes with method and args', () async {
      final calls = <MethodCall>[];
      final expectedBytes = Uint8List.fromList(<int>[91, 116, 105, 58, 0, 255]);
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickLyrics') {
          return <String, Object?>{'name': '晴天.lrc', 'bytes': expectedBytes};
        }
        return null;
      });

      final pick = await AndroidMusicPicker().pickLyrics(chooserTitle: '导入歌词');

      expect(calls, hasLength(1));
      expect(calls.single.method, 'pickLyrics');
      final args = calls.single.arguments as Map;
      expect(args.keys, <String>['chooserTitle']);
      expect(args['chooserTitle'], '导入歌词');
      expect(eventChannelCalls, isEmpty);

      expect(pick, isNotNull);
      expect(pick!.name, '晴天.lrc');
      expect(pick.bytes, isA<Uint8List>());
      expect(pick.bytes, expectedBytes);
    });

    test('accepts plain integer lists as bytes', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{
          'name': '副歌.txt',
          'bytes': <int>[91, 48, 48, 58, 48, 48, 93],
        };
      });

      final pick = await AndroidMusicPicker().pickLyrics();

      expect(pick, isNotNull);
      expect(pick!.name, '副歌.txt');
      expect(pick.bytes, isA<Uint8List>());
      expect(pick.bytes, <int>[91, 48, 48, 58, 48, 48, 93]);
    });

    test('omitted chooser title is sent as a null argument', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        return <String, Object?>{'name': 'a.lrc', 'bytes': <int>[]};
      });

      final pick = await AndroidMusicPicker().pickLyrics();

      expect(calls.single.method, 'pickLyrics');
      final args = calls.single.arguments as Map;
      expect(args.containsKey('chooserTitle'), isTrue);
      expect(args['chooserTitle'], isNull);
      expect(pick!.bytes, isEmpty);
    });

    test('defaults missing or blank names to lyrics.lrc', () async {
      for (final payload in <Map<String, Object?>>[
        <String, Object?>{
          'bytes': <int>[1, 2],
        },
        <String, Object?>{
          'name': null,
          'bytes': <int>[1, 2],
        },
        <String, Object?>{
          'name': '',
          'bytes': <int>[1, 2],
        },
        <String, Object?>{
          'name': '   ',
          'bytes': <int>[1, 2],
        },
        <String, Object?>{
          'name': 123,
          'bytes': <int>[1, 2],
        },
      ]) {
        messenger.setMockMethodCallHandler(
          _methodChannel,
          (call) async => payload,
        );

        final pick = await AndroidMusicPicker().pickLyrics();

        expect(pick, isNotNull, reason: '$payload');
        expect(pick!.name, 'lyrics.lrc', reason: '$payload');
        expect(pick.bytes, <int>[1, 2], reason: '$payload');
      }
    });

    test('missing or malformed bytes fall back to empty bytes', () async {
      for (final rawBytes in <Object?>[
        null,
        'not-bytes',
        42,
        <Object?>['a', 'b'],
        <Object?>[1, -1, 3],
        <Object?>[1, 256],
        <Object?>[1, null],
        <String, Object?>{'0': 1},
      ]) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          return <String, Object?>{'name': 'x.lrc', 'bytes': rawBytes};
        });

        final pick = await AndroidMusicPicker().pickLyrics();

        expect(pick, isNotNull, reason: '$rawBytes');
        expect(pick!.name, 'x.lrc', reason: '$rawBytes');
        expect(pick.bytes, isA<Uint8List>(), reason: '$rawBytes');
        expect(pick.bytes, isEmpty, reason: '$rawBytes');
      }
    });

    test('null result maps to a cancelled pick', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        expect(call.method, 'pickLyrics');
        return null;
      });

      final pick = await AndroidMusicPicker().pickLyrics();

      expect(pick, isNull);
    });

    test('non-map channel results map to a cancelled pick', () async {
      for (final result in <Object?>[
        'not-a-map',
        42,
        true,
        <Object?>[1, 2],
      ]) {
        messenger.setMockMethodCallHandler(
          _methodChannel,
          (call) async => result,
        );

        final pick = await AndroidMusicPicker().pickLyrics();

        expect(pick, isNull, reason: '$result');
      }
    });

    test('propagates PlatformException codes from the native picker', () async {
      const codes = <String>[
        'LYRICS_TOO_LARGE',
        'READ_FAILED',
        'PICKER_BUSY',
        'NO_ACTIVITY',
        'PICKER_UNAVAILABLE',
      ];
      for (final code in codes) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          throw PlatformException(code: code, message: 'native failure');
        });

        Object? caught;
        try {
          await AndroidMusicPicker().pickLyrics();
        } catch (error) {
          caught = error;
        }

        expect(caught, isA<PlatformException>(), reason: code);
        final exception = caught! as PlatformException;
        expect(exception.code, code);
        expect(exception.message, 'native failure');
      }
    });

    test('pickLyrics does not disturb a pending pickAudio token', () async {
      final calls = <MethodCall>[];
      final pendingAudio = Completer<Object?>();
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickAudio') return pendingAudio.future;
        if (call.method == 'pickLyrics') {
          return <String, Object?>{
            'name': 'a.lrc',
            'bytes': <int>[1],
          };
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      final audioFuture = picker.pickAudio(chooserTitle: '导入音频');
      await _waitFor(
        () => calls.any((call) => call.method == 'pickAudio'),
        reason: 'pickAudio should reach the method channel',
      );
      final audioToken =
          (calls.firstWhere((call) => call.method == 'pickAudio').arguments
              as Map)['token'];
      expect(audioToken, isA<String>());
      expect((audioToken as String), isNotEmpty);

      // A lyrics pick resolves independently while the audio pick is pending.
      final lyricsPick = await picker.pickLyrics(chooserTitle: '导入歌词');
      expect(lyricsPick, isNotNull);
      expect(lyricsPick!.name, 'a.lrc');
      expect(lyricsPick.bytes, <int>[1]);

      // cancelCurrent still targets the pending audio pick's token.
      await picker.cancelCurrent();
      final cancelCalls = calls
          .where((call) => call.method == 'cancelImport')
          .toList();
      expect(cancelCalls, hasLength(1));
      expect((cancelCalls.single.arguments as Map)['token'], audioToken);

      pendingAudio.complete(<String, Object?>{
        'files': <Object?>[],
        'rejected': <Object?>[],
        'cancelled': true,
      });
      final outcome = await audioFuture;
      expect(outcome.cancelled, isTrue);
    });

    test('cancelCurrent stays a no-op after a lyrics-only pick', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickLyrics') {
          return <String, Object?>{
            'name': 'a.lrc',
            'bytes': <int>[1],
          };
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      await picker.pickLyrics();
      await picker.cancelCurrent();

      expect(calls.map((call) => call.method), <String>['pickLyrics']);
    });

    test('parses a ByteData bytes payload from a raw channel', () async {
      final raw = Uint8List.fromList(<int>[9, 1, 2, 250, 9]);
      final view = ByteData.sublistView(raw, 1, 4);
      final channel = _StubMethodChannel(
        (call) async => <String, Object?>{'name': 'b.lrc', 'bytes': view},
      );

      final pick = await AndroidMusicPicker(
        methodChannel: channel,
      ).pickLyrics(chooserTitle: '导入歌词');

      expect(channel.calls, hasLength(1));
      expect(channel.calls.single.method, 'pickLyrics');
      expect((channel.calls.single.arguments as Map)['chooserTitle'], '导入歌词');
      expect(pick, isNotNull);
      expect(pick!.name, 'b.lrc');
      expect(pick.bytes, isA<Uint8List>());
      expect(pick.bytes, <int>[1, 2, 250]);
    });

    test('copies Uint8List bytes so later mutations cannot leak', () async {
      final source = Uint8List.fromList(<int>[1, 2, 3]);
      final channel = _StubMethodChannel(
        (call) async => <String, Object?>{'name': 'c.lrc', 'bytes': source},
      );

      final pick = await AndroidMusicPicker(
        methodChannel: channel,
      ).pickLyrics();

      expect(pick, isNotNull);
      expect(pick!.bytes, <int>[1, 2, 3]);
      expect(identical(pick.bytes, source), isFalse);
      source[0] = 99;
      expect(pick.bytes, <int>[1, 2, 3]);
    });
  });

  group('AndroidMusicPicker.cancelCurrent', () {
    test(
      'sends cancelImport with the client token of a pending pick',
      () async {
        final methodCalls = <MethodCall>[];
        final pending = Completer<Object?>();
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          methodCalls.add(call);
          if (call.method == 'pickAudio') return pending.future;
          return null;
        });

        final picker = AndroidMusicPicker();
        final pickFuture = picker.pickAudio(chooserTitle: '导入音频');
        await _waitFor(
          () => methodCalls.any((call) => call.method == 'pickAudio'),
          reason: 'pickAudio should reach the method channel',
        );
        final pickCall = methodCalls.firstWhere(
          (call) => call.method == 'pickAudio',
        );
        final pickArgs = pickCall.arguments as Map;
        expect(pickArgs['chooserTitle'], '导入音频');
        final token = pickArgs['token'];
        expect(token, isA<String>());
        expect((token as String), isNotEmpty);

        await picker.cancelCurrent();
        await picker.cancelCurrent();

        final cancelCalls = methodCalls
            .where((call) => call.method == 'cancelImport')
            .toList();
        expect(cancelCalls, hasLength(2));
        for (final call in cancelCalls) {
          expect((call.arguments as Map)['token'], token);
        }

        pending.complete(<String, Object?>{
          'files': <Object?>[],
          'rejected': <Object?>[],
          'cancelled': true,
        });
        final outcome = await pickFuture;
        expect(outcome.cancelled, isTrue);
        expect(outcome.files, isEmpty);

        // Once the pick resolves the active token is cleared.
        await picker.cancelCurrent();
        expect(
          methodCalls.where((call) => call.method == 'cancelImport'),
          hasLength(2),
        );
      },
    );

    test('clears the active token after a successful pick', () async {
      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        methodCalls.add(call);
        if (call.method == 'pickAudio') {
          return <String, Object?>{
            'files': [
              <String, Object?>{
                'token': 'tok-done',
                'name': 'a.mp3',
                'stagedPath': '/cache/a.audio',
                'sizeBytes': 1,
              },
            ],
            'rejected': <Object?>[],
            'cancelled': false,
          };
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      final outcome = await picker.pickAudio();
      expect(outcome.files.single.token, 'tok-done');

      await picker.cancelCurrent();

      expect(
        methodCalls.where((call) => call.method == 'cancelImport'),
        isEmpty,
      );
    });

    test('clears the active token after a failed pick', () async {
      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        methodCalls.add(call);
        if (call.method == 'pickAudio') {
          throw PlatformException(code: 'PICKER_BUSY');
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      await expectLater(picker.pickAudio(), throwsA(isA<PlatformException>()));
      await picker.cancelCurrent();

      expect(
        methodCalls.where((call) => call.method == 'cancelImport'),
        isEmpty,
      );
    });

    test(
      'a new pick uses a fresh client token and cancels that token',
      () async {
        final methodCalls = <MethodCall>[];
        final pickTokens = <String>[];
        final secondPick = Completer<Object?>();
        var pickCount = 0;
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          methodCalls.add(call);
          if (call.method == 'pickAudio') {
            pickCount++;
            pickTokens.add((call.arguments as Map)['token'] as String);
            if (pickCount == 1) {
              return <String, Object?>{
                'files': <Object?>[],
                'rejected': <Object?>[],
                'cancelled': false,
              };
            }
            return secondPick.future;
          }
          return null;
        });

        final picker = AndroidMusicPicker();
        await picker.pickAudio();
        final secondFuture = picker.pickAudio();
        await _waitFor(() => pickTokens.length == 2);

        expect(pickTokens[0], isNotEmpty);
        expect(pickTokens[1], isNotEmpty);
        expect(pickTokens[1], isNot(pickTokens[0]));

        await picker.cancelCurrent();
        final cancelCalls = methodCalls
            .where((call) => call.method == 'cancelImport')
            .toList();
        expect(cancelCalls, hasLength(1));
        expect((cancelCalls.single.arguments as Map)['token'], pickTokens[1]);

        secondPick.complete(<String, Object?>{
          'files': <Object?>[],
          'rejected': <Object?>[],
          'cancelled': true,
        });
        final outcome = await secondFuture;
        expect(outcome.cancelled, isTrue);
      },
    );

    test('swallows channel errors from cancelImport', () async {
      final pending = Completer<Object?>();
      var cancelInvoked = 0;
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        if (call.method == 'pickAudio') return pending.future;
        if (call.method == 'cancelImport') {
          cancelInvoked++;
          throw PlatformException(code: 'CANCEL_FAILED');
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      final pickFuture = picker.pickAudio();
      await _settle();
      await expectLater(picker.cancelCurrent(), completes);
      expect(cancelInvoked, 1);

      pending.complete(<String, Object?>{
        'files': <Object?>[],
        'rejected': <Object?>[],
        'cancelled': true,
      });
      await pickFuture;
    });

    test('is a no-op when no pick is active', () async {
      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        methodCalls.add(call);
        return null;
      });

      final picker = AndroidMusicPicker();
      await picker.cancelCurrent();
      await _settle();

      expect(
        methodCalls.where((call) => call.method == 'cancelImport'),
        isEmpty,
      );
    });
  });

  group('AndroidMusicPicker.discardStaged', () {
    test('sends the staged token list', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'discardStaged') return 2;
        return null;
      });

      final picker = AndroidMusicPicker();
      await picker.discardStaged(const [
        MusicPickedFile(
          token: 't1',
          name: 'a.mp3',
          stagedPath: '/cache/t1.audio',
          sizeBytes: 1,
        ),
        MusicPickedFile(
          token: 't2',
          name: 'b.flac',
          stagedPath: '/cache/t2.audio',
          sizeBytes: 2,
        ),
      ]);

      final discard = calls.where((call) => call.method == 'discardStaged');
      expect(discard, hasLength(1));
      final args = discard.single.arguments as Map;
      expect(args['tokens'], <String>['t1', 't2']);
    });

    test('deduplicates repeated tokens while preserving order', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        return 0;
      });

      await AndroidMusicPicker().discardStaged(const [
        MusicPickedFile(
          token: 't1',
          name: 'a.mp3',
          stagedPath: '/cache/a.audio',
          sizeBytes: 1,
        ),
        MusicPickedFile(
          token: 't1',
          name: 'b.mp3',
          stagedPath: '/cache/b.audio',
          sizeBytes: 2,
        ),
        MusicPickedFile(
          token: 't2',
          name: 'c.flac',
          stagedPath: '/cache/c.audio',
          sizeBytes: 3,
        ),
      ]);

      expect(calls, hasLength(1));
      expect((calls.single.arguments as Map)['tokens'], <String>['t1', 't2']);
    });

    test(
      'skips empty tokens and avoids the channel when none remain',
      () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          calls.add(call);
          return 0;
        });

        final picker = AndroidMusicPicker();
        await picker.discardStaged(const [
          MusicPickedFile(
            token: '',
            name: 'local.mp3',
            stagedPath: '/music/local.mp3',
            sizeBytes: 3,
          ),
        ]);
        expect(calls, isEmpty);

        await picker.discardStaged(const [
          MusicPickedFile(
            token: '',
            name: 'local.mp3',
            stagedPath: '/music/local.mp3',
            sizeBytes: 3,
          ),
          MusicPickedFile(
            token: 't3',
            name: 'b.flac',
            stagedPath: '/cache/t3.audio',
            sizeBytes: 4,
          ),
        ]);
        expect(calls, hasLength(1));
        expect((calls.single.arguments as Map)['tokens'], <String>['t3']);
      },
    );

    test('swallows PlatformException from the channel', () async {
      var invoked = 0;
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        if (call.method == 'discardStaged') {
          invoked++;
          throw PlatformException(code: 'DISCARD_FAILED', message: 'boom');
        }
        return null;
      });

      final picker = AndroidMusicPicker();
      await expectLater(
        picker.discardStaged(const [
          MusicPickedFile(
            token: 't1',
            name: 'a.mp3',
            stagedPath: '/cache/t1.audio',
            sizeBytes: 1,
          ),
        ]),
        completes,
      );
      expect(invoked, 1);
    });

    test('an empty list is harmless', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        throw StateError('no channel call expected');
      });

      await expectLater(
        AndroidMusicPicker().discardStaged(const []),
        completes,
      );
    });
  });

  group('AndroidMusicPicker.progress stream', () {
    test('maps native copy events onto MusicImportProgress', () async {
      final listenCalled = Completer<void>();
      messenger.setMockMethodCallHandler(_eventChannel, (call) async {
        eventChannelCalls.add(call);
        if (call.method == 'listen' && !listenCalled.isCompleted) {
          listenCalled.complete();
        }
        return null;
      });

      final pending = Completer<Object?>();
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        if (call.method == 'pickAudio') return pending.future;
        return null;
      });

      final picker = AndroidMusicPicker();
      final events = <MusicImportProgress>[];
      final subscription = picker.progress.listen(events.add);
      addTearDown(subscription.cancel);

      final pickFuture = picker.pickAudio();
      await listenCalled.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () =>
            fail('picker never subscribed to the progress channel'),
      );

      // First event: copying with a known total.
      await pushProgressEvent(<String, Object?>{
        'token': 'tok-1',
        'seq': 0,
        'copiedBytes': 2048,
        'totalBytes': 4096,
        'fileIndex': 0,
        'fileCount': 2,
        'done': false,
      });
      await _waitFor(() => events.isNotEmpty, reason: 'no progress event');
      final copying = events.last;
      expect(copying.stage, MusicImportStage.copying);
      expect(copying.copiedBytes, 2048);
      expect(copying.totalBytes, 4096);
      expect(copying.done, 0);
      expect(copying.total, 2);
      expect(copying.fraction, 0.5);

      // Second event: negative bytes / unknown total are clamped.
      await pushProgressEvent(<String, Object?>{
        'token': 'tok-1',
        'seq': 1,
        'copiedBytes': -50,
        'totalBytes': -1,
        'fileIndex': 1,
        'fileCount': 2,
        'done': false,
      });
      await _waitFor(() => events.length >= 2, reason: 'no second event');
      final unknownTotal = events.last;
      expect(unknownTotal.stage, MusicImportStage.copying);
      expect(unknownTotal.copiedBytes, 0);
      expect(unknownTotal.totalBytes, 0);
      expect(unknownTotal.done, 1);
      expect(unknownTotal.total, 2);
      expect(unknownTotal.fraction, isNull);

      // Third event: done flips to the importing stage.
      await pushProgressEvent(<String, Object?>{
        'token': 'tok-1',
        'seq': 2,
        'copiedBytes': 4096,
        'totalBytes': 4096,
        'fileIndex': 1,
        'fileCount': 2,
        'done': true,
      });
      await _waitFor(() => events.length >= 3, reason: 'no done event');
      final finished = events.last;
      expect(finished.stage, MusicImportStage.importing);
      expect(finished.done, 1);
      expect(finished.total, 2);
      expect(finished.copiedBytes, 4096);
      expect(finished.totalBytes, 4096);
      expect(finished.fraction, 1.0);

      // Fourth event: done with unknown totals uses files for the fraction.
      await pushProgressEvent(<String, Object?>{
        'token': 'tok-1',
        'seq': 3,
        'copiedBytes': 0,
        'totalBytes': -1,
        'fileIndex': 2,
        'fileCount': 4,
        'done': true,
      });
      await _waitFor(() => events.length >= 4, reason: 'no fourth event');
      final filesOnly = events.last;
      expect(filesOnly.stage, MusicImportStage.importing);
      expect(filesOnly.done, 2);
      expect(filesOnly.total, 4);
      expect(filesOnly.totalBytes, 0);
      expect(filesOnly.fraction, 0.5);

      pending.complete(<String, Object?>{
        'files': <Object?>[],
        'rejected': <Object?>[],
        'cancelled': false,
      });
      final outcome = await pickFuture;
      expect(outcome.cancelled, isFalse);
      await subscription.cancel();
      await _settle();
    });

    test('non-map and malformed events are handled safely', () async {
      final pending = Completer<Object?>();
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        if (call.method == 'pickAudio') return pending.future;
        return null;
      });

      final picker = AndroidMusicPicker();
      final events = <MusicImportProgress>[];
      final subscription = picker.progress.listen(events.add);
      addTearDown(subscription.cancel);

      final pickFuture = picker.pickAudio();
      await _waitFor(
        () => eventChannelCalls.any((call) => call.method == 'listen'),
        reason: 'picker never subscribed to the progress channel',
      );

      // Non-map payloads are ignored entirely.
      await pushProgressEvent('not-a-map');
      await _settle(10);
      expect(events, isEmpty);

      // Wrong scalar types fall back to safe defaults.
      await pushProgressEvent(<String, Object?>{
        'token': 'tok-1',
        'seq': 0,
        'copiedBytes': 'bad',
        'totalBytes': null,
      });
      await _waitFor(() => events.isNotEmpty, reason: 'no fallback event');
      final fallback = events.single;
      expect(fallback.stage, MusicImportStage.copying);
      expect(fallback.copiedBytes, 0);
      expect(fallback.totalBytes, 0);
      expect(fallback.done, 0);
      expect(fallback.total, 0);
      expect(fallback.fraction, isNull);

      pending.complete(<String, Object?>{
        'files': <Object?>[],
        'rejected': <Object?>[],
        'cancelled': false,
      });
      await pickFuture;
      await subscription.cancel();
      await _settle();
    });

    test(
      'stops listening to the event channel when the last listener leaves',
      () async {
        final picker = AndroidMusicPicker();
        final subscription = picker.progress.listen((_) {});
        await _waitFor(
          () => eventChannelCalls.any((call) => call.method == 'listen'),
        );
        await subscription.cancel();
        await _waitFor(
          () => eventChannelCalls.any((call) => call.method == 'cancel'),
          reason: 'cancelling the last listener should cancel the EventChannel',
        );
      },
    );
  });

  group('mergeImportProgress', () {
    MusicImportProgress copyAt(double ratio, {int done = 0, int total = 0}) =>
        MusicImportProgress(
          copiedBytes: (ratio * 100).round(),
          totalBytes: 100,
          done: done,
          total: total,
          stage: MusicImportStage.copying,
        );

    double fractionOf(MusicImportProgress progress) => progress.fraction!;

    test('copy-only progress fills the first 60 percent', () {
      final start = mergeImportProgress(copy: copyAt(0, done: 0, total: 2));
      expect(start.copiedBytes, 0);
      expect(start.totalBytes, 10000);
      expect(start.fraction, 0.0);
      expect(start.stage, MusicImportStage.copying);
      expect(start.done, 0);
      expect(start.total, 2);

      // 第 1 个文件完成（done=1，当前文件字节 100%）→ 2 个文件里的 50%。
      final half = mergeImportProgress(copy: copyAt(1, done: 1, total: 2));
      expect(half.copiedBytes, 6000);
      expect(half.totalBytes, 10000);
      expect(fractionOf(half), closeTo(0.6, 1e-9));
      expect(half.stage, MusicImportStage.copying);
      expect(half.done, 1);
      expect(half.total, 2);

      // 第二个文件刚开始时，进度不能退回到接近 0%。
      final nextFile = mergeImportProgress(
        copy: copyAt(0.01, done: 1, total: 2),
      );
      expect(fractionOf(nextFile), greaterThanOrEqualTo(0.3));

      final done = mergeImportProgress(
        copy: const MusicImportProgress(stage: MusicImportStage.done),
      );
      expect(done.copiedBytes, 6000);
      expect(done.totalBytes, 10000);
      expect(fractionOf(done), closeTo(0.6, 1e-9));
      expect(done.stage, MusicImportStage.done);
    });

    test(
      'copy phase treats idle as copying and is indeterminate without bytes',
      () {
        final idle = mergeImportProgress(copy: const MusicImportProgress());
        expect(idle.stage, MusicImportStage.copying);
        expect(idle.fraction, isNull);
        expect(idle.copiedBytes, 0);
        expect(idle.totalBytes, 0);

        final unknown = mergeImportProgress(
          copy: const MusicImportProgress(
            copiedBytes: 10,
            done: 1,
            total: 3,
            stage: MusicImportStage.copying,
          ),
        );
        expect(unknown.stage, MusicImportStage.copying);
        expect(unknown.fraction, isNull);
        expect(unknown.copiedBytes, 0);
        expect(unknown.totalBytes, 0);
        expect(unknown.done, 1);
        expect(unknown.total, 3);
      },
    );

    test('store phase fills the last 40 percent and marks done', () {
      final start = mergeImportProgress(
        copy: copyAt(1, done: 1, total: 1),
        store: const MusicImportProgress(
          done: 0,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      expect(start.copiedBytes, 6000);
      expect(start.totalBytes, 10000);
      expect(fractionOf(start), closeTo(0.6, 1e-9));
      expect(start.stage, MusicImportStage.importing);
      expect(start.done, 0);
      expect(start.total, 4);

      final half = mergeImportProgress(
        copy: copyAt(0.2),
        store: const MusicImportProgress(
          done: 2,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      expect(half.copiedBytes, 8000);
      expect(fractionOf(half), closeTo(0.8, 1e-9));
      expect(half.stage, MusicImportStage.importing);

      final clamped = mergeImportProgress(
        copy: copyAt(0.2),
        store: const MusicImportProgress(
          done: 5,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      expect(clamped.copiedBytes, 10000);
      expect(fractionOf(clamped), 1.0);

      final full = mergeImportProgress(
        copy: copyAt(0.2),
        store: const MusicImportProgress(
          done: 4,
          total: 4,
          stage: MusicImportStage.done,
        ),
      );
      expect(full.copiedBytes, 10000);
      expect(full.totalBytes, 10000);
      expect(full.fraction, 1.0);
      expect(full.stage, MusicImportStage.done);
      expect(full.done, 4);
      expect(full.total, 4);
    });

    test('store phase treats idle as importing and handles byte progress', () {
      final idleWithCounts = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(done: 1, total: 2),
      );
      expect(idleWithCounts.stage, MusicImportStage.importing);
      expect(idleWithCounts.copiedBytes, 8000);
      expect(fractionOf(idleWithCounts), closeTo(0.8, 1e-9));

      final bytes = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(
          copiedBytes: 50,
          totalBytes: 100,
          stage: MusicImportStage.importing,
        ),
      );
      expect(bytes.copiedBytes, 8000);
      expect(fractionOf(bytes), closeTo(0.8, 1e-9));

      final indeterminate = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(),
      );
      expect(indeterminate.stage, MusicImportStage.importing);
      expect(indeterminate.fraction, isNull);
      expect(indeterminate.copiedBytes, 0);
      expect(indeterminate.totalBytes, 0);
    });

    test('store byte progress within the current file advances the phase', () {
      final quarter = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(
          copiedBytes: 50,
          totalBytes: 100,
          done: 1,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      // phase = (1 + 0.5) / 4 = 0.375 → 0.6 + 0.375 * 0.4 = 0.75.
      expect(quarter.copiedBytes, 7500);
      expect(fractionOf(quarter), closeTo(0.75, 1e-9));
      expect(quarter.stage, MusicImportStage.importing);
      expect(quarter.done, 1);
      expect(quarter.total, 4);

      final completeFile = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(
          copiedBytes: 100,
          totalBytes: 100,
          done: 1,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      // phase = (1 + 1) / 4 = 0.5 → 0.6 + 0.5 * 0.4 = 0.8.
      expect(completeFile.copiedBytes, 8000);
      expect(fractionOf(completeFile), closeTo(0.8, 1e-9));

      final clamped = mergeImportProgress(
        copy: copyAt(1),
        store: const MusicImportProgress(
          copiedBytes: 250,
          totalBytes: 100,
          done: 1,
          total: 4,
          stage: MusicImportStage.importing,
        ),
      );
      expect(clamped.copiedBytes, 8000);
      expect(fractionOf(clamped), closeTo(0.8, 1e-9));
    });

    test('combined progress is monotonic from copy through store', () {
      final fractions = <double>[];
      for (final ratio in <double>[0, 0.25, 0.5, 0.75, 1]) {
        final merged = mergeImportProgress(copy: copyAt(ratio));
        fractions.add(fractionOf(merged));
      }
      expect(fractions.first, 0.0);
      expect(fractions.last, closeTo(0.6, 1e-9));
      for (var i = 1; i < fractions.length; i++) {
        expect(fractions[i], greaterThanOrEqualTo(fractions[i - 1]));
      }

      final copyDone = copyAt(1);
      for (var done = 0; done <= 4; done++) {
        final merged = mergeImportProgress(
          copy: copyDone,
          store: MusicImportProgress(
            done: done,
            total: 4,
            stage: MusicImportStage.importing,
          ),
        );
        fractions.add(fractionOf(merged));
      }
      final finalMerged = mergeImportProgress(
        copy: copyDone,
        store: const MusicImportProgress(
          done: 4,
          total: 4,
          stage: MusicImportStage.done,
        ),
      );
      fractions.add(fractionOf(finalMerged));
      expect(fractions.last, 1.0);
      for (var i = 1; i < fractions.length; i++) {
        expect(fractions[i], greaterThanOrEqualTo(fractions[i - 1]));
      }
    });
  });

  group('MusicPicker.forPlatform', () {
    test('returns AndroidMusicPicker on Android', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final picker = MusicPicker.forPlatform();
      expect(picker, isA<AndroidMusicPicker>());
    });

    test('returns FileSelectorMusicPicker on Windows and other platforms', () {
      for (final platform in [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.iOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        final picker = MusicPicker.forPlatform();
        expect(
          picker,
          isA<FileSelectorMusicPicker>(),
          reason: 'expected file_selector picker on $platform',
        );
      }
    });

    test('routes Android through injected method and event channels', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const customMethod = MethodChannel('test/music_library_custom');
      const customEvent = EventChannel('test/music_library_custom/progress');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(customMethod, (call) async {
        calls.add(call);
        if (call.method == 'pickAudio') {
          return <String, Object?>{
            'files': <Object?>[],
            'rejected': <Object?>[],
            'cancelled': false,
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(customMethod, null));

      final picker = MusicPicker.forPlatform(
        methodChannel: customMethod,
        eventChannel: customEvent,
      );
      expect(picker, isA<AndroidMusicPicker>());
      final outcome = await picker.pickAudio();
      expect(calls.single.method, 'pickAudio');
      expect(outcome.cancelled, isFalse);
    });
  });

  group('FileSelectorMusicPicker', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fqapp-music-picker-');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    File writeAudio(String name, List<int> bytes) {
      final file = File(p.join(tempDir.path, name));
      file.writeAsBytesSync(bytes, flush: true);
      return file;
    }

    test(
      'filters unsupported names, reports progress and keeps originals',
      () async {
        final flac = writeAudio('晴天.FLAC', List<int>.filled(11, 1));
        final mp3 = writeAudio('夜曲.MP3', List<int>.filled(7, 2));
        final ape = writeAudio('sample.ape', List<int>.filled(5, 3));
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
          calls.add(call);
          if (call.method == 'openFile') {
            return <String>[flac.path, ape.path, mp3.path];
          }
          return null;
        });

        final picker = FileSelectorMusicPicker();
        final progress = <MusicImportProgress>[];
        final subscription = picker.progress.listen(progress.add);
        addTearDown(subscription.cancel);

        final outcome = await picker.pickAudio(chooserTitle: '导入');
        await _settle();

        expect(calls, hasLength(1));
        expect(calls.single.method, 'openFile');
        final args = calls.single.arguments as Map;
        expect(args['multiple'], isTrue);
        expect(args['confirmButtonText'], '导入');
        final groups = args['acceptedTypeGroups'] as List;
        expect(groups, hasLength(1));
        final group = groups.single as Map;
        expect(group['label'], '导入');
        // 选择器过滤保留原始白名单（含 oga），落盘时才规范化扩展名。
        expect(
          group['extensions'],
          unorderedEquals(kSupportedAudioExtensions.toList()),
        );
        expect(group['mimeTypes'], <String>['audio/*']);
        expect(group['uniformTypeIdentifiers'], <String>['public.audio']);

        expect(outcome.cancelled, isFalse);
        expect(outcome.files, hasLength(2));
        expect(outcome.files.map((file) => file.name), ['晴天.FLAC', '夜曲.MP3']);
        expect(p.equals(outcome.files[0].stagedPath, flac.path), isTrue);
        expect(outcome.files[0].sizeBytes, 11);
        expect(p.equals(outcome.files[1].stagedPath, mp3.path), isTrue);
        expect(outcome.files[1].sizeBytes, 7);
        for (final file in outcome.files) {
          expect(file.token, '');
          expect(file.mime, '');
        }

        expect(outcome.rejected, hasLength(1));
        expect(outcome.rejected.single.name, 'sample.ape');
        expect(outcome.rejected.single.reason, 'unsupported');

        // File-granularity progress covers every picked entry in order.
        expect(progress, hasLength(3));
        expect(
          progress.map((event) => event.stage),
          everyElement(MusicImportStage.importing),
        );
        expect(progress.map((event) => event.done), [1, 2, 3]);
        expect(progress.map((event) => event.total), [3, 3, 3]);
        expect(progress.map((event) => event.totalBytes), everyElement(0));
        expect(progress.last.fraction, 1.0);

        // Discarding staged files must never delete the user's originals.
        await picker.discardStaged(outcome.files);
        await _settle();
        expect(flac.existsSync(), isTrue);
        expect(mp3.existsSync(), isTrue);
        expect(ape.existsSync(), isTrue);
        expect(calls, hasLength(1));
        await subscription.cancel();
      },
    );

    test(
      'empty selection maps to a cancelled outcome with default label',
      () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
          calls.add(call);
          return <String>[];
        });

        final picker = FileSelectorMusicPicker();
        final progress = <MusicImportProgress>[];
        final subscription = picker.progress.listen(progress.add);
        addTearDown(subscription.cancel);

        final outcome = await picker.pickAudio();
        await _settle();

        expect(outcome.files, isEmpty);
        expect(outcome.rejected, isEmpty);
        expect(outcome.cancelled, isTrue);
        expect(progress, isEmpty);
        final args = calls.single.arguments as Map;
        expect(args['confirmButtonText'], isNull);
        final group = (args['acceptedTypeGroups'] as List).single as Map;
        expect(group['label'], '音频');
        await subscription.cancel();
        await _settle();
      },
    );

    test('cancelCurrent is a safe no-op', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        calls.add(call);
        return <String>[];
      });

      final picker = FileSelectorMusicPicker();
      await expectLater(picker.cancelCurrent(), completes);
      await _settle();
      expect(calls, isEmpty);
    });

    test('propagates picker errors from file_selector', () async {
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        throw PlatformException(code: 'picker_unavailable');
      });

      await expectLater(
        FileSelectorMusicPicker().pickAudio(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'picker_unavailable',
          ),
        ),
      );
    });

    test(
      'pickLyrics reads a picked .lrc file with its name and bytes',
      () async {
        final content = utf8.encode('[00:00.00]故事的小黄花\n[00:05.00]从出生那年就飘着\n');
        final lyrics = writeAudio('晴天.lrc', content);
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
          calls.add(call);
          if (call.method == 'openFile') return <String>[lyrics.path];
          return null;
        });

        final pick = await FileSelectorMusicPicker().pickLyrics(
          chooserTitle: '导入歌词',
        );

        expect(calls, hasLength(1));
        expect(calls.single.method, 'openFile');
        final args = calls.single.arguments as Map;
        expect(args['multiple'], isFalse);
        final groups = args['acceptedTypeGroups'] as List;
        expect(groups, hasLength(1));
        final group = groups.single as Map;
        expect(group['label'], '导入歌词');
        expect(group['extensions'], <String>['lrc', 'txt']);
        expect(group['mimeTypes'], isNull);
        expect(group['uniformTypeIdentifiers'], <String>['public.plain-text']);
        expect(args['confirmButtonText'], '导入歌词');

        expect(pick, isNotNull);
        expect(pick!.name, '晴天.lrc');
        expect(pick.bytes, isA<Uint8List>());
        expect(pick.bytes, content);
      },
    );

    test('pickLyrics returns null when the chooser is cancelled', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        calls.add(call);
        return null;
      });

      final pick = await FileSelectorMusicPicker().pickLyrics();

      expect(pick, isNull);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'openFile');
      final args = calls.single.arguments as Map;
      expect(args['confirmButtonText'], isNull);
      final group = (args['acceptedTypeGroups'] as List).single as Map;
      expect(group['label'], 'Lyrics');
      expect(group['extensions'], <String>['lrc', 'txt']);
      expect(group['uniformTypeIdentifiers'], <String>['public.plain-text']);
    });

    test('pickLyrics accepts a file exactly at the 512 KiB boundary', () async {
      final content = List<int>.filled(512 * 1024, 65);
      final lyrics = writeAudio('max.txt', content);
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        return <String>[lyrics.path];
      });

      final pick = await FileSelectorMusicPicker().pickLyrics();

      expect(pick, isNotNull);
      expect(pick!.name, 'max.txt');
      expect(pick.bytes, hasLength(512 * 1024));
      expect(pick.bytes.first, 65);
      expect(pick.bytes.last, 65);
    });

    test('pickLyrics rejects files larger than 512 KiB', () async {
      final content = List<int>.filled(512 * 1024 + 1, 65);
      final lyrics = writeAudio('too_big.lrc', content);
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        return <String>[lyrics.path];
      });

      await expectLater(
        FileSelectorMusicPicker().pickLyrics(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'LYRICS_TOO_LARGE',
          ),
        ),
      );
    });

    test('pickLyrics wraps unreadable files as READ_FAILED', () async {
      final missing = p.join(tempDir.path, 'missing.lrc');
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        return <String>[missing];
      });

      Object? caught;
      try {
        await FileSelectorMusicPicker().pickLyrics();
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<PlatformException>());
      final exception = caught! as PlatformException;
      expect(exception.code, 'READ_FAILED');
      expect(exception.message, isNotNull);
      expect(exception.message, isNotEmpty);
    });

    test(
      'pickLyrics maps file_selector channel errors to READ_FAILED',
      () async {
        messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
          throw PlatformException(code: 'picker_unavailable', message: 'boom');
        });

        await expectLater(
          FileSelectorMusicPicker().pickLyrics(),
          throwsA(
            isA<PlatformException>()
                .having((error) => error.code, 'code', 'READ_FAILED')
                .having((error) => error.message, 'message', 'boom'),
          ),
        );
      },
    );

    test(
      'pickLyrics maps ArgumentError from openFile to READ_FAILED',
      () async {
        final original = FileSelectorPlatform.instance;
        final fake = _FakeFileSelectorPlatform(
          () async => throw ArgumentError('type group needs a filter'),
        );
        FileSelectorPlatform.instance = fake;
        addTearDown(() => FileSelectorPlatform.instance = original);

        Object? caught;
        try {
          await FileSelectorMusicPicker().pickLyrics();
        } catch (error) {
          caught = error;
        }

        expect(fake.openFileCalls, 1);
        expect(caught, isA<PlatformException>());
        final exception = caught! as PlatformException;
        expect(exception.code, 'READ_FAILED');
        expect(exception.message, contains('type group needs a filter'));
      },
    );

    test(
      'pickLyrics falls back to lyrics.lrc when XFile.name is empty',
      () async {
        final original = FileSelectorPlatform.instance;
        final fake = _FakeFileSelectorPlatform(
          () async => XFile.fromData(
            Uint8List.fromList(<int>[91, 48, 48, 93]),
            name: '',
          ),
        );
        FileSelectorPlatform.instance = fake;
        addTearDown(() => FileSelectorPlatform.instance = original);

        final pick = await FileSelectorMusicPicker().pickLyrics();

        expect(fake.openFileCalls, 1);
        expect(pick, isNotNull);
        expect(pick!.name, 'lyrics.lrc');
        expect(pick.bytes, <int>[91, 48, 48, 93]);
      },
    );
  });

  group('MusicImagePick / MusicImagePicker.forPlatform', () {
    test('MusicImagePick exposes name and bytes', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3]);
      final pick = MusicImagePick(name: 'cover.png', bytes: bytes);
      expect(pick.name, 'cover.png');
      expect(pick.bytes, same(bytes));
      expect(kMaxMusicImageBytes, 8 * 1024 * 1024);
    });

    test('forPlatform returns AndroidMusicImagePicker on Android', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(MusicImagePicker.forPlatform(), isA<AndroidMusicImagePicker>());
    });

    test(
      'forPlatform returns FileSelectorMusicImagePicker on other platforms',
      () {
        for (final platform in [
          TargetPlatform.windows,
          TargetPlatform.macOS,
          TargetPlatform.linux,
          TargetPlatform.iOS,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          expect(
            MusicImagePicker.forPlatform(),
            isA<FileSelectorMusicImagePicker>(),
            reason: 'expected file_selector image picker on $platform',
          );
        }
      },
    );

    test('forPlatform honors debugForPlatformOverride', () {
      final fake = _FakeMusicImagePicker();
      MusicImagePicker.debugForPlatformOverride = fake;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(MusicImagePicker.forPlatform(), same(fake));
    });

    test(
      'forPlatform routes Android through an injected method channel',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        const customChannel = MethodChannel('test/music_image_custom');
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(customChannel, (call) async {
          calls.add(call);
          if (call.method == 'pickImage') {
            return <String, Object?>{
              'name': 'bg.jpg',
              'bytes': <int>[1, 2],
            };
          }
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(customChannel, null),
        );

        final picker = MusicImagePicker.forPlatform(
          methodChannel: customChannel,
        );
        expect(picker, isA<AndroidMusicImagePicker>());
        final pick = await picker.pickImage(chooserTitle: '选择背景');
        expect(calls.single.method, 'pickImage');
        expect(pick, isNotNull);
        expect(pick!.name, 'bg.jpg');
        expect(pick.bytes, <int>[1, 2]);
      },
    );
  });

  group('AndroidMusicImagePicker.pickImage', () {
    test('parses name and bytes with method and args', () async {
      final calls = <MethodCall>[];
      final expectedBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 0, 255]);
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickImage') {
          return <String, Object?>{'name': '背景.png', 'bytes': expectedBytes};
        }
        return null;
      });

      final pick = await AndroidMusicImagePicker().pickImage(
        chooserTitle: '选择背景',
      );

      expect(calls, hasLength(1));
      expect(calls.single.method, 'pickImage');
      final args = calls.single.arguments as Map;
      expect(args.keys, <String>['chooserTitle']);
      expect(args['chooserTitle'], '选择背景');
      expect(eventChannelCalls, isEmpty);

      expect(pick, isNotNull);
      expect(pick!.name, '背景.png');
      expect(pick.bytes, isA<Uint8List>());
      expect(pick.bytes, expectedBytes);
    });

    test('omitted chooser title is sent as a null argument', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        return <String, Object?>{
          'name': 'a.webp',
          'bytes': <int>[7],
        };
      });

      final pick = await AndroidMusicImagePicker().pickImage();

      final args = calls.single.arguments as Map;
      expect(calls.single.method, 'pickImage');
      expect(args.containsKey('chooserTitle'), isTrue);
      expect(args['chooserTitle'], isNull);
      expect(pick!.name, 'a.webp');
      expect(pick.bytes, <int>[7]);
    });

    test('accepts plain integer lists and ByteData payloads', () async {
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{
          'name': 'list.jpg',
          'bytes': <int>[1, 2, 3],
        };
      });
      final fromList = await AndroidMusicImagePicker().pickImage();
      expect(fromList, isNotNull);
      expect(fromList!.bytes, <int>[1, 2, 3]);

      final raw = Uint8List.fromList(<int>[9, 1, 2, 250, 9]);
      final view = ByteData.sublistView(raw, 1, 4);
      final channel = _StubMethodChannel(
        (call) async => <String, Object?>{'name': 'data.png', 'bytes': view},
      );
      final fromByteData = await AndroidMusicImagePicker(
        methodChannel: channel,
      ).pickImage();
      expect(channel.calls.single.method, 'pickImage');
      expect(fromByteData, isNotNull);
      expect(fromByteData!.name, 'data.png');
      expect(fromByteData.bytes, <int>[1, 2, 250]);
    });

    test('copies Uint8List bytes so later mutations cannot leak', () async {
      final source = Uint8List.fromList(<int>[4, 5, 6]);
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        return <String, Object?>{'name': 'copy.jpg', 'bytes': source};
      });

      final pick = await AndroidMusicImagePicker().pickImage();

      expect(pick, isNotNull);
      expect(pick!.bytes, <int>[4, 5, 6]);
      expect(identical(pick.bytes, source), isFalse);
      source[0] = 99;
      expect(pick.bytes, <int>[4, 5, 6]);
    });

    test('defaults missing or blank names to image.jpg', () async {
      for (final rawName in <Object?>[null, '', '   ', 123, true]) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          return <String, Object?>{
            'name': rawName,
            'bytes': <int>[1, 2],
          };
        });

        final pick = await AndroidMusicImagePicker().pickImage();

        expect(pick, isNotNull, reason: '$rawName');
        expect(pick!.name, 'image.jpg', reason: '$rawName');
        expect(pick.bytes, <int>[1, 2], reason: '$rawName');
      }
    });

    test('null or non-map channel results map to a cancelled pick', () async {
      for (final result in <Object?>[
        null,
        'not-a-map',
        42,
        <int>[1, 2],
      ]) {
        messenger.setMockMethodCallHandler(
          _methodChannel,
          (call) async => result,
        );

        final pick = await AndroidMusicImagePicker().pickImage();

        expect(pick, isNull, reason: '$result');
      }
    });

    test('empty or malformed bytes throw READ_FAILED', () async {
      for (final rawBytes in <Object?>[
        <int>[],
        null,
        'not-bytes',
        42,
        <Object?>[1, -1, 3],
        <Object?>[1, 256],
      ]) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          return <String, Object?>{'name': 'x.jpg', 'bytes': rawBytes};
        });

        Object? caught;
        try {
          await AndroidMusicImagePicker().pickImage();
        } catch (error) {
          caught = error;
        }

        expect(caught, isA<PlatformException>(), reason: '$rawBytes');
        expect(
          (caught! as PlatformException).code,
          'READ_FAILED',
          reason: '$rawBytes',
        );
      }
    });

    test('propagates PlatformException codes from the native picker', () async {
      const codes = <String>[
        'IMAGE_TOO_LARGE',
        'READ_FAILED',
        'PICKER_BUSY',
        'NO_ACTIVITY',
        'PICKER_UNAVAILABLE',
      ];
      for (final code in codes) {
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          throw PlatformException(code: code, message: 'native failure');
        });

        Object? caught;
        try {
          await AndroidMusicImagePicker().pickImage();
        } catch (error) {
          caught = error;
        }

        expect(caught, isA<PlatformException>(), reason: code);
        final exception = caught! as PlatformException;
        expect(exception.code, code);
        expect(exception.message, 'native failure');
      }
    });

    test('pickImage does not disturb a pending pickAudio token', () async {
      final calls = <MethodCall>[];
      final pendingAudio = Completer<Object?>();
      messenger.setMockMethodCallHandler(_methodChannel, (call) async {
        calls.add(call);
        if (call.method == 'pickAudio') return pendingAudio.future;
        if (call.method == 'pickImage') {
          return <String, Object?>{
            'name': 'bg.png',
            'bytes': <int>[1, 2],
          };
        }
        return null;
      });

      final imagePicker = AndroidMusicImagePicker();
      final audioPicker = AndroidMusicPicker();
      final audioFuture = audioPicker.pickAudio(chooserTitle: '导入音频');
      await _waitFor(
        () => calls.any((call) => call.method == 'pickAudio'),
        reason: 'pickAudio should reach the method channel',
      );
      final audioToken =
          (calls.firstWhere((call) => call.method == 'pickAudio').arguments
              as Map)['token'];
      expect(audioToken, isA<String>());
      expect((audioToken as String), isNotEmpty);

      final imagePick = await imagePicker.pickImage(chooserTitle: '选择背景');
      expect(imagePick, isNotNull);
      expect(imagePick!.name, 'bg.png');
      expect(imagePick.bytes, <int>[1, 2]);

      // cancelCurrent still targets the pending audio pick's token; the image
      // pick carries no cancel token of its own.
      await audioPicker.cancelCurrent();
      final cancelCalls = calls
          .where((call) => call.method == 'cancelImport')
          .toList();
      expect(cancelCalls, hasLength(1));
      expect((cancelCalls.single.arguments as Map)['token'], audioToken);

      pendingAudio.complete(<String, Object?>{
        'files': <Object?>[],
        'rejected': <Object?>[],
        'cancelled': true,
      });
      final outcome = await audioFuture;
      expect(outcome.cancelled, isTrue);
    });

    test(
      'cancelCurrent stays a no-op after a completed pickAudio then pickImage',
      () async {
        final calls = <MethodCall>[];
        final audioTokens = <String>[];
        messenger.setMockMethodCallHandler(_methodChannel, (call) async {
          calls.add(call);
          if (call.method == 'pickAudio') {
            audioTokens.add((call.arguments as Map)['token'] as String);
            return <String, Object?>{
              'files': <Object?>[],
              'rejected': <Object?>[],
              'cancelled': true,
            };
          }
          if (call.method == 'pickImage') {
            return <String, Object?>{
              'name': 'bg.jpg',
              'bytes': <int>[9],
            };
          }
          return null;
        });

        final picker = AndroidMusicPicker();
        final audioOutcome = await picker.pickAudio(chooserTitle: '导入音频');
        expect(audioOutcome.cancelled, isTrue);
        expect(audioTokens, hasLength(1));
        expect(audioTokens.single, isNotEmpty);

        // The settled audio pick cleared its client token; a following image
        // pick on the same channel must neither inherit nor disturb it.
        final image = await AndroidMusicImagePicker().pickImage();
        expect(image, isNotNull);
        expect(image!.name, 'bg.jpg');
        expect(image.bytes, <int>[9]);

        await picker.cancelCurrent();

        expect(calls.map((call) => call.method), <String>[
          'pickAudio',
          'pickImage',
        ]);
        expect(calls.where((call) => call.method == 'cancelImport'), isEmpty);
      },
    );
  });

  group('FileSelectorMusicImagePicker', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fqapp-music-image-');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    File writeImage(String name, List<int> bytes) {
      final file = File(p.join(tempDir.path, name));
      file.writeAsBytesSync(bytes, flush: true);
      return file;
    }

    test('pickImage reads a picked image with its name and bytes', () async {
      final content = <int>[137, 80, 78, 71, 13, 10, 26, 10];
      final image = writeImage('cover.png', content);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        calls.add(call);
        if (call.method == 'openFile') return <String>[image.path];
        return null;
      });

      final pick = await FileSelectorMusicImagePicker().pickImage(
        chooserTitle: '选择背景',
      );

      expect(calls, hasLength(1));
      expect(calls.single.method, 'openFile');
      final args = calls.single.arguments as Map;
      expect(args['multiple'], isFalse);
      final groups = args['acceptedTypeGroups'] as List;
      expect(groups, hasLength(1));
      final group = groups.single as Map;
      expect(group['label'], '选择背景');
      expect(group['extensions'], <String>['jpg', 'jpeg', 'png', 'webp']);
      expect(group['mimeTypes'], isNull);
      expect(group['uniformTypeIdentifiers'], <String>['public.image']);
      expect(args['confirmButtonText'], '选择背景');

      expect(pick, isNotNull);
      expect(pick!.name, 'cover.png');
      expect(pick.bytes, isA<Uint8List>());
      expect(pick.bytes, content);
    });

    test('pickImage returns null on cancel with default Image label', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        calls.add(call);
        return null;
      });

      final pick = await FileSelectorMusicImagePicker().pickImage();

      expect(pick, isNull);
      expect(calls, hasLength(1));
      final args = calls.single.arguments as Map;
      expect(args['confirmButtonText'], isNull);
      final group = (args['acceptedTypeGroups'] as List).single as Map;
      expect(group['label'], 'Image');
      expect(group['extensions'], <String>['jpg', 'jpeg', 'png', 'webp']);
      expect(group['uniformTypeIdentifiers'], <String>['public.image']);
    });

    test('pickImage accepts a file exactly at the 8 MiB boundary', () async {
      final image = writeImage('max.jpg', Uint8List(kMaxMusicImageBytes));
      final original = FileSelectorPlatform.instance;
      final fake = _FakeFileSelectorPlatform(() async => XFile(image.path));
      FileSelectorPlatform.instance = fake;
      addTearDown(() => FileSelectorPlatform.instance = original);

      final pick = await FileSelectorMusicImagePicker().pickImage();

      expect(fake.openFileCalls, 1);
      expect(pick, isNotNull);
      expect(pick!.name, 'max.jpg');
      expect(pick.bytes, hasLength(kMaxMusicImageBytes));
    });

    test('pickImage rejects files larger than 8 MiB', () async {
      final original = FileSelectorPlatform.instance;
      final fake = _FakeFileSelectorPlatform(
        () async => XFile.fromData(
          Uint8List(kMaxMusicImageBytes + 1),
          name: 'too_big.png',
        ),
      );
      FileSelectorPlatform.instance = fake;
      addTearDown(() => FileSelectorPlatform.instance = original);

      await expectLater(
        FileSelectorMusicImagePicker().pickImage(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'IMAGE_TOO_LARGE',
          ),
        ),
      );
    });

    test('pickImage treats empty files as READ_FAILED', () async {
      final original = FileSelectorPlatform.instance;
      final fake = _FakeFileSelectorPlatform(
        () async => XFile.fromData(Uint8List(0), name: 'empty.png'),
      );
      FileSelectorPlatform.instance = fake;
      addTearDown(() => FileSelectorPlatform.instance = original);

      Object? caught;
      try {
        await FileSelectorMusicImagePicker().pickImage();
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<PlatformException>());
      final exception = caught! as PlatformException;
      expect(exception.code, 'READ_FAILED');
      expect(exception.message, isNotNull);
      expect(exception.message, isNotEmpty);
    });

    test('pickImage wraps unreadable files as READ_FAILED', () async {
      final missing = p.join(tempDir.path, 'missing.png');
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        return <String>[missing];
      });

      Object? caught;
      try {
        await FileSelectorMusicImagePicker().pickImage();
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<PlatformException>());
      final exception = caught! as PlatformException;
      expect(exception.code, 'READ_FAILED');
      expect(exception.message, isNotNull);
      expect(exception.message, isNotEmpty);
    });

    test('pickImage maps file_selector errors to READ_FAILED', () async {
      messenger.setMockMethodCallHandler(_fileSelectorChannel, (call) async {
        throw PlatformException(code: 'picker_unavailable', message: 'boom');
      });

      await expectLater(
        FileSelectorMusicImagePicker().pickImage(),
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', 'READ_FAILED')
              .having((error) => error.message, 'message', 'boom'),
        ),
      );
    });

    test('pickImage maps ArgumentError from openFile to READ_FAILED', () async {
      final original = FileSelectorPlatform.instance;
      final fake = _FakeFileSelectorPlatform(
        () async => throw ArgumentError('type group needs a filter'),
      );
      FileSelectorPlatform.instance = fake;
      addTearDown(() => FileSelectorPlatform.instance = original);

      Object? caught;
      try {
        await FileSelectorMusicImagePicker().pickImage();
      } catch (error) {
        caught = error;
      }

      expect(fake.openFileCalls, 1);
      expect(caught, isA<PlatformException>());
      final exception = caught! as PlatformException;
      expect(exception.code, 'READ_FAILED');
      expect(exception.message, contains('type group needs a filter'));
    });

    test(
      'pickImage falls back to image.jpg when XFile.name is empty',
      () async {
        final original = FileSelectorPlatform.instance;
        final fake = _FakeFileSelectorPlatform(
          () async =>
              XFile.fromData(Uint8List.fromList(<int>[1, 2, 3]), name: ''),
        );
        FileSelectorPlatform.instance = fake;
        addTearDown(() => FileSelectorPlatform.instance = original);

        final pick = await FileSelectorMusicImagePicker().pickImage();

        expect(fake.openFileCalls, 1);
        expect(pick, isNotNull);
        expect(pick!.name, 'image.jpg');
        expect(pick.bytes, <int>[1, 2, 3]);
      },
    );
  });
}

class _StubMethodChannel extends MethodChannel {
  _StubMethodChannel(this._onCall) : super('test/lyrics_stub');

  final Future<Object?> Function(MethodCall call) _onCall;
  final List<MethodCall> calls = <MethodCall>[];

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    final call = MethodCall(method, arguments);
    calls.add(call);
    final result = await _onCall(call);
    return result as T?;
  }
}

class _FakeMusicImagePicker implements MusicImagePicker {
  @override
  Future<MusicImagePick?> pickImage({String? chooserTitle}) async => null;
}

class _FakeFileSelectorPlatform extends FileSelectorPlatform {
  _FakeFileSelectorPlatform(this._onOpenFile);

  final Future<XFile?> Function() _onOpenFile;
  int openFileCalls = 0;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) {
    openFileCalls++;
    return _onOpenFile();
  }
}
