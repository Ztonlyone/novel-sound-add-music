import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'package:fqapp/services/music_library_store.dart';
import 'package:fqapp/services/music_player.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/platform_channel.dart';

const _nativeChannel = 'fqapp/native_player';
const _eventsChannel = 'fqapp/native_player/events';

/// Native player ids must be unique for the whole test file: `NativePlayer`
/// retires an id for 30 seconds after dispose and drops events for retired ids.
int _playerIdCounter = 1000;
int _textureIdCounter = 1;

/// One broadcast bus shared by every test: `NativePlayer` keeps a global
/// subscription across tests and never re-subscribes while it is alive.
final _eventBus = StreamController<dynamic>.broadcast(sync: true);

void main() {
  late Directory temp;
  late _NativeHost host;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fqapp-music-player-');
    Hive.init(temp.path);
    await MusicLibraryStore.instance.warmUp();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    host = _NativeHost(_eventBus);
    PlatformChannels.invoke = host.invoke;
    PlatformChannels.events = (name) =>
        name == _eventsChannel ? _eventBus.stream : const Stream.empty();
    PlatformChannels.callbacks.clear();
    NativePlayer.clearRemoteCommandHandler();
  });

  tearDown(() async {
    try {
      // A failed create releases the previous NativePlayer and cancels its
      // periodic state timer, leaving no pending timer behind.
      if (host.createAttempts > 0) {
        host.failCreate = true;
        await MusicPlayer.instance.playQueue([_track(temp, 'cleanup')], 0);
      }
    } finally {
      NativePlayer.clearRemoteCommandHandler();
      PlatformChannels.invoke = null;
      PlatformChannels.events = null;
      PlatformChannels.callbacks.clear();
      debugDefaultTargetPlatformOverride = null;
      await Hive.close();
      try {
        await Hive.deleteBoxFromDisk(MusicLibraryStore.boxName);
      } catch (_) {}
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('an empty queue toggle does nothing and does not touch native channels', () async {
    final player = MusicPlayer.instance;
    final notifications = _recordNotifications();

    expect(player.queue, isEmpty);
    expect(player.current, isNull);
    await player.toggle();
    await player.stopIfTrack('missing');
    await _settle();

    expect(host.calls, isEmpty);
    expect(notifications, isEmpty);
    expect(player.queue, isEmpty);
    expect(player.current, isNull);
    expect(player.playing, isFalse);
  });

  test(
    'restore rebuilds queue and pending position without playing, and toggle loads there',
    () async {
      final player = MusicPlayer.instance;
      final t1 = _track(
        temp,
        't1',
        artist: '歌手',
        durationMs: 180000,
        addedAt: 1,
      );
      final t2 = _track(temp, 't2', durationMs: 200000, addedAt: 2);
      final box = Hive.box<dynamic>(MusicLibraryStore.boxName);
      await box.putAll({
        'track:${t1.id}': t1.toMap(),
        'track:${t2.id}': t2.toMap(),
        'state:playback': {
          'queueIds': ['ghost', t1.id, t2.id, 'ghost-2'],
          'index': 99,
          'positionMs': 13000,
        },
      });
      final notifications = _recordNotifications();

      await player.restore();
      await _settle();

      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.hasPrevious, isTrue);
      expect(player.hasNext, isFalse);
      expect(player.playing, isFalse);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(player.duration, const Duration(milliseconds: 200000));
      expect(notifications, hasLength(1));
      expect(host.calls, isEmpty);

      // Changing the stored state and restoring again is idempotent.
      await box.put('state:playback', {
        'queueIds': [t1.id],
        'index': 0,
        'positionMs': 5000,
      });
      await player.restore();
      await _settle();
      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(notifications, hasLength(1));
      expect(host.calls, isEmpty);

      await player.toggle();
      await _settle();

      final create = host.lastCall('create');
      final args = create.arguments as Map;
      expect(args['cdnUrl'], Uri.file(t2.filePath).toString());
      expect(args['keyHex'], '');
      expect(args['startPositionMs'], 13000);
      expect(args['audioOnly'], isTrue);
      expect(player.queue.map((track) => track.id), [t1.id, t2.id]);
      expect(player.current?.id, t2.id);
      expect(player.playing, isTrue);
      expect(player.position, const Duration(milliseconds: 13000));
      expect(notifications.length, greaterThan(1));
    },
  );

  test(
    'playQueue clamps the index and loads the file URI with an empty key',
    () async {
      final player = MusicPlayer.instance;
      final t0 = _track(temp, 't0', durationMs: 90000, addedAt: 1);
      final t1 = _track(temp, 't1', durationMs: 95000, addedAt: 2);
      final notifications = _recordNotifications();

      await player.playQueue([t0, t1], -7);
      await _settle();

      expect(player.queue.map((track) => track.id), [t0.id, t1.id]);
      expect(player.current?.id, t0.id);
      expect(player.hasPrevious, isFalse);
      expect(player.hasNext, isTrue);
      expect(notifications, isNotEmpty);
      expect(() => player.queue.add(t0), throwsUnsupportedError);
      var args = host.lastCall('create').arguments as Map;
      expect(args['cdnUrl'], Uri.file(t0.filePath).toString());
      expect(args['keyHex'], '');
      expect(args.containsKey('startPositionMs'), isFalse);
      expect(args['audioOnly'], isTrue);
      expect(player.playing, isTrue);

      host.calls.clear();
      notifications.clear();

      await player.playQueue([t0, t1], 99);
      await _settle();

      expect(player.current?.id, t1.id);
      expect(player.hasPrevious, isTrue);
      expect(player.hasNext, isFalse);
      expect(notifications, isNotEmpty);
      final disposeIndex = host.calls.indexWhere(
        (call) => call.method == 'dispose',
      );
      final createIndex = host.calls.indexWhere(
        (call) => call.method == 'create',
      );
      expect(disposeIndex, greaterThanOrEqualTo(0));
      expect(createIndex, greaterThan(disposeIndex));
      args = host.lastCall('create').arguments as Map;
      expect(args['cdnUrl'], Uri.file(t1.filePath).toString());
      expect(args['keyHex'], '');
      expect(args.containsKey('startPositionMs'), isFalse);
    },
  );
}

List<int> _recordNotifications() {
  final notifications = <int>[];
  void listener() => notifications.add(notifications.length + 1);
  MusicPlayer.instance.addListener(listener);
  addTearDown(() => MusicPlayer.instance.removeListener(listener));
  return notifications;
}

MusicTrack _track(
  Directory directory,
  String id, {
  String? title,
  String artist = '',
  String album = '',
  int durationMs = 0,
  int addedAt = 0,
}) {
  final fileName = '$id.mp3';
  return MusicTrack(
    id: id,
    title: title ?? '歌曲$id',
    artist: artist,
    album: album,
    filePath: p.join(directory.path, 'music', fileName),
    sourceName: fileName,
    sizeBytes: 1024,
    addedAt: addedAt,
    durationMs: durationMs,
  );
}

Future<void> _settle() => pumpEventQueue(times: 10);

class _NativeHost {
  _NativeHost(this._events);

  final StreamController<dynamic> _events;
  final List<MethodCall> calls = <MethodCall>[];

  bool failCreate = false;
  bool failPlay = false;
  int createAttempts = 0;
  int? currentPlayerId;
  PlatformException? createError;
  PlatformException? playError;

  Iterable<MethodCall> callsOf(String method) =>
      calls.where((call) => call.method == method);

  MethodCall lastCall(String method) =>
      calls.lastWhere((call) => call.method == method);

  Future<dynamic> invoke(String channel, String method, dynamic args) async {
    final call = MethodCall(method, args);
    calls.add(call);
    if (channel != _nativeChannel) return null;
    switch (method) {
      case 'create':
        createAttempts++;
        if (failCreate) {
          throw createError ??
              PlatformException(
                code: 'mock_create_failed',
                message: 'create failed',
              );
        }
        final playerId = _playerIdCounter++;
        final textureId = _textureIdCounter++;
        currentPlayerId = playerId;
        scheduleMicrotask(() {
          if (!_events.isClosed) {
            _events.add({
              'playerId': playerId,
              'type': 'created',
              'value': textureId,
            });
          }
        });
        return <String, dynamic>{'playerId': playerId};
      case 'play':
        final id = (args as Map)['id'] as int;
        if (failPlay) {
          throw playError ??
              PlatformException(
                code: 'mock_play_failed',
                message: 'play failed',
              );
        }
        _playingEvent(id, true);
        return null;
      case 'pause':
        final id = (args as Map)['id'] as int;
        _playingEvent(id, false);
        return null;
      default:
        return null;
    }
  }

  void _playingEvent(int playerId, bool playing) {
    if (_events.isClosed) return;
    _events.add({'playerId': playerId, 'type': 'playing', 'value': playing});
  }

  Future<void> emit(String type, Object? value, {int? playerId}) async {
    final id = playerId ?? currentPlayerId;
    if (id == null) {
      fail('No player has been created yet');
    }
    _events.add({'playerId': id, 'type': type, 'value': value});
    await _settle();
  }
}
