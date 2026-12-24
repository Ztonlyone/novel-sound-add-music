import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/app_locale_service.dart';
import '../services/music_appearance.dart';
import '../services/music_desktop_lyrics.dart';
import '../services/music_library_store.dart';
import '../services/music_lyrics.dart';
import '../services/music_lyrics_store.dart';
import '../services/music_picker.dart';
import '../services/music_playback_settings.dart';
import '../services/music_player.dart';
import '../services/music_spectrum.dart';
import '../services/music_spectrum_style.dart';
import '../services/renderer_capabilities.dart';
import '../widgets/home/home_design.dart';
import '../widgets/spectrum_visualizer.dart';
import 'music_playback_settings_sheet.dart';

/// 封面模糊层的高斯模糊半径（逻辑像素）。
const double _coverBlurSigma = 28.0;

/// 软件光栅化降级时的低分辨率解码宽度：放大后近似模糊，避免实时 Filter。
const int _coverBlurSoftwareCacheWidth = 48;

/// 硬件渲染下模糊层解码宽度上限，兼顾清晰度与内存。
const int _coverBlurMaxCacheWidth = 384;

/// 全屏播放页：背景图、全屏同步/纯文本歌词与底部播放控制。
///
/// 由曲库页推送的全屏路由展示；内部复用 [MusicAppearanceStore] 持久化
/// 歌词样式与播放背景，导入歌词的语义与行为与歌词面板保持一致。
class MusicNowPlayingPage extends StatefulWidget {
  const MusicNowPlayingPage({
    super.key,
    required this.player,
    required this.store,
    required this.lyricsStore,
    this.picker,
    this.spectrum,
    this.appearance,
    this.imagePicker,
    this.desktopLyrics,
  });

  /// 播放器：监听进度 / 当前曲目 / 播放状态，驱动歌词高亮与底部控制。
  final MusicPlayer player;

  /// 曲库：读取最新曲目与导入候选列表。
  final MusicLibraryStore store;

  /// 歌词加载 / 写入门面。
  final MusicLyricsStore lyricsStore;

  /// 歌词文件选择器；为空时回退到平台实现。
  final MusicPicker? picker;

  /// 频谱服务；页面仅持有，不主动启停（除页面被销毁外的生命周期由
  /// 曲库页管理）。
  final MusicSpectrum? spectrum;

  /// 歌词样式 / 播放背景门面；为空时自建并负责释放。
  final MusicAppearanceStore? appearance;

  /// 背景图选择器；为空时回退到平台实现。
  final MusicImagePicker? imagePicker;

  /// 桌面歌词服务；为空时不渲染顶栏桌面歌词按钮。
  final MusicDesktopLyrics? desktopLyrics;

  @override
  State<MusicNowPlayingPage> createState() => _MusicNowPlayingPageState();
}

