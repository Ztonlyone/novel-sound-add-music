import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'music_library_store.dart';
import 'native_player.dart';

/// Local-music transport. Deliberately independent from the audiobook
/// controller: `NativePlayer` accepts a plain `file://` URI with an empty key,
/// so the book/chapter model is not needed here.
///
/// Music and audiobooks share one media session, so playback is mutually
/// exclusive through the existing `NativePlayer.beforePlay` gate.
class MusicPlayer extends ChangeNotifier {
  MusicPlayer._();

  static final MusicPlayer instance = MusicPlayer._();

  final String _owner = NativePlayer.allocateRemoteOwner();

  NativePlayer? _player;
  List<MusicTrack> _queue = const <MusicTrack>[];
  int _index = -1;
  int _generation = 0;
  int _lastPositionSecond = -1;
  bool _completedHandled = false;
  bool _restored = false;
  Duration _pendingPosition = Duration.zero;
  Timer? _stateTimer;
  Object? _error;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  List<MusicTrack> get queue => _queue;
  MusicTrack? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;
  Object? get error => _error;
  bool get playing => _player?.playing ?? false;
  bool get hasPrevious => _index > 0;
  bool get hasNext => _index >= 0 && _index + 1 < _queue.length;
  Duration get position => _player?.position ?? _pendingPosition;
  Duration get duration {
    final known = _player?.duration ?? Duration.zero;
    if (known > Duration.zero) return known;
    final track = current;
    return track == null || track.durationMs <= 0
        ? Duration.zero
        : Duration(milliseconds: track.durationMs);
  }

  Future<void> playQueue(List<MusicTrack> tracks, int index) async {
    if (tracks.isEmpty) return;
    _queue = List<MusicTrack>.unmodifiable(tracks);
    await _load(index.clamp(0, _queue.length - 1));
  }

  /// Restores the last queue and position without starting playback, so the
  /// player bar can offer "continue" after a cold start.
  Future<void> restore() async {
    if (_restored || _player != null) return;
    _restored = true;
    final state = await MusicLibraryStore.instance.playbackState();
    if (state == null || state.queueIds.isEmpty) return;
    final byId = <String, MusicTrack>{
      for (final track in MusicLibraryStore.instance.tracks()) track.id: track,
    };
    final queue = <MusicTrack>[
      for (final id in state.queueIds)
        if (byId[id] case final track?) track,
    ];
    if (queue.isEmpty) return;
    _queue = List<MusicTrack>.unmodifiable(queue);
    _index = state.index.clamp(0, queue.length - 1);
    _pendingPosition = Duration(milliseconds: state.positionMs);
    notifyListeners();
  }

