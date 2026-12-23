import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'music_audio_fx.dart';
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

  /// Creates an isolated player for tests; the app uses [instance].
  @visibleForTesting
  factory MusicPlayer.forTesting() => MusicPlayer._();

  final String _owner = NativePlayer.allocateRemoteOwner();

  NativePlayer? _player;
  List<MusicTrack> _queue = const <MusicTrack>[];
  int _index = -1;
  int _generation = 0;
  int _lastPositionSecond = -1;
  bool _completedHandled = false;
  bool _restored = false;
  bool _playingSynced = false;
  bool _durationSynced = false;
  Duration _pendingPosition = Duration.zero;
  Timer? _stateTimer;
  Timer? _seekSaveTimer;
  Object? _error;

  /// 高频位置通知（每个原生 position 事件，约 200ms）；不触发
  /// [notifyListeners]。
  final ValueNotifier<Duration> positionTick = ValueNotifier<Duration>(
    Duration.zero,
  );

  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  void _setPositionTick(Duration value) {
    if (positionTick.value != value) {
      positionTick.value = value;
    }
  }

  List<MusicTrack> get queue => _queue;
  MusicTrack? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;
  Object? get error => _error;

  /// Playback intent follows `playWhenReady` so the UI, [toggle] and the media
  /// notification agree even while the player is buffering.
  bool get playing => _player?.playWhenReady ?? false;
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
    final queue = <MusicTrack>[for (final id in state.queueIds) ?byId[id]];
    if (queue.isEmpty) return;
    _queue = List<MusicTrack>.unmodifiable(queue);
    // Re-locate the saved track by id: ids that no longer exist were filtered
    // out, so the stored numeric index may point at a different track.
    final savedId = state.index >= 0 && state.index < state.queueIds.length
        ? state.queueIds[state.index]
        : null;
    var mapped = savedId == null
        ? -1
        : queue.indexWhere((track) => track.id == savedId);
    if (mapped < 0) mapped = state.index.clamp(0, queue.length - 1);
    _index = mapped;
    _pendingPosition = Duration(
      milliseconds: state.positionMs < 0 ? 0 : state.positionMs,
    );
    _setPositionTick(_pendingPosition);
    _completedHandled = false;
    notifyListeners();
  }

  Future<void> toggle() async {
    final player = _player;
    if (player == null) {
      if (_queue.isNotEmpty) {
        await _load(
          _index >= 0 && _index < _queue.length ? _index : 0,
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
    final generation = _generation;
    try {
      final knownDuration = duration;
      final atEnd =
          _completedHandled ||
          player.completed ||
          (knownDuration > Duration.zero &&
              position >= knownDuration - const Duration(milliseconds: 500));
      if (atEnd) {
        await player.seek(Duration.zero);
        if (generation != _generation) return;
        _pendingPosition = Duration.zero;
        _setPositionTick(Duration.zero);
        _lastPositionSecond = -1;
      }
      _completedHandled = false;
      await player.play();
      if (generation != _generation) return;
      _error = null;
      _installRemoteHandler();
      _startStateTimer();
      await _syncForeground();
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
      AppLog.w('music', '继续播放失败: $error');
      if (player.position > Duration.zero) {
        _pendingPosition = player.position;
      }
      await _releasePlayer();
    }
    if (generation != _generation) return;
    notifyListeners();
  }

  Future<void> pause() async {
    final player = _player;
    if (player != null) {
      try {
        await player.pause();
      } catch (error) {
        _error = error;
        AppLog.w('music', '暂停失败: $error');
      }
    }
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
    final target = position < Duration.zero ? Duration.zero : position;
    final player = _player;
    if (player == null) {
      _pendingPosition = target;
      _setPositionTick(target);
      notifyListeners();
      return;
    }
    final generation = _generation;
    try {
      await player.seek(target);
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
      AppLog.w('music', '跳转失败: $error');
      notifyListeners();
      return;
    }
    if (generation != _generation) return;
    _pendingPosition = target;
    _setPositionTick(target);
    _completedHandled = false;
    notifyListeners();
    _scheduleSeekPersist(generation);
  }

  Future<void> stop() async {
    await _haltPlayer();
    await _saveState();
    notifyListeners();
  }

  /// Releases the audio session when the current track is deleted.
  Future<void> stopIfTrack(String id) async {
    final index = _queue.indexWhere((track) => track.id == id);
    if (index < 0) return;
    if (current?.id == id) {
      await _haltPlayer();
      _queue = List<MusicTrack>.unmodifiable([
        for (final track in _queue)
          if (track.id != id) track,
      ]);
      _index = -1;
      _pendingPosition = Duration.zero;
      _setPositionTick(Duration.zero);
      _completedHandled = false;
      notifyListeners();
      await _saveState();
      return;
    }
    _queue = List<MusicTrack>.unmodifiable([
      for (final track in _queue)
        if (track.id != id) track,
    ]);
    if (_index > index) _index -= 1;
    if (_index >= _queue.length) _index = _queue.length - 1;
    notifyListeners();
    await _saveState();
  }

  Future<void> _load(int index, {int startMs = 0}) async {
    if (index < 0 || index >= _queue.length) return;
    if (_player != null) await _saveState();
    final generation = ++_generation;
    final track = _queue[index];
    if (startMs <= 0) {
      startMs = 0;
    } else if (track.durationMs > 0 && startMs >= track.durationMs - 1000) {
      // A saved position at (or within one second of) the end would open the
      // track already completed and never play.
      startMs = 0;
    }
    _index = index;
    _error = null;
    _completedHandled = false;
    _lastPositionSecond = -1;
    _playingSynced = false;
    _durationSynced = false;
    _pendingPosition = Duration(milliseconds: startMs);
    _setPositionTick(_pendingPosition);
    notifyListeners();

    await _releasePlayer();
    if (generation != _generation) return;

    final player = NativePlayer(audioOnly: true, musicFx: true);
    _player = player;
    _bind(player, generation);
    try {
      await player.create(
        Uri.file(track.filePath).toString(),
        '',
        startMs: startMs > 0 ? startMs : null,
      );
      if (generation != _generation) return;
      unawaited(MusicAudioFx.instance.attachSession());
      await player.play();
      if (generation != _generation) return;
      _error = null;
      _installRemoteHandler();
      _startStateTimer();
      await _saveState();
      if (generation != _generation) return;
      await _syncForeground();
    } catch (error) {
      if (generation != _generation) return;
      _error = error;
      AppLog.w('music', '播放失败 ${track.title}: $error');
      await _releasePlayer();
    }
    if (generation != _generation) return;
    notifyListeners();
  }

  void _bind(NativePlayer player, int generation) {
    void add(Stream<dynamic> stream, void Function(dynamic event) handler) {
      _subscriptions.add(
        stream.listen((event) {
          if (generation == _generation && identical(_player, player)) {
            handler(event);
          }
        }),
      );
    }

    add(player.positionStream, (event) {
      final position = event as Duration;
      _setPositionTick(position);
      if (position.inSeconds == _lastPositionSecond) return;
      _lastPositionSecond = position.inSeconds;
      notifyListeners();
    });
    add(player.playingStream, (event) {
      final value = event == true;
      if (value) {
        if (!_playingSynced) {
          _playingSynced = true;
          unawaited(_syncForeground());
        }
      } else if (_playingSynced) {
        _playingSynced = false;
        unawaited(_saveState());
        unawaited(_syncForeground());
      }
      notifyListeners();
    });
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
      if (duration > Duration.zero && !_durationSynced) {
        _durationSynced = true;
        unawaited(_syncForeground());
      }
      notifyListeners();
    });
    add(player.completedStream, (event) {
      if (event != true || _completedHandled) return;
      _completedHandled = true;
      unawaited(_handleCompleted(generation));
    });
    add(player.errorStream, (event) {
      _error = event;
      unawaited(_handlePlayerError(player, generation));
    });
  }

  Future<void> _handleCompleted(int generation) async {
    if (generation != _generation) return;
    if (hasNext) {
      await next();
      return;
    }
    final player = _player;
    if (player == null) return;
    try {
      await player.pause();
    } catch (error) {
      if (generation == _generation) AppLog.w('music', '暂停失败: $error');
    }
    if (generation != _generation) return;
    try {
      await player.seek(Duration.zero);
    } catch (error) {
      if (generation == _generation) AppLog.w('music', '回到起点失败: $error');
    }
    if (generation != _generation) return;
    _pendingPosition = Duration.zero;
    _setPositionTick(Duration.zero);
    _lastPositionSecond = -1;
    await _saveState();
    if (generation != _generation) return;
    await _syncForeground();
    notifyListeners();
  }

  Future<void> _handlePlayerError(NativePlayer player, int generation) async {
    if (generation != _generation || !identical(_player, player)) return;
    if (player.position > Duration.zero) {
      _pendingPosition = player.position;
    }
    await _releasePlayer();
    notifyListeners();
  }

  Future<void> _haltPlayer() async {
    final player = _player;
    if (player != null) {
      try {
        await player.pause();
      } catch (error) {
        AppLog.w('music', '暂停失败: $error');
      }
      try {
        await player.seek(Duration.zero);
      } catch (error) {
        AppLog.w('music', '回到起点失败: $error');
      }
    }
    _pendingPosition = Duration.zero;
    _setPositionTick(Duration.zero);
    _lastPositionSecond = -1;
    _completedHandled = false;
    await _releasePlayer();
    // Only tear down the shared notification/session when this player still
    // owns it; an audiobook or video may have taken it over in the meantime.
    if (NativePlayer.ownsRemoteOwner(_owner)) {
      await NativePlayer.stopListenForeground(owner: _owner);
      NativePlayer.clearRemoteCommandHandler(owner: _owner);
    }
  }

  Future<void> _saveState() async {
    if (_queue.isEmpty) {
      await MusicLibraryStore.instance.savePlaybackState(
        const MusicPlaybackState(queueIds: [], index: 0, positionMs: 0),
      );
      return;
    }
    final index = _index < 0
        ? 0
        : (_index >= _queue.length ? _queue.length - 1 : _index);
    await MusicLibraryStore.instance.savePlaybackState(
      MusicPlaybackState(
        queueIds: [for (final track in _queue) track.id],
        index: index,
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

  void _scheduleSeekPersist(int generation) {
    _seekSaveTimer?.cancel();
    _seekSaveTimer = Timer(const Duration(milliseconds: 150), () {
      _seekSaveTimer = null;
      if (generation != _generation) return;
      unawaited(_saveState());
      unawaited(_syncForeground());
    });
  }

  void _installRemoteHandler() {
    NativePlayer.setRemoteCommandHandler(
      owner: _owner,
      onAction: _handleRemoteAction,
      onSeek: (positionMs) =>
          unawaited(seek(Duration(milliseconds: positionMs))),
      onBecomingNoisy: () => unawaited(pause()),
    );
    NativePlayer.claimRemoteOwner(_owner);
  }

  void _handleRemoteAction(String action) {
    switch (action) {
      case 'play':
      case 'interruptionResume':
        unawaited(resume());
      case 'pause':
      case 'interruptionPause':
        unawaited(pause());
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
      // 本地封面（导入时落盘的 covers/ 图片）走 file:// URI，原生侧只读应用
      // 私有目录；无封面时传空串，通知退回应用图标。
      coverUrl: track.coverPath.isEmpty
          ? ''
          : Uri.file(track.coverPath).toString(),
      playing: playing,
      hasPrev: hasPrevious,
      hasNext: hasNext,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      owner: _owner,
      music: true,
    );
  }

  Future<void> _releasePlayer() async {
    _stopStateTimer();
    _seekSaveTimer?.cancel();
    _seekSaveTimer = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    final player = _player;
    _player = null;
    _setPositionTick(_pendingPosition);
    if (player != null) {
      try {
        await player.dispose();
      } catch (error) {
        AppLog.w('music', '释放播放器失败: $error');
      }
    }
    try {
      await MusicAudioFx.instance.detach();
    } catch (error) {
      AppLog.w('music', '释放均衡器失败: $error');
    }
  }
}