class _MusicNowPlayingPageState extends State<MusicNowPlayingPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const Color _einkInactiveTrackColor = Color(0xFFBDBDBD);

  late MusicPicker _picker;
  late MusicImagePicker _imagePicker;
  late MusicAppearanceStore _appearance;
  late MusicSpectrum _spectrum;
  bool _ownsAppearance = false;

  /// 黑胶唱片匀速旋转（约 18 秒/圈）；仅播放中且非减少动效时运行。
  late final AnimationController _discController;

  /// 当前是否显示唱片视图（需同时开启 [MusicAppearanceStore.vinylDisc]）。
  bool _showDisc = false;

  /// 当前曲目封面取色（cover 配色）；空表示无封面/失败，回退霓虹。
  String _coverPath = '';
  List<Color> _coverColors = const <Color>[];
  int _coverGeneration = 0;

  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  LrcDocument? _document;
  bool _loading = true;
  bool _importing = false;
  String? _feedbackMessage;
  Timer? _feedbackTimer;
  int _activeLine = -1;
  int? _lastScrolledIndex;
  String? _loadedTrackId;
  String _loadedLyricsPath = '';
  int _loadGeneration = 0;
  double? _dragValue;
  bool _lastPlaying = false;
  bool _awaitingDesktopLyricsPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _discController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
    _picker = widget.picker ?? MusicPicker.forPlatform();
    _imagePicker = widget.imagePicker ?? MusicImagePicker.forPlatform();
    _spectrum = widget.spectrum ?? MusicSpectrum.instance;
    _attachAppearance();
    _showDisc = _appearance.vinylDisc.value;
    widget.player.addListener(_onPlayerChanged);
    widget.lyricsStore.changes.addListener(_onLyricsStoreChanged);
    _syncSpectrumCover();
    unawaited(_loadLyrics());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDiscAnimation();
  }

  @override
  void didUpdateWidget(covariant MusicNowPlayingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.desktopLyrics, widget.desktopLyrics)) {
      _awaitingDesktopLyricsPermission = false;
    }
    if (!identical(oldWidget.picker, widget.picker)) {
      _picker = widget.picker ?? MusicPicker.forPlatform();
    }
    if (!identical(oldWidget.imagePicker, widget.imagePicker)) {
      _imagePicker = widget.imagePicker ?? MusicImagePicker.forPlatform();
    }
    if (!identical(oldWidget.player, widget.player)) {
      oldWidget.player.removeListener(_onPlayerChanged);
      widget.player.addListener(_onPlayerChanged);
      _syncSpectrumCover();
    }
    if (!identical(oldWidget.spectrum, widget.spectrum)) {
      _spectrum = widget.spectrum ?? MusicSpectrum.instance;
    }
    if (!identical(oldWidget.lyricsStore, widget.lyricsStore)) {
      oldWidget.lyricsStore.changes.removeListener(_onLyricsStoreChanged);
      widget.lyricsStore.changes.addListener(_onLyricsStoreChanged);
    }
    if (!identical(oldWidget.appearance, widget.appearance) ||
        (!identical(oldWidget.store, widget.store) &&
            widget.appearance == null)) {
      _detachAppearance();
      if (_ownsAppearance) _appearance.dispose();
      _attachAppearance();
      _showDisc = _appearance.vinylDisc.value;
    }
    if (!identical(oldWidget.player, widget.player) ||
        !identical(oldWidget.store, widget.store) ||
        !identical(oldWidget.lyricsStore, widget.lyricsStore) ||
        widget.player.current?.id != _loadedTrackId) {
      unawaited(_loadLyrics());
    }
    _syncDiscAnimation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loadGeneration++;
    _coverGeneration++;
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    widget.player.removeListener(_onPlayerChanged);
    widget.lyricsStore.changes.removeListener(_onLyricsStoreChanged);
    _detachAppearance();
    if (_ownsAppearance) _appearance.dispose();
    _discController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final desktopLyrics = widget.desktopLyrics;
    if (!_awaitingDesktopLyricsPermission || desktopLyrics == null) return;
    _awaitingDesktopLyricsPermission = false;
    unawaited(_enableDesktopLyricsAfterPermission(desktopLyrics));
  }

  Future<void> _enableDesktopLyricsAfterPermission(
    MusicDesktopLyrics desktopLyrics,
  ) async {
    MusicDesktopLyricsOutcome outcome;
    try {
      outcome = await desktopLyrics.enableAfterPermission();
    } catch (_) {
      outcome = MusicDesktopLyricsOutcome.failed;
    }
    if (!mounted || !identical(desktopLyrics, widget.desktopLyrics)) return;
    final l10n = AppLocalizations.of(context);
    String? message;
    switch (outcome) {
      case MusicDesktopLyricsOutcome.enabled:
        message = l10n.musicDesktopLyricsEnabled;
      case MusicDesktopLyricsOutcome.permissionDenied:
        message = l10n.musicDesktopLyricsPermissionDenied;
      case MusicDesktopLyricsOutcome.unsupported:
        message = l10n.musicDesktopLyricsUnsupported;
      case MusicDesktopLyricsOutcome.failed:
        message = l10n.musicDesktopLyricsFailed;
      case MusicDesktopLyricsOutcome.disabled:
      case MusicDesktopLyricsOutcome.permissionRequired:
        message = null;
    }
    if (message != null) _showMessage(message);
  }

  String _desktopLyricsOutcomeMessage(
    AppLocalizations l10n,
    MusicDesktopLyricsOutcome outcome,
  ) {
    switch (outcome) {
      case MusicDesktopLyricsOutcome.enabled:
        return l10n.musicDesktopLyricsEnabled;
      case MusicDesktopLyricsOutcome.disabled:
        return l10n.musicDesktopLyricsDisabled;
      case MusicDesktopLyricsOutcome.permissionRequired:
        return l10n.musicDesktopLyricsPermissionNeeded;
      case MusicDesktopLyricsOutcome.permissionDenied:
        return l10n.musicDesktopLyricsPermissionDenied;
      case MusicDesktopLyricsOutcome.unsupported:
        return l10n.musicDesktopLyricsUnsupported;
      case MusicDesktopLyricsOutcome.failed:
        return l10n.musicDesktopLyricsFailed;
    }
  }

  Future<void> _toggleDesktopLyrics() async {
    final desktopLyrics = widget.desktopLyrics;
    if (desktopLyrics == null) return;
    MusicDesktopLyricsOutcome outcome;
    try {
      outcome = await desktopLyrics.toggle();
    } catch (_) {
      outcome = MusicDesktopLyricsOutcome.failed;
    }
    if (!mounted || !identical(desktopLyrics, widget.desktopLyrics)) return;
    if (outcome == MusicDesktopLyricsOutcome.permissionRequired) {
      _awaitingDesktopLyricsPermission = true;
    }
    _showMessage(
      _desktopLyricsOutcomeMessage(AppLocalizations.of(context), outcome),
    );
  }

  void _attachAppearance() {
    final provided = widget.appearance;
    if (provided != null) {
      _appearance = provided;
      _ownsAppearance = false;
    } else {
      _appearance = MusicAppearanceStore(library: widget.store);
      _ownsAppearance = true;
    }
    // 仅自建实例由页面负责从存储加载；注入实例由调用方负责加载。
    // 先加载再挂监听：若 load 同步回填 notifier，不会在 initState 中触发
    // setState；挂上监听后异步回填仍会正常刷新。
    if (_ownsAppearance) {
      unawaited(_appearance.load());
    }
    _appearance.lyricsStyle.addListener(_onAppearanceChanged);
    _appearance.background.addListener(_onAppearanceChanged);
    _appearance.playbackStyle.addListener(_onAppearanceChanged);
    _appearance.spectrumStyle.addListener(_onAppearanceChanged);
    _appearance.vinylDisc.addListener(_onVinylDiscChanged);
  }

  void _detachAppearance() {
    _appearance.lyricsStyle.removeListener(_onAppearanceChanged);
    _appearance.background.removeListener(_onAppearanceChanged);
    _appearance.playbackStyle.removeListener(_onAppearanceChanged);
    _appearance.spectrumStyle.removeListener(_onAppearanceChanged);
    _appearance.vinylDisc.removeListener(_onVinylDiscChanged);
  }

  void _onAppearanceChanged() {
    if (mounted) setState(() {});
  }

  /// 设置开关变化：开启时切到唱片视图，关闭时强制回歌词视图。
  void _onVinylDiscChanged() {
    if (!mounted) return;
    setState(() => _showDisc = _appearance.vinylDisc.value);
    _syncDiscAnimation();
  }

  /// 按当前视图/曲目/播放状态/减少动效同步唱片旋转。
  ///
  /// 播放中且可见时匀速循环（18s/圈）；否则停止并保留当前角度。
  void _syncDiscAnimation() {
    if (!mounted) return;
    final shouldSpin =
        _appearance.vinylDisc.value &&
        _showDisc &&
        widget.player.current != null &&
        widget.player.playing &&
        !_reduceMotion(context);
    if (shouldSpin) {
      if (!_discController.isAnimating) _discController.repeat();
    } else if (_discController.isAnimating) {
      _discController.stop();
    }
  }

  void _toggleDisplayMode() {
    if (!_appearance.vinylDisc.value || widget.player.current == null) return;
    setState(() => _showDisc = !_showDisc);
    _syncDiscAnimation();
  }

  /// 按当前曲目封面路径重新提取配色；路径不变直接跳过，过期结果丢弃。
  void _syncSpectrumCover() {
    final path = widget.player.current?.coverPath ?? '';
    if (path == _coverPath) return;
    _coverPath = path;
    final generation = ++_coverGeneration;
    _coverColors = const <Color>[];
    if (path.isEmpty) return;
    unawaited(_loadSpectrumCover(path, generation));
  }

  Future<void> _loadSpectrumCover(String path, int generation) async {
    List<Color> colors;
    try {
      colors = await loadSpectrumCoverPalette(path);
    } catch (_) {
      colors = const <Color>[];
    }
    if (!mounted || generation != _coverGeneration) return;
    setState(() => _coverColors = colors);
  }

  MusicTrack? _latestCurrentTrack() {
    final current = widget.player.current;
    if (current == null) return null;
    return widget.store.trackById(current.id) ?? current;
  }

  Future<void> _loadLyrics() async {
    final generation = ++_loadGeneration;
    final current = widget.player.current;
    final track = _latestCurrentTrack();
    _loadedTrackId = current?.id;
    _loadedLyricsPath = track?.lyricsPath ?? '';
    _lastPlaying = widget.player.playing;
    _lineKeys.clear();
    _lastScrolledIndex = null;
    _dragValue = null;
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    final hadFeedback = _feedbackMessage != null;
    _feedbackMessage = null;
    final wasLoading = _loading;
    _loading = true;
    _document = null;
    _activeLine = -1;
    if ((!wasLoading || hadFeedback) && mounted) {
      setState(() {});
    }
    LrcDocument? document;
    if (track != null) {
      try {
        document = await widget.lyricsStore.load(track);
      } catch (_) {
        document = null;
      }
    } else {
      // 无当前曲目时也让出一次微任务，避免在 initState 内同步 setState。
      await Future<void>.value();
    }
    if (!mounted || generation != _loadGeneration) return;
    final activeIndex = document == null
        ? -1
        : document.lineIndexAt(widget.player.position);
    setState(() {
      _document = document;
      _loading = false;
      _activeLine = activeIndex;
    });
    _scheduleScroll(index: activeIndex, force: true, reset: true);
  }

  void _onLyricsStoreChanged() {
    if (!mounted) return;
    final track = _latestCurrentTrack();
    if (track == null) return;
    if (track.lyricsPath != _loadedLyricsPath) {
      unawaited(_loadLyrics());
    }
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    _syncSpectrumCover();
    _syncDiscAnimation();
    final player = widget.player;
    final currentId = player.current?.id;
    if (currentId != _loadedTrackId) {
      unawaited(_loadLyrics());
      // 即使上一次加载仍在进行，也要刷新标题与加载态以反映新曲目。
      setState(() {});
      return;
    }
    // 播放位置 tick 不再整页重建：底部控制与当前活动行各自通过
    // AnimatedBuilder 订阅 player；这里只在活动行或播放状态变化时刷新。
    var rebuild = false;
    final playing = player.playing;
    if (playing != _lastPlaying) {
      _lastPlaying = playing;
      rebuild = true;
    }
    final document = _document;
    final index = document == null ? -1 : document.lineIndexAt(player.position);
    var lineChanged = false;
    if (index != _activeLine) {
      _activeLine = index;
      lineChanged = true;
      rebuild = true;
    }
    if (rebuild) setState(() {});
    if (lineChanged) _scheduleScroll(index: index);
  }

  bool _reduceMotion(BuildContext context) =>
      HomePalette.of(context).eink || MediaQuery.disableAnimationsOf(context);

  void _scheduleScroll({
    required int index,
    bool force = false,
    bool reset = false,
  }) {
    if (!mounted) return;
    if (!force && index == _lastScrolledIndex) return;
    _lastScrolledIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (reset && _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      if (index < 0) return;
      final lineContext = _lineKeys[index]?.currentContext;
      if (lineContext == null) return;
      Scrollable.ensureVisible(
        lineContext,
        alignment: 0.5,
        duration: _reduceMotion(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Key _lineAnchorKey(int index) =>
      _lineKeys.putIfAbsent(index, () => GlobalKey());

  void _seekTo(LrcLine line) {
    if (line.isBlank) return;
    if (line.timestamp < Duration.zero) return;
    unawaited(widget.player.seek(line.timestamp));
  }

  /// 进度条松手 seek：保留本地拖动目标值直到 [MusicPlayer.seek] 返回，
  /// 避免异步 seek 完成前滑块回弹到旧位置。
  Future<void> _seekFromSlider(Duration duration, double value) async {
    if (!mounted) return;
    setState(() => _dragValue = value);
    try {
      await widget.player.seek(duration * value);
    } catch (_) {
      // 播放器内部已处理/记录错误；这里只负责恢复真实进度显示。
    }
    if (!mounted || _dragValue != value) return;
    setState(() => _dragValue = null);
  }

  /// 页面内联反馈：约 4 秒后自动清除；重复提示会重置计时。
  void _showMessage(String message) {
    if (!mounted) return;
    _feedbackTimer?.cancel();
    setState(() => _feedbackMessage = message);
    _feedbackTimer = Timer(const Duration(seconds: 4), () {
      _feedbackTimer = null;
      if (!mounted || _feedbackMessage != message) return;
      setState(() => _feedbackMessage = null);
    });
  }

  String _errorText(Object error) {
    if (error is PlatformException) {
      final message = (error.message ?? '').trim();
      return message.isNotEmpty ? message : error.code;
    }
    return '$error';
  }

  Future<MusicTrack?> _pickTrack(
    List<MusicTrack> options,
    AppLocalizations l10n,
  ) {
    final palette = HomePalette.of(context);
    return showDialog<MusicTrack>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: palette.surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Text(l10n.musicLyricsPickTrack),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: options.length,
              itemBuilder: (context, index) {
                final track = options[index];
                final subtitle = track.subtitle;
                return ListTile(
                  key: ValueKey('music-lyrics-pick-${track.id}'),
                  title: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: subtitle.isEmpty
                      ? null
                      : Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  onTap: () => Navigator.pop(dialogContext, track),
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.actionCancel),
          ),
        ],
      ),
    );
  }

  Future<void> _importLyrics() async {
    if (_importing) return;
    final l10n = AppLocalizations.of(context);
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    setState(() {
      _importing = true;
      _feedbackMessage = null;
    });
    try {
      MusicLyricsPick? pick;
      try {
        pick = await _picker.pickLyrics(chooserTitle: l10n.musicLyricsImport);
      } on PlatformException catch (error) {
        if (!mounted) return;
        final message = error.code == 'LYRICS_TOO_LARGE'
            ? l10n.musicLyricsTooLarge
            : _errorText(error);
        _showMessage(l10n.musicLyricsImportFailed(message));
        return;
      } on MissingPluginException {
        if (!mounted) return;
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLibraryPickerFailed),
        );
        return;
      } catch (error) {
        if (!mounted) return;
        _showMessage(l10n.musicLyricsImportFailed(_errorText(error)));
        return;
      }
      if (!mounted || pick == null) return;

      final document = LrcParser.parseBytes(pick.bytes);
      if (document.isEmpty) {
        _showMessage(l10n.musicLyricsImportFailed(l10n.musicLyricsEmpty));
        return;
      }
      final decodedText = LrcParser.decodeBytes(pick.bytes);
      if (utf8.encode(decodedText).length > LrcParser.maxFileBytes) {
        _showMessage(l10n.musicLyricsImportFailed(l10n.musicLyricsTooLarge));
        return;
      }

      final tracks = widget.store.tracks();
      if (tracks.isEmpty) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsLibraryEmpty),
        );
        return;
      }

      MusicTrack? target;
      final candidates = matchLyricsTracks(pick.name, tracks);
      if (candidates.length == 1) {
        target = candidates.first;
      } else {
        final options = candidates.isEmpty ? tracks : candidates;
        target = await _pickTrack(options, l10n);
        if (!mounted || target == null) return;
      }
      if (widget.store.trackById(target.id) == null) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsTrackMissing),
        );
        return;
      }

      MusicTrack? updated;
      try {
        updated = await widget.lyricsStore.attachBytes(target, pick.bytes);
      } catch (error) {
        if (!mounted) return;
        final message =
            error is PlatformException && error.code == 'LYRICS_TOO_LARGE'
            ? l10n.musicLyricsTooLarge
            : _errorText(error);
        _showMessage(l10n.musicLyricsImportFailed(message));
        return;
      }
      if (!mounted) return;
      if (updated == null) {
        _showMessage(
          l10n.musicLyricsImportFailed(l10n.musicLyricsTrackMissing),
        );
        return;
      }
      if (target.id == widget.player.current?.id) {
        await _loadLyrics();
      }
      if (!mounted) return;
      _showMessage(l10n.musicLyricsImported);
    } finally {
      if (mounted) {
        setState(() => _importing = false);
      } else {
        _importing = false;
      }
    }
  }

  Future<void> _openStyleSheet() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => _LyricsStyleSheet(appearance: _appearance),
    );
  }

  Future<void> _openBackgroundSheet() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) =>
          _BackgroundSheet(appearance: _appearance, imagePicker: _imagePicker),
    );
  }

  Future<void> _openPlaybackSettings() {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => MusicPlaybackSettingsSheet(
        player: widget.player,
        appearance: _appearance,
        desktopLyrics: widget.desktopLyrics,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 背景层
  // ---------------------------------------------------------------------------

  Widget _buildBackground(MusicBackground background) {
    return Positioned.fill(
      child: ExcludeSemantics(child: _backgroundImage(background)),
    );
  }

  Widget _backgroundImage(
    MusicBackground background, {
    int? cacheWidth,
    FilterQuality? filterQuality,
  }) {
    switch (background.kind) {
      case MusicBackgroundKind.cover:
        final coverPath = widget.player.current?.coverPath ?? '';
        if (coverPath.isNotEmpty) {
          return Image.file(
            File(coverPath),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            cacheWidth: cacheWidth,
            filterQuality: filterQuality ?? FilterQuality.medium,
            errorBuilder: (_, _, _) => _presetImage(
              background.presetId,
              cacheWidth: cacheWidth,
              filterQuality: filterQuality,
            ),
          );
        }
        return _presetImage(
          background.presetId,
          cacheWidth: cacheWidth,
          filterQuality: filterQuality,
        );
      case MusicBackgroundKind.custom:
        final customPath = background.customPath;
        if (customPath.isNotEmpty && File(customPath).existsSync()) {
          return Image.file(
            File(customPath),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            cacheWidth: cacheWidth,
            filterQuality: filterQuality ?? FilterQuality.medium,
            errorBuilder: (_, _, _) => _presetImage(
              background.presetId,
              cacheWidth: cacheWidth,
              filterQuality: filterQuality,
            ),
          );
        }
        return _presetImage(
          background.presetId,
          cacheWidth: cacheWidth,
          filterQuality: filterQuality,
        );
      case MusicBackgroundKind.preset:
        return _presetImage(
          background.presetId,
          cacheWidth: cacheWidth,
          filterQuality: filterQuality,
        );
    }
  }

  Widget _presetImage(
    String presetId, {
    int? cacheWidth,
    FilterQuality? filterQuality,
  }) {
    final id = MusicBackground.presetIds.contains(presetId)
        ? presetId
        : MusicBackground.defaultPresetId;
    return Image.asset(
      'assets/music/backgrounds/$id.jpg',
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      cacheWidth: cacheWidth,
      filterQuality: filterQuality ?? FilterQuality.medium,
      errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF101116)),
    );
  }

  /// 「直通专辑封面模糊」层：优先模糊当前曲目封面；封面缺失/读取失败时
  /// 模糊当前选中的背景（预设/自定义/封面回退），保证无封面曲目也有效果。
  ///
  /// 软件光栅化（[usesSoftwareGpuRendering]）下跳过高斯滤镜，使用低分辨率
  /// 解码 + 双线性放大近似，避免 SwiftShader/低端设备实时模糊卡顿。
  Widget _buildBlurredCoverLayer(
    BuildContext context,
    MusicBackground background,
  ) {
    final software = usesSoftwareGpuRendering;
    final cacheWidth = software
        ? _coverBlurSoftwareCacheWidth
        : (MediaQuery.sizeOf(context).width *
                  MediaQuery.devicePixelRatioOf(context))
              .ceil()
              .clamp(1, _coverBlurMaxCacheWidth)
              .toInt();
    final filterQuality = software ? FilterQuality.low : null;
    final coverPath = widget.player.current?.coverPath ?? '';
    Widget fallback() {
      // 背景为「歌曲封面」时封面即模糊源；读取失败直接回退预设，避免对
      // 同一个损坏/缺失路径再发起一轮解码。
      if (background.kind == MusicBackgroundKind.cover) {
        return SizedBox.expand(
          child: _presetImage(
            background.presetId,
            cacheWidth: cacheWidth,
            filterQuality: filterQuality,
          ),
        );
      }
      return SizedBox.expand(
        child: _backgroundImage(
          background,
          cacheWidth: cacheWidth,
          filterQuality: filterQuality,
        ),
      );
    }

    final Widget source = coverPath.isNotEmpty
        ? Image.file(
            File(coverPath),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            cacheWidth: cacheWidth,
            filterQuality: filterQuality ?? FilterQuality.medium,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => fallback(),
          )
        : fallback();
    final Widget clipped = ClipRect(child: source);
    if (software) {
      return RepaintBoundary(child: clipped);
    }
    return RepaintBoundary(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: _coverBlurSigma,
          sigmaY: _coverBlurSigma,
          tileMode: TileMode.clamp,
        ),
        child: clipped,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 顶栏
  // ---------------------------------------------------------------------------

  Widget _buildClassicCover() {
    final track = widget.player.current;
    if (track == null) return const SizedBox.shrink();
    final short = MediaQuery.sizeOf(context).height < 520;
    final size = short ? 72.0 : 108.0;
    final fallback = ColoredBox(
      color: const Color(0xFF232838),
      child: Center(
        child: Icon(LucideIcons.disc, size: size * 0.4, color: Colors.white70),
      ),
    );
    final cover = track.coverPath.isEmpty
        ? fallback
        : Image.file(
            File(track.coverPath),
            fit: BoxFit.cover,
            cacheWidth: 384,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallback,
          );
    return Padding(
      key: const ValueKey('music-now-playing-classic-cover'),
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24, width: 0.8),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Colors.black45,
                blurRadius: 18,
                offset: Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: cover,
        ),
      ),
    );
  }

  Widget _buildTopBar(HomePalette palette, AppLocalizations l10n, bool eink) {
    final ink = eink ? Colors.black : Colors.white;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('music-now-playing-close'),
            tooltip: l10n.musicNowPlayingClose,
            onPressed: () => Navigator.maybePop(context),
            icon: Icon(LucideIcons.chevron_left, size: 26, color: ink),
          ),
          Expanded(
            child: Semantics(
              container: true,
              header: true,
              label: l10n.musicNowPlayingTitle,
              child: ExcludeSemantics(
                child: Text(
                  l10n.musicNowPlayingTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
              ),
            ),
          ),
          if (widget.desktopLyrics != null)
            ValueListenableBuilder<bool>(
              valueListenable: widget.desktopLyrics!.enabled,
              builder: (context, enabled, _) {
                final color = enabled
                    ? (eink ? Colors.black : palette.accentFill)
                    : ink;
                return MergeSemantics(
                  child: Semantics(
                    button: true,
                    toggled: enabled,
                    label: l10n.musicDesktopLyricsTitle,
                    child: IconButton(
                      key: const ValueKey('music-now-playing-desktop-lyrics'),
                      tooltip: l10n.musicDesktopLyricsTitle,
                      onPressed: _toggleDesktopLyrics,
                      icon: Icon(LucideIcons.captions, size: 22, color: color),
                    ),
                  ),
                );
              },
            ),
          if (!eink)
            IconButton(
              key: const ValueKey('music-now-playing-background'),
              tooltip: l10n.musicNowPlayingAppearanceTitle,
              onPressed: _openBackgroundSheet,
              icon: Icon(LucideIcons.image, size: 22, color: ink),
            ),
          IconButton(
            key: const ValueKey('music-now-playing-style'),
            tooltip: l10n.musicNowPlayingStyleTitle,
            onPressed: _openStyleSheet,
            icon: Icon(LucideIcons.sliders_horizontal, size: 22, color: ink),
          ),
        ],
      ),
    );
  }

  Widget _buildFeedback(HomePalette palette, String message) {
    final eink = palette.eink;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('music-now-playing-feedback'),
        width: double.infinity,
        color: eink ? Colors.white : Colors.black.withValues(alpha: 0.72),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Text(
          message,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.35,
            color: eink ? Colors.black : Colors.white,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 歌词区
  // ---------------------------------------------------------------------------

  Widget _buildLoading(HomePalette palette, AppLocalizations l10n) {
    final muted = palette.eink ? Colors.black : Colors.white70;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Text(
          l10n.musicLyricsLoading,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, color: muted),
        ),
      ),
    );
  }

  Widget _buildEmpty(HomePalette palette, AppLocalizations l10n) {
    final eink = palette.eink;
    final ink = eink ? Colors.black : Colors.white;
    final muted = eink ? Colors.black : Colors.white70;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.audio_lines, size: 32, color: muted),
            const SizedBox(height: 10),
            Text(
              l10n.musicLyricsEmpty,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 1.4,
                color: ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.musicNowPlayingNoLyricsHint,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.4, color: muted),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              key: const ValueKey('music-now-playing-import'),
              onPressed: _importing ? null : _importLyrics,
              style: OutlinedButton.styleFrom(
                foregroundColor: ink,
                side: BorderSide(color: eink ? Colors.black : Colors.white54),
                disabledForegroundColor: ink.withValues(alpha: 0.38),
              ),
              icon: const Icon(LucideIcons.upload, size: 18),
              label: Text(l10n.musicLyricsImport),
            ),
          ],
        ),
      ),
    );
  }

  double _baseFontSize(MusicLyricFontSize size) {
    switch (size) {
      case MusicLyricFontSize.small:
        return 14;
      case MusicLyricFontSize.medium:
        return 16;
      case MusicLyricFontSize.large:
        return 18;
    }
  }

  double _activeFontSize(MusicLyricFontSize size) {
    switch (size) {
      case MusicLyricFontSize.small:
        return 15;
      case MusicLyricFontSize.medium:
        return 18;
      case MusicLyricFontSize.large:
        return 22;
    }
  }

  Color _paletteColor(MusicLyricColor color) {
    switch (color) {
      case MusicLyricColor.auto:
        return Colors.white;
      case MusicLyricColor.white:
        return const Color(0xFFFFFFFF);
      case MusicLyricColor.pink:
        return const Color(0xFFFF8FB1);
      case MusicLyricColor.red:
        return const Color(0xFFFF6B6B);
      case MusicLyricColor.orange:
        return const Color(0xFFFFB067);
      case MusicLyricColor.yellow:
        return const Color(0xFFFFE36E);
      case MusicLyricColor.green:
        return const Color(0xFF7DE2A0);
      case MusicLyricColor.cyan:
        return const Color(0xFF62E0E6);
      case MusicLyricColor.blue:
        return const Color(0xFF7FB5FF);
      case MusicLyricColor.purple:
        return const Color(0xFFB99CFF);
    }
  }

  Color _baseTextColor(MusicLyricsStyle style, HomePalette palette) {
    if (palette.eink) return Colors.black;
    if (style.baseColor == MusicLyricColor.auto) {
      return Colors.white.withValues(alpha: 0.56);
    }
    return _paletteColor(style.baseColor);
  }

  Color _highlightTextColor(MusicLyricsStyle style, HomePalette palette) {
    if (palette.eink) return Colors.black;
    if (style.highlightColor == MusicLyricColor.auto) return Colors.white;
    return _paletteColor(style.highlightColor);
  }

  Widget _buildLineText(
    int index,
    LrcLine line, {
    required bool active,
    required bool synced,
    required MusicLyricsStyle style,
    required HomePalette palette,
    Duration? lineEnd,
  }) {
    final baseSize = _baseFontSize(style.fontSize);
    final baseColor = _baseTextColor(style, palette);
    final traditional = AppLocaleService.instance.isTraditionalChinese;
    final fontFamily = musicLyricFontFamilyName(
      style.fontFamily,
      traditional: traditional,
    );
    final fontFamilyFallback = musicLyricFontFamilyFallback(
      style.fontFamily,
      traditional: traditional,
    );
    final textAlign = _lyricTextAlign(style.alignment);
    final baseStyle = TextStyle(
      fontSize: baseSize,
      fontWeight: FontWeight.w400,
      color: baseColor,
      height: 1.4,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    );
    if (!synced) {
      return Text(line.text, textAlign: textAlign, style: baseStyle);
    }
    final activeSize = _activeFontSize(style.fontSize);
    final highlightColor = _highlightTextColor(style, palette);
    final activeStyle = TextStyle(
      fontSize: activeSize,
      fontWeight: FontWeight.w600,
      height: 1.4,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    );
    if (!active) {
      return Text(line.text, textAlign: textAlign, style: baseStyle);
    }
    if (palette.eink || !style.karaokeGradient) {
      return Text(
        line.text,
        textAlign: textAlign,
        style: activeStyle.copyWith(color: highlightColor),
      );
    }
    final position = widget.player.positionTick.value;
    if (line.words.isNotEmpty) {
      return _buildWordTimedLine(
        index,
        line,
        activeStyle: activeStyle,
        baseColor: baseColor,
        highlightColor: highlightColor,
        textAlign: textAlign,
        position: position,
        lineEnd: lineEnd,
      );
    }
    final progress = karaokeLineProgress(
      position: position,
      lineStart: line.timestamp,
      lineEnd: lineEnd,
      trackDuration: widget.player.duration,
      charCount: line.text.characters.length,
    );
    if (progress <= 0) {
      return Text(
        line.text,
        textAlign: textAlign,
        style: activeStyle.copyWith(color: baseColor),
      );
    }
    if (progress >= 1) {
      return Text(
        line.text,
        textAlign: textAlign,
        style: activeStyle.copyWith(color: highlightColor),
      );
    }
    // 渐变范围应贴合文字本身（而非整行可用宽度），否则左/右对齐的短句
    // 会在行首/行尾过早填满；Align 定位缩小后的 ShaderMask，多行仍按可用
    // 宽度换行并在段内按 textAlign 对齐。
    return Align(
      alignment: _lyricBoxAlignment(style.alignment),
      child: ShaderMask(
        key: ValueKey('music-now-playing-gradient-$index'),
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: <Color>[highlightColor, highlightColor, baseColor, baseColor],
          stops: <double>[0, progress, progress, 1],
        ).createShader(bounds),
        // 占位白色：实际颜色由 ShaderMask 的渐变换入。
        child: Text(
          line.text,
          textAlign: textAlign,
          style: activeStyle.copyWith(color: Colors.white),
        ),
      ),
    );
  }

  /// 逐词时间渲染：每个词按自身区间显示基础色 / 渐变 / 高亮色。
  Widget _buildWordTimedLine(
    int index,
    LrcLine line, {
    required TextStyle activeStyle,
    required Color baseColor,
    required Color highlightColor,
    required TextAlign textAlign,
    required Duration position,
    Duration? lineEnd,
  }) {
    final words = line.words;
    final spans = <InlineSpan>[];
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      final start = word.timestamp;
      Duration end;
      if (i + 1 < words.length) {
        end = words[i + 1].timestamp;
      } else {
        end =
            line.wordEnd ??
            karaokeLineEnd(
              lineStart: line.timestamp,
              lineEnd: lineEnd,
              trackDuration: widget.player.duration,
              charCount: line.text.characters.length,
            );
      }
      if (end <= start) {
        end = start + const Duration(milliseconds: 1);
      }
      final progress = karaokeRangeProgress(position, start, end);
      final wordKey = ValueKey<String>('music-now-playing-word-$index-$i');
      // WidgetSpan 会按外层 textScaler 对子组件统一缩放一次；内部 Text
      // 必须禁用自身缩放，否则系统字体放大时会被二次（如 2x2=4x）放大。
      const wordTextScaler = TextScaler.noScaling;
      final Widget wordWidget;
      if (progress <= 0) {
        wordWidget = Text(
          word.text,
          key: wordKey,
          textScaler: wordTextScaler,
          style: activeStyle.copyWith(color: baseColor),
        );
      } else if (progress >= 1) {
        wordWidget = Text(
          word.text,
          key: wordKey,
          textScaler: wordTextScaler,
          style: activeStyle.copyWith(color: highlightColor),
        );
      } else {
        wordWidget = ShaderMask(
          key: ValueKey<String>('music-now-playing-word-gradient-$index-$i'),
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: <Color>[
              highlightColor,
              highlightColor,
              baseColor,
              baseColor,
            ],
            stops: <double>[0, progress, progress, 1],
          ).createShader(bounds),
          // 占位白色：实际颜色由 ShaderMask 的渐变换入。
          child: Text(
            word.text,
            key: wordKey,
            textScaler: wordTextScaler,
            style: activeStyle.copyWith(color: Colors.white),
          ),
        );
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: wordWidget,
        ),
      );
    }
    return KeyedSubtree(
      key: ValueKey('music-now-playing-gradient-$index'),
      child: Text.rich(
        TextSpan(style: activeStyle, children: spans),
        textAlign: textAlign,
      ),
    );
  }

  Widget _buildLine(
    int index,
    LrcLine line, {
    required bool synced,
    required bool active,
    required MusicLyricsStyle style,
    required HomePalette palette,
    Duration? lineEnd,
  }) {
    final lineKey = ValueKey('music-now-playing-line-$index');
    if (line.isBlank) {
      return KeyedSubtree(
        key: _lineAnchorKey(index),
        child: Padding(
          key: lineKey,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            '',
            style: TextStyle(fontSize: 12, height: 1.2, color: palette.muted),
          ),
        ),
      );
    }
    final Widget text;
    if (synced && active) {
      // 活动行依赖播放进度（逐字渐变）；positionTick 高频 tick 时仅重建这一行。
      text = AnimatedBuilder(
        animation: widget.player.positionTick,
        builder: (context, _) => _buildLineText(
          index,
          line,
          active: true,
          synced: true,
          style: style,
          palette: palette,
          lineEnd: lineEnd,
        ),
      );
    } else {
      text = _buildLineText(
        index,
        line,
        active: active,
        synced: synced,
        style: style,
        palette: palette,
        lineEnd: lineEnd,
      );
    }
    if (!synced) {
      return Padding(
        key: lineKey,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: text,
      );
    }
    return KeyedSubtree(
      key: _lineAnchorKey(index),
      child: Semantics(
        container: true,
        selected: active,
        button: true,
        label: line.text,
        excludeSemantics: true,
        onTap: () => _seekTo(line),
        child: InkWell(
          key: lineKey,
          borderRadius: BorderRadius.circular(8),
          onTap: () => _seekTo(line),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: text,
          ),
        ),
      ),
    );
  }

  Widget _buildLines(
    LrcDocument document,
    HomePalette palette,
    MusicLyricsStyle style,
  ) {
    final synced = document.synced;
    final activeIndex = synced ? _activeLine : -1;
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < document.lines.length; i++)
            _buildLine(
              i,
              document.lines[i],
              synced: synced,
              active: i == activeIndex,
              style: style,
              palette: palette,
              lineEnd: synced ? document.nextLineStart(i) : null,
            ),
        ],
      ),
    );
  }

  Widget _buildLyricsArea(
    HomePalette palette,
    AppLocalizations l10n,
    MusicLyricsStyle style,
  ) {
    if (_loading) return _buildLoading(palette, l10n);
    final document = _document;
    if (document == null || document.isEmpty) {
      return _buildEmpty(palette, l10n);
    }
    return _buildLines(document, palette, style);
  }

  // ---------------------------------------------------------------------------
  // 黑胶唱片视图
  // ---------------------------------------------------------------------------

  /// 居中自绘黑胶唱片 + 中心圆形专辑封面（随控制器匀速旋转）。
  ///
  /// 封面缺失/读取失败/空路径回退图标；e-ink 下使用黑白高对比绘制且无阴影。
  Widget _buildDiscView(HomePalette palette, AppLocalizations l10n) {
    final eink = palette.eink;
    final coverPath = widget.player.current?.coverPath ?? '';
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 320.0;
          final maxHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 320.0;
          final available = math.max(
            0.0,
            math.min(maxWidth - 24, maxHeight - 16),
          );
          final discSize = math.min(available * 0.92, 320.0);
          final coverSize = discSize * 0.40;
          final fallback = Center(
            child: Icon(
              LucideIcons.disc,
              size: math.max(16.0, coverSize * 0.42),
              color: eink ? Colors.black : Colors.white70,
            ),
          );
          // 墨水屏保持黑白高对比：不显示彩色专辑封面，中心回退为唱片占位图标。
          final Widget coverChild = eink || coverPath.isEmpty
              ? fallback
              : Image.file(
                  File(coverPath),
                  fit: BoxFit.cover,
                  cacheWidth: 384,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => fallback,
                );
          final cover = Container(
            key: const ValueKey('music-now-playing-disc-cover'),
            width: coverSize,
            height: coverSize,
            decoration: BoxDecoration(
              color: eink ? Colors.white : const Color(0xFF232838),
              shape: BoxShape.circle,
              border: Border.all(
                color: eink
                    ? Colors.black
                    : Colors.white.withValues(alpha: 0.38),
                width: eink ? 2.0 : 1.0,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: coverChild,
          );
          return Center(
            child: SizedBox(
              key: const ValueKey('music-now-playing-disc'),
              width: discSize,
              height: discSize,
              // 阴影固定在静态外层，不随唱片旋转而改变光照方向。
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: eink
                      ? const <BoxShadow>[]
                      : <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.32),
                            blurRadius: discSize * 0.045,
                            offset: Offset(0, discSize * 0.018),
                          ),
                        ],
                ),
                child: RotationTransition(
                  key: const ValueKey('music-now-playing-disc-rotor'),
                  turns: _discController,
                  child: CustomPaint(
                    painter: _VinylDiscPainter(eink: eink),
                    child: Center(child: cover),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 显示区域（顶栏与底部控制之间）：唱片/歌词双视图与切换手势。
  ///
  /// 开启黑胶唱片设置且当前有曲目时可切换：唱片视图点击唱片或空白区域进
  /// 入歌词；歌词视图点击空白区域返回唱片；内部按钮/歌词行点击优先命中，
  /// 不触发切换。未开启或空态时不暴露切换语义。
  Widget _buildDisplaySurface({
    required HomePalette palette,
    required AppLocalizations l10n,
    required MusicLyricsStyle style,
    required MusicPlaybackStyle playbackStyle,
    required bool eink,
    required bool vinylEnabled,
    required bool showDisc,
  }) {
    final toggleable = vinylEnabled && widget.player.current != null;
    final classicCoverVisible =
        !showDisc && !eink && playbackStyle == MusicPlaybackStyle.classic;
    final content = Column(
      children: [
        if (classicCoverVisible) _buildClassicCover(),
        Expanded(
          child: showDisc
              ? _buildDiscView(palette, l10n)
              : _buildLyricsArea(palette, l10n, style),
        ),
      ],
    );
    final Widget surface = GestureDetector(
      key: const ValueKey('music-now-playing-surface'),
      behavior: HitTestBehavior.opaque,
      onTap: toggleable ? _toggleDisplayMode : null,
      child: content,
    );
    if (!toggleable) return surface;
    return Semantics(
      container: true,
      button: true,
      label: showDisc ? l10n.musicVinylShowLyrics : l10n.musicVinylShowRecord,
      child: surface,
    );
  }

  // ---------------------------------------------------------------------------
  // 底部播放控制
  // ---------------------------------------------------------------------------

  Widget _buildBottomControls(
    HomePalette palette,
    AppLocalizations l10n,
    bool eink,
  ) {
    final track = widget.player.current;
    final playing = widget.player.playing;
    final ink = eink ? Colors.black : Colors.white;
    final muted = eink ? Colors.black : Colors.white70;
    final accent = palette.accentFill;
    final duration = widget.player.duration;
    final totalMs = duration.inMilliseconds;
    final position = widget.player.position;
    final sliderValue =
        _dragValue ??
        (totalMs <= 0
            ? 0.0
            : (position.inMilliseconds / totalMs).clamp(0.0, 1.0));
    final sliderEnabled = track != null && totalMs > 0;
    final inactiveTrack = eink
        ? _einkInactiveTrackColor
        : Colors.white.withValues(alpha: 0.28);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (track != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  if (!eink && track.coverPath.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Image.file(
                            File(track.coverPath),
                            fit: BoxFit.cover,
                            cacheWidth: 96,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => Icon(
                              LucideIcons.audio_lines,
                              size: 20,
                              color: muted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: ink,
                          ),
                        ),
                        if (track.subtitle.isNotEmpty)
                          Text(
                            track.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: accent,
              inactiveTrackColor: inactiveTrack,
              thumbColor: accent,
              overlayColor: accent.withValues(alpha: 0.16),
              disabledActiveTrackColor: inactiveTrack,
              disabledInactiveTrackColor: inactiveTrack,
              disabledThumbColor: eink
                  ? _einkInactiveTrackColor
                  : Colors.white.withValues(alpha: 0.4),
            ),
            child: Slider(
              key: const ValueKey('music-now-playing-progress'),
              value: sliderValue,
              onChanged: sliderEnabled
                  ? (value) => setState(() => _dragValue = value)
                  : null,
              onChangeEnd: sliderEnabled
                  ? (value) => unawaited(_seekFromSlider(duration, value))
                  : null,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _formatNowPlayingMs(position.inMilliseconds),
                    style: TextStyle(fontSize: 11.5, color: muted),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    _formatNowPlayingMs(totalMs),
                    style: TextStyle(fontSize: 11.5, color: muted),
                  ),
                ),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                key: const ValueKey('music-now-playing-play-mode'),
                tooltip: l10n.musicPlayModeCurrent(
                  musicPlaybackModeLabel(
                    l10n,
                    widget.player.playbackSettings.mode,
                  ),
                ),
                color:
                    widget.player.playbackSettings.mode ==
                        MusicPlaybackMode.list
                    ? ink
                    : accent,
                disabledColor: ink.withValues(alpha: 0.32),
                onPressed: track == null
                    ? null
                    : () => unawaited(
                        widget.player.updatePlaybackSettings(
                          widget.player.playbackSettings.copyWith(
                            mode: widget.player.playbackSettings.mode.next,
                          ),
                        ),
                      ),
                icon: Icon(
                  musicPlaybackModeIcon(widget.player.playbackSettings.mode),
                  size: 22,
                ),
              ),
              IconButton(
                key: const ValueKey('music-now-playing-previous'),
                tooltip: l10n.musicLibraryPrevious,
                color: ink,
                disabledColor: ink.withValues(alpha: 0.32),
                onPressed: widget.player.hasPrevious
                    ? widget.player.previous
                    : null,
                icon: const Icon(LucideIcons.skip_back, size: 24),
              ),
              const SizedBox(width: 12),
              IconButton(
                key: const ValueKey('music-now-playing-play-toggle'),
                tooltip: playing
                    ? l10n.musicLibraryPause
                    : l10n.musicLibraryPlay,
                color: accent,
                disabledColor: accent.withValues(alpha: 0.32),
                onPressed: track == null ? null : widget.player.toggle,
                icon: Icon(
                  playing ? LucideIcons.pause : LucideIcons.play,
                  size: 30,
                ),
              ),
              const SizedBox(width: 12),
              IconButton(
                key: const ValueKey('music-now-playing-next'),
                tooltip: l10n.musicLibraryNext,
                color: ink,
                disabledColor: ink.withValues(alpha: 0.32),
                onPressed: widget.player.hasNext ? widget.player.next : null,
                icon: const Icon(LucideIcons.skip_forward, size: 24),
              ),
              IconButton(
                key: const ValueKey('music-now-playing-playback-settings'),
                tooltip: l10n.musicPlaybackSettingsTitle,
                color: ink,
                disabledColor: ink.withValues(alpha: 0.32),
                onPressed: _openPlaybackSettings,
                icon: const Icon(LucideIcons.settings_2, size: 20),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final eink = palette.eink;
    final background = _appearance.background.value;
    final playbackStyle = _appearance.playbackStyle.value;
    final style = _appearance.lyricsStyle.value;
    final transparency = normalizeMusicLyricBackgroundTransparency(
      style.backgroundTransparency,
    );
    final scrimOpacity = 1.0 - transparency;
    final showBackdrop = !eink && playbackStyle != MusicPlaybackStyle.minimal;
    final showSpectrum = !eink && playbackStyle == MusicPlaybackStyle.immersive;
    return Scaffold(
      key: const ValueKey('music-now-playing-page'),
      backgroundColor: eink ? Colors.white : Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (!eink && playbackStyle == MusicPlaybackStyle.minimal)
            const Positioned.fill(
              child: ColoredBox(
                key: ValueKey('music-now-playing-minimal-backdrop'),
                color: Color(0xFF0B0C10),
              ),
            ),
          if (showBackdrop) ...[
            _buildBackground(background),
            if (transparency > 0.0)
              Positioned.fill(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Opacity(
                      key: const ValueKey('music-now-playing-cover-blur'),
                      opacity: transparency,
                      child: _buildBlurredCoverLayer(context, background),
                    ),
                  ),
                ),
              ),
            if (scrimOpacity > 0.001)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('music-now-playing-scrim'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.black.withValues(alpha: 0.28 * scrimOpacity),
                          Colors.black.withValues(alpha: 0.30 * scrimOpacity),
                          Colors.black.withValues(alpha: 0.78 * scrimOpacity),
                        ],
                        stops: const <double>[0.0, 0.5, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
          ],
          if (showSpectrum)
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<MusicSpectrumState>(
                  valueListenable: _spectrum.state,
                  builder: (context, spectrumState, _) {
                    if (!spectrumState.active || spectrumState.bars.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return ValueListenableBuilder<MusicSpectrumStyle>(
                      valueListenable: _appearance.spectrumStyle,
                      builder: (context, spectrumStyle, _) => RepaintBoundary(
                        child: CustomPaint(
                          key: const ValueKey('music-now-playing-spectrum'),
                          painter: SpectrumVisualizerPainter(
                            form: spectrumStyle.form,
                            bars: spectrumState.bars,
                            colors: resolveSpectrumColors(
                              spectrumStyle.colorMode,
                              palette,
                              coverColors: _coverColors,
                            ),
                            opacity: 0.32,
                          ),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, outer) {
                final width = math.min(outer.maxWidth, 640.0);
                final height = outer.maxHeight;
                final maxBottomHeight = height.isFinite ? height * 0.5 : 360.0;
                return Center(
                  child: SizedBox(
                    width: width,
                    height: height.isFinite ? height : null,
                    child: Column(
                      children: [
                        _buildTopBar(palette, l10n, eink),
                        Expanded(
                          child: _buildDisplaySurface(
                            palette: palette,
                            l10n: l10n,
                            style: style,
                            playbackStyle: playbackStyle,
                            eink: eink,
                            vinylEnabled: _appearance.vinylDisc.value,
                            showDisc:
                                _showDisc &&
                                _appearance.vinylDisc.value &&
                                widget.player.current != null,
                          ),
                        ),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: maxBottomHeight,
                          ),
                          child: SingleChildScrollView(
                            physics: const ClampingScrollPhysics(),
                            child: AnimatedBuilder(
                              animation: widget.player,
                              builder: (context, _) =>
                                  _buildBottomControls(palette, l10n, eink),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (_feedbackMessage != null)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 56,
              left: 0,
              right: 0,
              child: _buildFeedback(palette, _feedbackMessage!),
            ),
        ],
      ),
    );
  }
}

String _formatNowPlayingMs(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

Color _appearanceSwatchColor(MusicLyricColor color, HomePalette palette) {
  switch (color) {
    case MusicLyricColor.auto:
      return palette.accentFill;
    case MusicLyricColor.white:
      return const Color(0xFFFFFFFF);
    case MusicLyricColor.pink:
      return const Color(0xFFFF8FB1);
    case MusicLyricColor.red:
      return const Color(0xFFFF6B6B);
    case MusicLyricColor.orange:
      return const Color(0xFFFFB067);
    case MusicLyricColor.yellow:
      return const Color(0xFFFFE36E);
    case MusicLyricColor.green:
      return const Color(0xFF7DE2A0);
    case MusicLyricColor.cyan:
      return const Color(0xFF62E0E6);
    case MusicLyricColor.blue:
      return const Color(0xFF7FB5FF);
    case MusicLyricColor.purple:
      return const Color(0xFFB99CFF);
  }
}

String _colorLabel(AppLocalizations l10n, MusicLyricColor color) {
  switch (color) {
    case MusicLyricColor.auto:
      return l10n.musicNowPlayingColorAuto;
    case MusicLyricColor.white:
      return l10n.musicNowPlayingColorWhite;
    case MusicLyricColor.pink:
      return l10n.musicNowPlayingColorPink;
    case MusicLyricColor.red:
      return l10n.musicNowPlayingColorRed;
    case MusicLyricColor.orange:
      return l10n.musicNowPlayingColorOrange;
    case MusicLyricColor.yellow:
      return l10n.musicNowPlayingColorYellow;
    case MusicLyricColor.green:
      return l10n.musicNowPlayingColorGreen;
    case MusicLyricColor.cyan:
      return l10n.musicNowPlayingColorCyan;
    case MusicLyricColor.blue:
      return l10n.musicNowPlayingColorBlue;
    case MusicLyricColor.purple:
      return l10n.musicNowPlayingColorPurple;
  }
}

String _fontSizeLabel(AppLocalizations l10n, MusicLyricFontSize size) {
  switch (size) {
    case MusicLyricFontSize.small:
      return l10n.musicNowPlayingStyleSizeSmall;
    case MusicLyricFontSize.medium:
      return l10n.musicNowPlayingStyleSizeMedium;
    case MusicLyricFontSize.large:
      return l10n.musicNowPlayingStyleSizeLarge;
  }
}

TextAlign _lyricTextAlign(MusicLyricAlignment alignment) {
  switch (alignment) {
    case MusicLyricAlignment.left:
      return TextAlign.left;
    case MusicLyricAlignment.center:
      return TextAlign.center;
    case MusicLyricAlignment.right:
      return TextAlign.right;
  }
}

Alignment _lyricBoxAlignment(MusicLyricAlignment alignment) {
  switch (alignment) {
    case MusicLyricAlignment.left:
      return Alignment.centerLeft;
    case MusicLyricAlignment.center:
      return Alignment.center;
    case MusicLyricAlignment.right:
      return Alignment.centerRight;
  }
}

String _fontFamilyLabel(AppLocalizations l10n, MusicLyricFontFamily family) {
  switch (family) {
    case MusicLyricFontFamily.system:
      return l10n.musicNowPlayingStyleFontSystem;
    case MusicLyricFontFamily.serif:
      return l10n.musicNowPlayingStyleFontSerif;
    case MusicLyricFontFamily.mono:
      return l10n.musicNowPlayingStyleFontMono;
  }
}

String _alignmentLabel(AppLocalizations l10n, MusicLyricAlignment alignment) {
  switch (alignment) {
    case MusicLyricAlignment.left:
      return l10n.musicNowPlayingStyleAlignLeft;
    case MusicLyricAlignment.center:
      return l10n.musicNowPlayingStyleAlignCenter;
    case MusicLyricAlignment.right:
      return l10n.musicNowPlayingStyleAlignRight;
  }
}

String _presetLabel(AppLocalizations l10n, String presetId) {
  switch (presetId) {
    case 'dusk':
      return l10n.musicNowPlayingBackgroundDusk;
    case 'ocean':
      return l10n.musicNowPlayingBackgroundOcean;
    case 'forest':
      return l10n.musicNowPlayingBackgroundForest;
    case 'sunset':
      return l10n.musicNowPlayingBackgroundSunset;
    case 'midnight':
      return l10n.musicNowPlayingBackgroundMidnight;
    case 'sakura':
      return l10n.musicNowPlayingBackgroundSakura;
    case 'mist':
      return l10n.musicNowPlayingBackgroundMist;
    case 'aurora':
    default:
      return l10n.musicNowPlayingBackgroundAurora;
  }
}

String _playbackStyleLabel(AppLocalizations l10n, MusicPlaybackStyle style) {
  switch (style) {
    case MusicPlaybackStyle.immersive:
      return l10n.musicPlaybackStyleImmersive;
    case MusicPlaybackStyle.classic:
      return l10n.musicPlaybackStyleClassic;
    case MusicPlaybackStyle.minimal:
      return l10n.musicPlaybackStyleMinimal;
  }
}

IconData _playbackStyleIcon(MusicPlaybackStyle style) {
  switch (style) {
    case MusicPlaybackStyle.immersive:
      return LucideIcons.sparkles;
    case MusicPlaybackStyle.classic:
      return LucideIcons.disc;
    case MusicPlaybackStyle.minimal:
      return LucideIcons.minimize_2;
  }
}

/// 歌词样式底部面板：字号、基础/高亮颜色、逐字渐变开关与恢复默认。
class _LyricsStyleSheet extends StatelessWidget {
  const _LyricsStyleSheet({required this.appearance});

  final MusicAppearanceStore appearance;

  void _apply(MusicLyricsStyle style) {
    if (appearance.lyricsStyle.value == style) return;
    unawaited(appearance.setLyricsStyle(style));
  }

  Widget _sectionTitle(String text, HomePalette palette) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.ink,
    ),
  );

  Widget _colorStrip({
    required HomePalette palette,
    required AppLocalizations l10n,
    required MusicLyricColor selected,
    required String keyPrefix,
    required ValueChanged<MusicLyricColor> onSelect,
  }) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final color in MusicLyricColor.values)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: _ColorSwatch(
                swatchKey: ValueKey('$keyPrefix-${color.name}'),
                dotColor: _appearanceSwatchColor(color, palette),
                label: _colorLabel(l10n, color),
                selected: selected == color,
                palette: palette,
                onTap: () => onSelect(color),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: palette.line,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  header: true,
                  label: l10n.musicNowPlayingStyleTitle,
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.musicNowPlayingStyleTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('music-style-close'),
                tooltip: l10n.musicLyricsClose,
                onPressed: () => Navigator.maybePop(context),
                icon: Icon(LucideIcons.x, size: 20, color: palette.ink),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    final traditional = AppLocaleService.instance.isTraditionalChinese;
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxHeight = constraints.hasBoundedHeight
              ? math.min(constraints.maxHeight * 0.85, 720.0)
              : 720.0;
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
            child: Material(
              key: const ValueKey('music-lyrics-style-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: ValueListenableBuilder<MusicLyricsStyle>(
                  valueListenable: appearance.lyricsStyle,
                  builder: (context, style, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(context, palette, l10n),
                      Divider(height: 0.8, thickness: 0.8, color: palette.line),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _sectionTitle(
                                l10n.musicNowPlayingStyleFont,
                                palette,
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  for (final family
                                      in MusicLyricFontFamily.values)
                                    ChoiceChip(
                                      key: ValueKey(
                                        'music-style-font-${family.name}',
                                      ),
                                      label: Text(
                                        _fontFamilyLabel(l10n, family),
                                        style: TextStyle(
                                          fontFamily: musicLyricFontFamilyName(
                                            family,
                                            traditional: traditional,
                                          ),
                                          fontFamilyFallback:
                                              musicLyricFontFamilyFallback(
                                                family,
                                                traditional: traditional,
                                              ),
                                        ),
                                      ),
                                      selected: style.fontFamily == family,
                                      onSelected: (_) => _apply(
                                        style.copyWith(fontFamily: family),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              _sectionTitle(
                                l10n.musicNowPlayingStyleFontSize,
                                palette,
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  for (final size in MusicLyricFontSize.values)
                                    ChoiceChip(
                                      key: ValueKey(
                                        'music-style-size-${size.name}',
                                      ),
                                      label: Text(_fontSizeLabel(l10n, size)),
                                      selected: style.fontSize == size,
                                      onSelected: (_) => _apply(
                                        style.copyWith(fontSize: size),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              _sectionTitle(
                                l10n.musicNowPlayingStyleAlign,
                                palette,
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: [
                                  for (final alignment
                                      in MusicLyricAlignment.values)
                                    ChoiceChip(
                                      key: ValueKey(
                                        'music-style-align-${alignment.name}',
                                      ),
                                      label: Text(
                                        _alignmentLabel(l10n, alignment),
                                      ),
                                      selected: style.alignment == alignment,
                                      onSelected: (_) => _apply(
                                        style.copyWith(alignment: alignment),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              _sectionTitle(
                                l10n.musicNowPlayingStyleBackground,
                                palette,
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        activeTrackColor: palette.accentFill,
                                        inactiveTrackColor: palette.line,
                                        thumbColor: palette.accentFill,
                                        overlayColor: palette.accentFill
                                            .withValues(alpha: 0.16),
                                        // 旁侧已有实时百分比读数；label 仅作
                                        // 语义名称，不弹“背景透明度”气泡。
                                        showValueIndicator:
                                            ShowValueIndicator.never,
                                      ),
                                      child: Slider(
                                        key: const ValueKey(
                                          'music-style-bg-transparency',
                                        ),
                                        label:
                                            l10n.musicNowPlayingStyleBackground,
                                        value:
                                            normalizeMusicLyricBackgroundTransparency(
                                              style.backgroundTransparency,
                                            ),
                                        min: 0,
                                        max: 1,
                                        divisions: 10,
                                        semanticFormatterCallback: (value) =>
                                            '${(value * 100).round()}%',
                                        onChanged: (value) => _apply(
                                          style.copyWith(
                                            backgroundTransparency: value,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ExcludeSemantics(
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                      ),
                                      child: Text(
                                        '${(normalizeMusicLyricBackgroundTransparency(style.backgroundTransparency) * 100).round()}%',
                                        key: const ValueKey(
                                          'music-style-bg-transparency-value',
                                        ),
                                        maxLines: 1,
                                        softWrap: false,
                                        textAlign: TextAlign.right,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: palette.ink,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                l10n.musicNowPlayingStyleBackgroundHint,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.3,
                                  color: palette.muted,
                                ),
                              ),
                              const SizedBox(height: 16),
                              _sectionTitle(
                                l10n.musicNowPlayingStyleBaseColor,
                                palette,
                              ),
                              const SizedBox(height: 8),
                              _colorStrip(
                                palette: palette,
                                l10n: l10n,
                                selected: style.baseColor,
                                keyPrefix: 'music-style-base',
                                onSelect: (color) =>
                                    _apply(style.copyWith(baseColor: color)),
                              ),
                              const SizedBox(height: 16),
                              _sectionTitle(
                                l10n.musicNowPlayingStyleHighlightColor,
                                palette,
                              ),
                              const SizedBox(height: 8),
                              _colorStrip(
                                palette: palette,
                                l10n: l10n,
                                selected: style.highlightColor,
                                keyPrefix: 'music-style-highlight',
                                onSelect: (color) => _apply(
                                  style.copyWith(highlightColor: color),
                                ),
                              ),
                              const SizedBox(height: 12),
                              SwitchListTile(
                                key: const ValueKey(
                                  'music-style-karaoke-toggle',
                                ),
                                contentPadding: EdgeInsets.zero,
                                value: style.karaokeGradient,
                                activeThumbColor: palette.accentFill,
                                onChanged: (value) => _apply(
                                  style.copyWith(karaokeGradient: value),
                                ),
                                title: Text(
                                  l10n.musicNowPlayingStyleKaraoke,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: palette.ink,
                                  ),
                                ),
                                subtitle: Text(
                                  l10n.musicNowPlayingStyleKaraokeHint,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.3,
                                    color: palette.muted,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: OutlinedButton.icon(
                                  key: const ValueKey('music-style-reset'),
                                  onPressed: () =>
                                      _apply(const MusicLyricsStyle()),
                                  icon: const Icon(
                                    LucideIcons.rotate_ccw,
                                    size: 18,
                                  ),
                                  label: Text(l10n.musicNowPlayingStyleReset),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.swatchKey,
    required this.dotColor,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final Key swatchKey;
  final Color dotColor;
  final String label;
  final bool selected;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: swatchKey,
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? palette.ink : palette.line,
                    width: selected ? 2.5 : 1,
                  ),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: const BoxDecoration(
                            color: Colors.black38,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            LucideIcons.check,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: selected ? palette.ink : palette.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 播放外观底部面板：播放样式、默认播放背景预设 / 当前曲目封面 / 自定义图片。
class _BackgroundSheet extends StatefulWidget {
  const _BackgroundSheet({required this.appearance, required this.imagePicker});

  final MusicAppearanceStore appearance;
  final MusicImagePicker imagePicker;

  @override
  State<_BackgroundSheet> createState() => _BackgroundSheetState();
}

class _BackgroundSheetState extends State<_BackgroundSheet> {
  bool _busy = false;
  String? _message;

  Future<void> _selectPreset(String presetId) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.appearance.setBackground(
        MusicBackground(kind: MusicBackgroundKind.preset, presetId: presetId),
      );
      if (!mounted) return;
      Navigator.of(context).maybePop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _message = l10n.musicNowPlayingBackgroundPickFailed);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _selectPlaybackStyle(MusicPlaybackStyle style) async {
    if (_busy || style == widget.appearance.playbackStyle.value) return;
    try {
      await widget.appearance.setPlaybackStyle(style);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _message = AppLocalizations.of(
          context,
        ).musicNowPlayingBackgroundPickFailed,
      );
    }
  }

  Widget _styleChip({
    required MusicPlaybackStyle style,
    required MusicPlaybackStyle selected,
    required HomePalette palette,
    required AppLocalizations l10n,
    required bool enabled,
  }) {
    final isSelected = style == selected;
    final label = _playbackStyleLabel(l10n, style);
    final onTap = enabled ? () => _selectPlaybackStyle(style) : null;
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: ChoiceChip(
        key: ValueKey('music-playback-style-${style.name}'),
        avatar: Icon(
          _playbackStyleIcon(style),
          size: 16,
          color: isSelected ? palette.onAccent : palette.ink,
        ),
        label: Text(label),
        selected: isSelected,
        showCheckmark: false,
        onSelected: onTap == null ? null : (_) => onTap(),
        labelStyle: TextStyle(
          fontSize: 13,
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          color: isSelected ? palette.onAccent : palette.ink,
        ),
        selectedColor: palette.accentFill,
        backgroundColor: palette.surface,
        disabledColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        side: BorderSide(
          color: isSelected ? palette.accentFill : palette.line,
          width: 0.8,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Future<void> _selectCover(MusicBackground current) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    final presetId = MusicBackground.presetIds.contains(current.presetId)
        ? current.presetId
        : MusicBackground.defaultPresetId;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await widget.appearance.setBackground(
        MusicBackground(kind: MusicBackgroundKind.cover, presetId: presetId),
      );
      if (!mounted) return;
      Navigator.of(context).maybePop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _message = l10n.musicNowPlayingBackgroundPickFailed);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _pickCustom() async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      MusicImagePick? pick;
      try {
        pick = await widget.imagePicker.pickImage(
          chooserTitle: l10n.musicNowPlayingBackgroundCustom,
        );
      } on PlatformException catch (error) {
        if (!mounted) return;
        setState(
          () => _message = error.code == 'IMAGE_TOO_LARGE'
              ? l10n.musicNowPlayingBackgroundTooLarge
              : l10n.musicNowPlayingBackgroundPickFailed,
        );
        return;
      } catch (_) {
        if (!mounted) return;
        setState(() => _message = l10n.musicNowPlayingBackgroundPickFailed);
        return;
      }
      if (!mounted || pick == null) return;
      if (pick.bytes.length > kMaxMusicBackgroundBytes) {
        setState(() => _message = l10n.musicNowPlayingBackgroundTooLarge);
        return;
      }
      String? path;
      try {
        path = await widget.appearance.importCustomBackground(
          pick.bytes,
          pick.name,
        );
      } catch (_) {
        path = null;
      }
      if (!mounted) return;
      if (path == null || path.isEmpty) {
        setState(() => _message = l10n.musicNowPlayingBackgroundPickFailed);
        return;
      }
      Navigator.of(context).maybePop();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Widget _buildHeader(
    BuildContext context,
    HomePalette palette,
    AppLocalizations l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: palette.line,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  container: true,
                  header: true,
                  label: l10n.musicNowPlayingAppearanceTitle,
                  child: ExcludeSemantics(
                    child: Text(
                      l10n.musicNowPlayingAppearanceTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('music-background-close'),
                tooltip: l10n.musicLyricsClose,
                onPressed: () => Navigator.maybePop(context),
                icon: Icon(LucideIcons.x, size: 20, color: palette.ink),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(HomePalette palette, String message) {
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('music-background-feedback'),
        width: double.infinity,
        color: palette.soft,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Text(
          message,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, height: 1.35, color: palette.ink),
        ),
      ),
    );
  }

  Widget _presetTile(
    MusicBackground current,
    String presetId,
    HomePalette palette,
    AppLocalizations l10n, {
    bool enabled = true,
  }) {
    final selected =
        current.kind == MusicBackgroundKind.preset &&
        current.presetId == presetId;
    final label = _presetLabel(l10n, presetId);
    final onTap = (_busy || !enabled) ? null : () => _selectPreset(presetId);
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('music-background-preset-$presetId'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: AspectRatio(
                    aspectRatio: 16 / 10,
                    child: Image.asset(
                      'assets/music/backgrounds/$presetId.jpg',
                      fit: BoxFit.cover,
                      cacheWidth: 240,
                      errorBuilder: (_, _, _) =>
                          ColoredBox(color: palette.soft),
                    ),
                  ),
                ),
                if (selected)
                  Positioned(
                    right: 4,
                    top: 4,
                    child: Container(
                      padding: const EdgeInsets.all(2),
                      decoration: const BoxDecoration(
                        color: Colors.black54,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: palette.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _optionTile({
    required Key tileKey,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
    required HomePalette palette,
  }) {
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        key: tileKey,
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: 22, color: palette.ink),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: palette.ink,
                  ),
                ),
              ),
              if (selected)
                Icon(Icons.check, size: 20, color: palette.accentFill),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final l10n = AppLocalizations.of(context);
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxHeight = constraints.hasBoundedHeight
              ? math.min(constraints.maxHeight * 0.85, 720.0)
              : 720.0;
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
            child: Material(
              key: const ValueKey('music-background-sheet'),
              color: palette.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: ValueListenableBuilder<MusicPlaybackStyle>(
                  valueListenable: widget.appearance.playbackStyle,
                  builder: (context, playbackStyle, _) {
                    final minimal = playbackStyle == MusicPlaybackStyle.minimal;
                    return ValueListenableBuilder<MusicBackground>(
                      valueListenable: widget.appearance.background,
                      builder: (context, background, _) => Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildHeader(context, palette, l10n),
                          if (_message != null)
                            _buildMessage(palette, _message!),
                          if (!minimal &&
                              normalizeMusicLyricBackgroundTransparency(
                                    widget
                                        .appearance
                                        .lyricsStyle
                                        .value
                                        .backgroundTransparency,
                                  ) >
                                  0.0)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                              child: Text(
                                l10n.musicNowPlayingBackgroundBlurNote,
                                key: const ValueKey(
                                  'music-background-blur-note',
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.35,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          Divider(
                            height: 0.8,
                            thickness: 0.8,
                            color: palette.line,
                          ),
                          Flexible(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                12,
                                20,
                                20,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    l10n.musicPlaybackStyleTitle,
                                    key: const ValueKey(
                                      'music-playback-style-title',
                                    ),
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    l10n.musicPlaybackStyleHint,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: palette.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      for (final style
                                          in MusicPlaybackStyle.values)
                                        _styleChip(
                                          style: style,
                                          selected: playbackStyle,
                                          palette: palette,
                                          l10n: l10n,
                                          enabled: !_busy,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Divider(
                                    height: 0.8,
                                    thickness: 0.8,
                                    color: palette.line,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    l10n.musicNowPlayingBackgroundTitle,
                                    key: const ValueKey(
                                      'music-background-section-title',
                                    ),
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: palette.ink,
                                    ),
                                  ),
                                  if (minimal)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: Text(
                                        l10n.musicPlaybackStyleMinimalBackgroundNote,
                                        key: const ValueKey(
                                          'music-background-minimal-note',
                                        ),
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.35,
                                          color: palette.muted,
                                        ),
                                      ),
                                    ),
                                  const SizedBox(height: 0),
                                  Opacity(
                                    opacity: minimal ? 0.45 : 1.0,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        LayoutBuilder(
                                          builder: (context, constraints) {
                                            final columns =
                                                constraints.maxWidth < 330
                                                ? 3
                                                : 4;
                                            const spacing = 10.0;
                                            final tileWidth =
                                                (constraints.maxWidth -
                                                    spacing * (columns - 1)) /
                                                columns;
                                            return Wrap(
                                              spacing: spacing,
                                              runSpacing: 10,
                                              children: [
                                                for (final presetId
                                                    in MusicBackground
                                                        .presetIds)
                                                  SizedBox(
                                                    width: tileWidth,
                                                    child: _presetTile(
                                                      background,
                                                      presetId,
                                                      palette,
                                                      l10n,
                                                      enabled: !minimal,
                                                    ),
                                                  ),
                                              ],
                                            );
                                          },
                                        ),
                                        const SizedBox(height: 12),
                                        _optionTile(
                                          tileKey: const ValueKey(
                                            'music-background-cover',
                                          ),
                                          icon: LucideIcons.disc,
                                          label: l10n
                                              .musicNowPlayingBackgroundCover,
                                          selected:
                                              background.kind ==
                                              MusicBackgroundKind.cover,
                                          onTap: minimal || _busy
                                              ? null
                                              : () => _selectCover(background),
                                          palette: palette,
                                        ),
                                        const SizedBox(height: 4),
                                        _optionTile(
                                          tileKey: const ValueKey(
                                            'music-background-custom',
                                          ),
                                          icon: LucideIcons.image_plus,
                                          label: l10n
                                              .musicNowPlayingBackgroundCustom,
                                          selected:
                                              background.kind ==
                                              MusicBackgroundKind.custom,
                                          onTap: minimal || _busy
                                              ? null
                                              : _pickCustom,
                                          palette: palette,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Divider(
                                    height: 0.8,
                                    thickness: 0.8,
                                    color: palette.line,
                                  ),
                                  const SizedBox(height: 8),
                                  ValueListenableBuilder<bool>(
                                    valueListenable:
                                        widget.appearance.vinylDisc,
                                    builder: (context, vinylEnabled, _) =>
                                        SwitchListTile(
                                          key: const ValueKey(
                                            'music-vinyl-disc-toggle',
                                          ),
                                          contentPadding: EdgeInsets.zero,
                                          value: vinylEnabled,
                                          // 与播放设置开关一致：墨水屏开=黑轨
                                          // 白滑块，关=白轨黑描边黑滑块。
                                          activeThumbColor: palette.onAccent,
                                          activeTrackColor: palette.accentFill,
                                          inactiveThumbColor: palette.eink
                                              ? palette.ink
                                              : palette.surface,
                                          inactiveTrackColor: palette.eink
                                              ? palette.surface
                                              : palette.line,
                                          trackOutlineColor:
                                              WidgetStatePropertyAll<Color>(
                                                palette.line,
                                              ),
                                          onChanged: _busy
                                              ? null
                                              : (value) => unawaited(
                                                  widget.appearance
                                                      .setVinylDisc(value),
                                                ),
                                          title: Text(
                                            l10n.musicVinylDiscTitle,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: palette.ink,
                                            ),
                                          ),
                                          subtitle: Text(
                                            l10n.musicVinylDiscHint,
                                            style: TextStyle(
                                              fontSize: 12,
                                              height: 1.3,
                                              color: palette.muted,
                                            ),
                                          ),
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 自绘黑胶唱片：深色盘体、同心纹路、高光与浅阴影；e-ink 下为黑白高对比。
class _VinylDiscPainter extends CustomPainter {
  const _VinylDiscPainter({required this.eink});

  final bool eink;

  static const Color _bodyColor = Color(0xFF14151A);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2;
    if (radius <= 0) return;

    // 盘体与外沿描边。
    canvas.drawCircle(
      center,
      radius * 0.94,
      Paint()..color = eink ? Colors.black : _bodyColor,
    );
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, radius * 0.02)
      ..color = eink ? Colors.white : Colors.white.withValues(alpha: 0.16);
    canvas.drawCircle(center, radius * 0.92, rimPaint);

    // 同心纹路（0.86R → 0.50R）。
    const grooveCount = 8;
    for (var i = 0; i < grooveCount; i++) {
      final t = i / (grooveCount - 1);
      final grooveRadius = radius * (0.86 - t * 0.36);
      final groovePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.8, radius * (i.isEven ? 0.016 : 0.01))
        ..color = eink
            ? (i.isEven ? Colors.white : Colors.white.withValues(alpha: 0.65))
            : Colors.white.withValues(alpha: i.isEven ? 0.14 : 0.06);
      canvas.drawCircle(center, grooveRadius, groovePaint);
    }

    // 高光弧与对侧短高光（随唱片旋转可见）。
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius * 0.72),
      -math.pi * 0.78,
      math.pi * 0.36,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = radius * 0.11
        ..color = eink ? Colors.white : Colors.white.withValues(alpha: 0.15),
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius * 0.62),
      math.pi * 0.2,
      math.pi * 0.28,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = radius * 0.05
        ..color = eink ? Colors.white : Colors.white.withValues(alpha: 0.10),
    );

    // 中心唱片标签环（衬托封面）。
    canvas.drawCircle(
      center,
      radius * 0.46,
      Paint()..color = eink ? Colors.white : const Color(0xFF2B2D36),
    );
    canvas.drawCircle(
      center,
      radius * 0.46,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, radius * 0.022)
        ..color = eink ? Colors.black : Colors.white.withValues(alpha: 0.2),
    );
  }

  @override
  bool shouldRepaint(covariant _VinylDiscPainter oldDelegate) =>
      oldDelegate.eink != eink;
}