  Future<void> toggle() async {
    final player = _player;
    if (player == null) {
      if (_queue.isNotEmpty) {
        await _load(
          _index >= 0 ? _index : 0,
          startMs: _pendingPosition.inMilliseconds,
        );
      }
      return;
    }
    if (player.playWhenReady) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> resume() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.play();
      _installRemoteHandler();
      _startStateTimer();
      await _syncForeground();
    } catch (error) {
      _error = error;
      AppLog.w('music', '继续播放失败: $error');
    }
    notifyListeners();
  }

  Future<void> pause() async {
    await _player?.pause();
    await _saveState();
    await _syncForeground();
    notifyListeners();
  }

  Future<void> next() async {
    if (!hasNext) return;
    await _load(_index + 1);
  }

  Future<void> previous() async {
    if (!hasPrevious) return;
    await _load(_index - 1);
  }

  Future<void> seek(Duration position) async {
    await _player?.seek(position);
    notifyListeners();
  }

  Future<void> stop() async {
    await _player?.pause();
    await _saveState();
    await _player?.seek(Duration.zero);
    await NativePlayer.stopListenForeground(owner: _owner);
    NativePlayer.clearRemoteCommandHandler(owner: _owner);
    notifyListeners();
  }

  /// Releases the audio session when the current track is deleted.
  Future<void> stopIfTrack(String id) async {
    if (current?.id == id) await stop();
  }

  Future<void> _load(int index, {int startMs = 0}) async {
    if (index < 0 || index >= _queue.length) return;
    if (_player != null) await _saveState();
    final generation = ++_generation;
    final track = _queue[index];
    _index = index;
    _error = null;
    _completedHandled = false;
    _lastPositionSecond = -1;
    _pendingPosition = Duration.zero;
    notifyListeners();

    await _releasePlayer();
    if (generation != _generation) return;

    final player = NativePlayer(audioOnly: true);
    _player = player;
    _bind(player, generation);
    try {
      await player.create(
        Uri.file(track.filePath).toString(),
        '',
        startMs: startMs,
      );
      if (generation != _generation) {
        await player.dispose();
        return;
      }
      await player.play();
      _installRemoteHandler();
      _startStateTimer();
      await _syncForeground();
    } catch (error) {
      _error = error;
      AppLog.w('music', '播放失败 ${track.title}: $error');
    }
    notifyListeners();
  }

  void _bind(NativePlayer player, int generation) {
    void add(Stream<dynamic> stream, void Function(dynamic event) handler) {
      _subscriptions.add(
        stream.listen((event) {
          if (generation == _generation) handler(event);
        }),
      );
    }

    add(player.positionStream, (event) {
      final position = event as Duration;
      if (position.inSeconds == _lastPositionSecond) return;
      _lastPositionSecond = position.inSeconds;
      notifyListeners();
    });
    add(player.playingStream, (_) => notifyListeners());
    add(player.durationStream, (event) {
      final track = current;
      final duration = event as Duration;
      if (track != null &&
          duration.inMilliseconds > 0 &&
          track.durationMs != duration.inMilliseconds) {
        unawaited(
          MusicLibraryStore.instance.updateDuration(
            track.id,
            duration.inMilliseconds,
          ),
        );
      }
      notifyListeners();
    });
    add(player.completedStream, (event) {
      if (event != true || _completedHandled) return;
      _completedHandled = true;
      unawaited(_handleCompleted());
    });
    add(player.errorStream, (event) {
      _error = event;
      notifyListeners();
    });
  }

  Future<void> _handleCompleted() async {
    if (hasNext) {
      await next();
      return;
    }
    await _player?.pause();
    await _saveState();
    await _syncForeground();
    notifyListeners();
  }

  Future<void> _saveState() async {
    if (_queue.isEmpty || _index < 0 || _index >= _queue.length) return;
    await MusicLibraryStore.instance.savePlaybackState(
      MusicPlaybackState(
        queueIds: [for (final track in _queue) track.id],
        index: _index,
        positionMs: position.inMilliseconds,
      ),
    );
  }

  void _startStateTimer() {
    _stopStateTimer();
    _stateTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_saveState());
    });
  }

  void _stopStateTimer() {
    _stateTimer?.cancel();
    _stateTimer = null;
  }

  void _installRemoteHandler() {
    NativePlayer.setRemoteCommandHandler(
      owner: _owner,
      onAction: _handleRemoteAction,
      onSeek: (positionMs) => unawaited(
        _player?.seek(Duration(milliseconds: positionMs)) ?? Future<void>.value(),
      ),
      onBecomingNoisy: () => unawaited(pause()),
    );
    NativePlayer.claimRemoteOwner(_owner);
  }

  void _handleRemoteAction(String action) {
    switch (action) {
      case 'playPause':
        unawaited(toggle());
      case 'prev':
        unawaited(previous());
      case 'next':
        unawaited(next());
      case 'stop':
        unawaited(stop());
    }
  }

  Future<void> _syncForeground() async {
    final track = current;
    // The media session is shared with audiobooks/video. If another owner took
    // it over, leave the notification alone instead of replacing it.
    if (track == null || !NativePlayer.ownsRemoteOwner(_owner)) return;
    await NativePlayer.startListenForeground(
      title: track.title,
      episode: track.subtitle.isEmpty ? '本地音乐' : track.subtitle,
      chapterId: track.id,
      playing: playing,
      hasPrev: hasPrevious,
      hasNext: hasNext,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      owner: _owner,
    );
  }

  Future<void> _releasePlayer() async {
    _stopStateTimer();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    final player = _player;
    _player = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (error) {
        AppLog.w('music', '释放播放器失败: $error');
      }
    }
  }
}
