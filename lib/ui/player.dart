import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../app.dart';
import '../data/thumbnails.dart';
import '../data/decoding.dart';
import '../data/models.dart';
import '../data/name_parser.dart';
import '../data/picture.dart';
import '../data/sound.dart';
import '../data/subtitle_fonts.dart';
import '../net/device.dart';
import '../net/smb_login.dart';
import 'theme.dart';
import 'widgets.dart';
import 'window_frame.dart';

Future<void> play(BuildContext context, Title title, VideoItem item, {bool fromStart = false}) =>
    Navigator.push(context, fadeRoute<void>(PlayerPage(title: title, item: item, fromStart: fromStart)));

/// Jumps to [to]; [step] is given for a jump by so many seconds from here.
///
/// The engine is set to land on the exact picture, which means decoding everything
/// since the last whole one: seconds of waiting on a Mi Box. It lands on a whole
/// picture instead, and every other device stays exact. A step aims 5 s short
/// and takes the next one that way, so that with whole pictures 10 s apart
/// "10 seconds" is 5 to 15, not 10 to 20.
Future<void> _jump(Player player, Duration to, {int? step}) => _wholePictures
    ? (player.platform! as NativePlayer).command([
        'seek',
        '${step == null ? to.inMilliseconds / 1000 : step - 5 * step.sign}',
        '${step == null ? 'absolute' : 'relative'}+keyframes',
      ])
    : player.seek(to);

var _wholePictures = false;

const _realVideo = 'It uses a kind of RealVideo that Kodix can\'t show.';

class PlayerPage extends StatefulWidget {
  PlayerPage({super.key, required this.title, required this.item, this.fromStart = false, bool? remote})
    : remote = remote ?? Platform.isAndroid;

  /// Worked with a remote (or fingers), as on Android: the arrows lead to the buttons.
  final bool remote;
  final Title title;
  final VideoItem item;
  final bool fromStart;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final Player _player = Player(
    configuration: PlayerConfiguration(title: 'Kodix', libass: true, bufferSize: (Platform.isAndroid ? 24 : 64) << 20),
  );
  // On Android the chip's pictures go straight to the screen; copying each one back first,
  // the usual choice, is too slow for large films on a TV box.
  late final VideoController _video = VideoController(
    _player,
    configuration: VideoControllerConfiguration(hwdec: Platform.isAndroid ? 'mediacodec,mediacodec-copy' : null),
  );
  final _subs = <StreamSubscription<void>>[];

  /// The film itself. While it has focus, arrow keys seek; once a button has it, they move between buttons.
  // Not one of the stops when the arrows move between buttons: it fills the screen.
  final _focus = FocusNode(skipTraversal: true);
  final _playButton = FocusNode(), _closeTracks = FocusNode();
  bool get _onFilm => _focus.hasPrimaryFocus;
  late VideoItem _item = widget.item;

  Timer? _hide, _save, _statsTimer;
  bool _controls = true, _started = false, _tracksOpen = false, _settingsPanel = false, _showStats = false, _leaving = false;
  /// The controls have faded out completely and are not built at all.
  bool _faded = false;
  String? _error;
  String _stats = '';
  /// The engine's normal choice of video decoder on this device.
  String? _usualDecoder;
  /// Automatic quality turned out too heavy for this device.
  bool _tooHeavy = false;
  Timer? _watch, _resize;
  Size _screen = Size.zero;
  bool _nextReady = false;
  double _subDelay = 0;
  double _subScale = library.subtitleScale;

  /// Bumped on every open so late callbacks of the previous file are ignored.
  int _session = 0;

  Title get _title => widget.title;
  VideoItem? get _next => library.after(_title, _item);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    thumbnails?.hold();
    _focus.addListener(_focusMoved);
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
    _subs
      ..add(_player.stream.position.listen(_nearEnd))
      ..add(_player.stream.completed.listen((done) => done ? _finished() : null))
      ..add(
        _player.stream.error.listen((e) {
          debugPrint('Player: $e');
          // Many messages are harmless warnings; only a film that never starts is a failure.
          final missing = RegExp(r"decoder for codec 'rv\d+'").hasMatch(e);
          if (mounted && missing) {
            setState(() => _error = _realVideo);
            return;
          }
          // A video chip that won't open is no failure: the engine tries the next decoder.
          // Only a film of which nothing could be read is.
          final text = e.toLowerCase();
          final unread = !_started && _player.state.duration == Duration.zero;
          if (mounted && unread && text.contains('open') && !text.contains('codec')) setState(() => _error = e);
        }),
      );
    _save = Timer.periodic(const Duration(seconds: 5), (_) => _remember());
    _open(_item, fromStart: widget.fromStart);
    _watchSpeed();
    _wake();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = MediaQuery.sizeOf(context) * MediaQuery.devicePixelRatioOf(context);
    if (view == _screen) return;
    final first = _screen == Size.zero;
    _screen = view;
    if (first) return;
    // Not for every step of a window being dragged.
    _resize?.cancel();
    _resize = Timer(const Duration(milliseconds: 300), () async => (await _video.platform.future).refit());
  }

  PictureQuality get _quality => library.picture.on(android: Platform.isAndroid, tooHeavy: _tooHeavy);

  Future<void> _applyPicture({bool playing = false}) async {
    final native = _player.platform! as NativePlayer;
    for (final MapEntry(:key, :value) in _quality.engine.entries) {
      await native.setProperty(key, value);
    }
    final output = await _video.platform.future;
    // A 4K film drawn at full size for a 1080p screen is more than a TV's graphics chip
    // can do, so Android draws at screen size at every quality.
    output.fit = (video) => _quality == PictureQuality.fast && !Platform.isAndroid ? null : fitInside(video, _screen);
    if (playing) await output.refit();
  }

  void _setPicture(PictureQuality q) {
    setState(() {
      library.setPicture(q);
      _tooHeavy = false;
    });
    _applyPicture(playing: true);
  }

  /// Steps down when this device can't draw the good picture in time.
  void _watchSpeed() {
    var before = -1, bad = 0;
    _watch?.cancel();
    _watch = Timer.periodic(const Duration(seconds: 5), (t) async {
      if (!_player.state.playing || _player.state.buffering || !_started) {
        before = -1;
        return;
      }
      final late = int.tryParse(await (_player.platform! as NativePlayer).getProperty('frame-drop-count')) ?? 0;
      if (!mounted) return;
      if (before >= 0) bad = late - before > 6 ? bad + 1 : 0;
      before = late;
      if (bad < 2) return;
      // On a small box the full loudness filter is the usual reason, so it gives way first.
      if (Platform.isAndroid && library.lightSound == null && library.sound != SoundBoost.original) {
        debugPrint('Lighter loudness filter: $late frames dropped');
        bad = 0;
        _setLightSound(true);
        return;
      }
      if (library.picture != PictureQuality.automatic || _quality == PictureQuality.fast) return;
      debugPrint('Picture quality lowered: $late frames dropped');
      bad = 0;
      _tooHeavy = true;
      await _applyPicture(playing: true);
    });
  }

  /// Lets the screen follow the film. A TV goes dark while it switches, so the film waits.
  Future<void> _matchScreen(int session) async {
    if (!Platform.isAndroid || !library.matchScreen) return;
    final rate = double.tryParse(await (_player.platform! as NativePlayer).getProperty('container-fps')) ?? 0;
    if (session != _session || rate < 10 || !await matchScreen(rate)) return;
    await _player.pause();
    await Future<void>.delayed(const Duration(seconds: 2));
    if (session == _session) await _player.play();
  }

  /// Near the end, the start of the next episode is fetched.
  void _nearEnd(Duration at) {
    final left = _player.state.duration - at;
    if (_nextReady || !_started || left <= Duration.zero || left > const Duration(seconds: 90)) return;
    _nextReady = true;
    final next = _next;
    if (next != null) unawaited(streams.prepareNext(library.downloads.sourceOf(next.path)));
  }

  void _focusMoved() => mounted ? setState(() {}) : null;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android may end the app at any time once it is in the background.
    if (state == AppLifecycleState.paused) _remember(notify: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    thumbnails?.release();
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([]);
      releaseScreen();
    }
    _session++;
    _hide?.cancel();
    _save?.cancel();
    _statsTimer?.cancel();
    _watch?.cancel();
    _resize?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _focus.removeListener(_focusMoved);
    _focus.dispose();
    _playButton.dispose();
    _closeTracks.dispose();
    chromeVisible.value = true;
    final path = library.downloads.sourceOf(_item.path);
    _player.dispose().whenComplete(() => streams.release(path));
    super.dispose();
  }

  Future<void> _open(VideoItem item, {bool fromStart = false}) async {
    final session = ++_session;
    final timer = Stopwatch()..start();
    final last = library.downloads.sourceOf(_item.path);
    // The copy on this device, when there is one; the server is then not needed.
    final source = library.downloads.sourceOf(item.path);
    setState(() {
      _nextReady = false;
      _item = item;
      _started = false;
      _error = null;
      _subDelay = 0;
    });
    final w = library.watched[item.path];
    // Two seconds back, so a resumed scene makes sense.
    final start = !fromStart && (w?.resumable ?? false) ? Duration(seconds: max(0, w!.position - 2)) : Duration.zero;
    final native = _player.platform! as NativePlayer;
    if (Platform.isAndroid) {
      final model = await Process.run('getprop', ['ro.product.model']);
      _wholePictures = jumpsToWholePictures('${model.stdout}');
      debugPrint('Jumps: ${_wholePictures ? 'to whole pictures' : 'exact'}');
    }
    await native.setProperty('sub-delay', '0');
    await native.setProperty('sub-scale', _subScale.toStringAsFixed(2));
    await native.setProperty('cache-pause-initial', 'no');
    // Our reader rides out WiFi drops for 45 s; the engine must not give up first.
    await native.setProperty('network-timeout', '60');
    await native.setProperty('cache-on-disk', 'no');
    // The Windows engine would look for a web video downloader whenever a file fails to open.
    if (Platform.isWindows) await native.setProperty('ytdl', 'no');
    if (Platform.isAndroid) {
      final fonts = await subtitleFonts(library.root, library.subtitleLanguage);
      await native.setProperty('sub-fonts-dir', fonts.folder);
      await native.setProperty('sub-font', fonts.family);
    } else {
      await native.setProperty('sub-font', 'Segoe UI Semibold');
    }
    await applySound(native, library.sound, light: library.lightSound ?? false);
    // The video output sets its own choice first; ours has to come after it.
    await _video.platform.future;
    await _chooseDecoder();
    await _applyPicture();
    await native.setProperty('sub-border-size', '2.2');
    await native.setProperty('sub-shadow-offset', '0');
    await SmbLogin.connectSaved([source]);
    if (session != _session) return;
    await _player.open(Media(streams.url(source), start: start));
    if (last != source) unawaited(streams.release(last));

    if (_player.state.duration == Duration.zero) {
      await _player.stream.duration
          .firstWhere((d) => d > Duration.zero)
          .timeout(const Duration(seconds: 60), onTimeout: () => Duration.zero);
    }
    if (session != _session || !mounted) return;
    if (_player.state.duration == Duration.zero) {
      setState(() => _error ??= 'The file did not answer in time.');
      return;
    }
    // The file did open, whatever was said on the way.
    if (_error != null && _error != _realVideo) setState(() => _error = null);
    final opened = timer.elapsedMilliseconds;
    await _firstPicture();
    if (session != _session || !mounted || _error == _realVideo) return;
    await _matchScreen(session);
    if (session != _session || !mounted) return;
    debugPrint('Play: file open after $opened ms, first frame after ${timer.elapsedMilliseconds} ms');
    setState(() => _started = true);
    // Counted again from here: a slow start outlasts the first count.
    _wake();
    await _loadSubtitles(item, session);
    final next = _next;
    if (next != null) unawaited(streams.prefetch(library.downloads.sourceOf(next.path)));
    await Future<void>.delayed(const Duration(seconds: 6));
    if (session == _session && mounted) debugPrint('Play: ${await _engineReport()}');
  }

  Future<void> _chooseDecoder() async {
    final native = _player.platform! as NativePlayer;
    _usualDecoder ??= await native.getProperty('hwdec');
    final processor = processorDecodes(
      _item.path,
      android: Platform.isAndroid,
      asked: library.compatible.contains(widget.title.id),
    );
    await native.setProperty('hwdec', processor ? 'no' : _usualDecoder!);
  }

  void _setCompatible(bool on) {
    setState(() => library.setCompatible(widget.title, on));
    _chooseDecoder();
  }

  /// Waits for the picture. Some video chips swallow a file without an error:
  /// the sound plays and the screen stays black. Then the processor takes over.
  Future<void> _firstPicture() async {
    var there = false;
    var copied = false;
    final picture = _video.waitUntilFirstFrameRendered.then((_) => there = true);
    final session = _session;
    var from = _player.state.position;
    for (var i = 0; i < 40 && !there && _error == null && session == _session; i++) {
      await Future.any([picture, Future<void>.delayed(const Duration(milliseconds: 500))]);
      // Without sound progress it is the network that is slow, not the decoder.
      if (there || _player.state.position - from < const Duration(seconds: 4)) continue;
      final native = _player.platform! as NativePlayer;
      if (Platform.isAndroid && !copied && await native.getProperty('hwdec-current') == 'mediacodec') {
        copied = true;
        debugPrint('No picture after 4 seconds of sound; trying the copying decoder');
        await native.setProperty('hwdec', 'mediacodec-copy');
        // It gets the same four seconds of its own.
        from = _player.state.position;
        i = 0;
        continue;
      }
      debugPrint('No picture after 4 seconds of sound; the processor takes over');
      await native.setProperty('hwdec', 'no');
      await Future.any([picture, Future<void>.delayed(const Duration(seconds: 6))]);
      return;
    }
  }

  void _setLightSound(bool on) {
    setState(() => library.setLightSound(on));
    applySound(_player.platform! as NativePlayer, library.sound, playing: _started, light: on);
  }

  void _setSound(SoundBoost b) {
    setState(() => library.setSound(b));
    applySound(_player.platform! as NativePlayer, b, playing: _started, light: library.lightSound ?? false);
  }

  Future<void> _loadSubtitles(VideoItem item, int session) async {
    final native = _player.platform! as NativePlayer;
    final downloaded = library.downloads.local(item.path) != null;
    for (final s in item.subtitles) {
      if (session != _session) return;
      final from = downloaded ? library.downloads.localSubtitle(item.path, s.path) : s.path;
      if (from == null) continue;
      await native.command([
        'sub-add',
        streams.url(from),
        'auto',
        s.language == null
            ? p.basenameWithoutExtension(s.path)
            : '${s.language}${const ['', ', hearing impaired', ', forced'][subtitleRank(p.basenameWithoutExtension(s.path))]}',
      ]);
    }
    // The engine reports new tracks a moment later.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (session != _session || !mounted) return;
    final want = library.subtitleLanguage;
    final tracks = _player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    if (want == 'Off' || tracks.isEmpty) return _player.setSubtitleTrack(SubtitleTrack.no());
    final external = tracks.skip(max(0, tracks.length - item.subtitles.length)).toList();
    final pick =
        external.where((t) => _language(t.title, t.language) == want).firstOrNull ??
        tracks.where((t) => _language(t.title, t.language) == want).firstOrNull ??
        // One unlabelled file next to the film is there to be used.
        (external.length == 1 && _language(external.first.title, external.first.language) == null ? external.first : null);
    await _player.setSubtitleTrack(pick ?? SubtitleTrack.no());
  }

  void _remember({bool notify = false}) {
    if (_started) library.setProgress(_item.path, _player.state.position, _player.state.duration, notify: notify);
  }

  void _finished() {
    if (!_started) return;
    final d = _player.state.duration;
    library.setProgress(_item.path, d, d, notify: true);
    final next = _next;
    next == null ? _leave() : _open(next, fromStart: true);
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    _remember(notify: true);
    if (fullscreen.value) await setFullscreen(false);
    if (mounted) Navigator.pop(context);
  }

  void _playNext() {
    final next = _next;
    if (next == null) return;
    _remember(notify: true);
    _open(next);
  }

  void _wake() {
    if (!_controls) {
      setState(() {
        _controls = true;
        _faded = false;
      });
    }
    chromeVisible.value = true;
    _hide?.cancel();
    // Longer while a remote is walking along the buttons.
    _hide = Timer(Duration(seconds: widget.remote && !_onFilm ? 6 : 3), () {
      if (!mounted || !_player.state.playing || _tracksOpen || !_started) return;
      _hideControls();
    });
  }

  @visibleForTesting
  void hideControlsForTest() => _hideControls();

  @visibleForTesting
  bool get controlsShownForTest => _controls;

  /// As if the film had shown its first picture.
  @visibleForTesting
  void startedForTest() => _started = true;

  void _hideControls() {
    _focus.requestFocus();
    setState(() => _controls = false);
    chromeVisible.value = false;
  }

  void _seekBy(int seconds) {
    final s = _player.state;
    var to = s.position + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (to > s.duration) to = s.duration;
    _jump(_player, to, step: seconds);
    _wake();
  }

  void _volume(double by) {
    _player.setVolume((_player.state.volume + by).clamp(0, 100));
    _wake();
  }

  Future<String> _engineReport() async {
    final n = _player.platform! as NativePlayer;
    final decoder = await n.getProperty('hwdec-current');
    final late = await n.getProperty('frame-drop-count');
    final slow = await n.getProperty('decoder-frame-drop-count');
    final codec = await n.getProperty('video-format'), fps = double.tryParse(await n.getProperty('container-fps'));
    final sound = await n.getProperty('audio-params/channel-count');
    return 'Picture $codec${fps == null ? '' : ' at ${fps.toStringAsFixed(2)} per second'}, sound $sound channels\n'
        'Decoder ${decoder.isEmpty || decoder == 'no' ? 'processor' : decoder}\n'
        'Frames dropped: $late at the screen, $slow by the decoder';
  }

  void _toggleStats() {
    _statsTimer?.cancel();
    setState(() => _showStats = !_showStats);
    if (!_showStats) return;
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      final s = await streams.stats(library.downloads.sourceOf(_item.path));
      if (!mounted || s == null) return;
      final speed = (s['bytesPerSecond'] as num) / 1e6, ahead = (s['aheadBytes'] as num) / 1e6;
      final st = _player.state;
      final engine = await _engineReport();
      final drawn = (await _video.platform.future).rect.value;
      if (!mounted) return;
      setState(
        () => _stats =
            '${st.width ?? 0} x ${st.height ?? 0}\n'
            'Network ${speed.toStringAsFixed(1)} MB/s\n'
            '${ahead.toStringAsFixed(0)} MB ready ahead\n'
            '$engine\n'
            'Drawn at ${drawn?.width.round() ?? 0} x ${drawn?.height.round() ?? 0}, quality ${_quality.label.toLowerCase()}\n'
            'Screen ${View.of(context).display.refreshRate.toStringAsFixed(2)} per second',
      );
    });
  }

  /// A remote's OK on the film: pause or go on, and be on the buttons for what comes next.
  void _okOnFilm() {
    // The buttons first: pausing shows the controls, and they would then seem to be there already.
    if (widget.remote) _toButtons();
    _togglePlay();
  }

  Map<ShortcutActivator, VoidCallback> get _keys => {
    // Remotes that have these keys open the menu straight away.
    const SingleActivator(LogicalKeyboardKey.contextMenu): () => _tracksOpen ? _toggleTracks() : _openPanel(settings: true),
    const SingleActivator(LogicalKeyboardKey.closedCaptionToggle): _toggleTracks,
    const SingleActivator(LogicalKeyboardKey.mediaAudioTrack): _toggleTracks,
    const SingleActivator(LogicalKeyboardKey.info): _toggleStats,
    if (_onFilm) ...{
      const SingleActivator(LogicalKeyboardKey.space): _togglePlay,
      const SingleActivator(LogicalKeyboardKey.enter): _okOnFilm,
      const SingleActivator(LogicalKeyboardKey.select): _okOnFilm,
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _seekBy(-10),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _seekBy(10),
      // A remote has its own volume keys, so there up and down reach the buttons.
      const SingleActivator(LogicalKeyboardKey.arrowUp): widget.remote ? _toButtons : () => _volume(5),
      const SingleActivator(LogicalKeyboardKey.arrowDown): widget.remote ? _toButtons : () => _volume(-5),
    },
    const SingleActivator(LogicalKeyboardKey.keyK): _togglePlay,
    const SingleActivator(LogicalKeyboardKey.mediaPlayPause): _togglePlay,
    const SingleActivator(LogicalKeyboardKey.mediaPlay): _player.play,
    const SingleActivator(LogicalKeyboardKey.mediaPause): _player.pause,
    const SingleActivator(LogicalKeyboardKey.mediaFastForward): () => _seekBy(30),
    const SingleActivator(LogicalKeyboardKey.mediaRewind): () => _seekBy(-30),
    const SingleActivator(LogicalKeyboardKey.mediaTrackNext): _playNext,
    const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () => _seekBy(-60),
    const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () => _seekBy(60),
    const SingleActivator(LogicalKeyboardKey.keyF): () => setFullscreen(!fullscreen.value),
    const SingleActivator(LogicalKeyboardKey.f11): () => setFullscreen(!fullscreen.value),
    const SingleActivator(LogicalKeyboardKey.keyN): _playNext,
    const SingleActivator(LogicalKeyboardKey.keyI): _toggleStats,
    const SingleActivator(LogicalKeyboardKey.keyS): _toggleTracks,
    const SingleActivator(LogicalKeyboardKey.escape): _escape,
  };

  void _togglePlay() {
    _player.playOrPause();
    _wake();
  }

  /// The side panel: audio and subtitles, or the playback settings.
  void _openPanel({required bool settings}) {
    _settingsPanel = settings;
    if (!_tracksOpen) return _toggleTracks();
    setState(() {});
  }

  void _toggleTracks() {
    setState(() => _tracksOpen = !_tracksOpen);
    if (_tracksOpen) {
      // Next frame, once the panel accepts focus.
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _closeTracks.requestFocus() : null);
    } else {
      _focus.requestFocus();
    }
    _wake();
  }

  void _toButtons() {
    // Hidden buttons take no focus until they are drawn again. Visible ones must not wait
    // for a redraw, as nothing may cause one while the film is paused.
    final hidden = !_controls;
    _wake();
    if (!hidden) return _playButton.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _playButton.requestFocus() : null);
  }

  void _tapFilm() {
    if (!Platform.isAndroid) return _togglePlay();
    // Fingers have no hover: a tap shows or hides the controls.
    _controls ? _hideControls() : _wake();
  }

  Offset _doubleTap = Offset.zero;
  void _doubleTapFilm() {
    if (!Platform.isAndroid) {
      setFullscreen(!fullscreen.value);
      return;
    }
    final at = _doubleTap.dx / MediaQuery.sizeOf(context).width;
    at < .35
        ? _seekBy(-10)
        : at > .65
        ? _seekBy(10)
        : _togglePlay();
  }

  void _escape() {
    if (_tracksOpen) return _toggleTracks();
    // Back clears the screen first, and leaves only when nothing is over the film.
    if (_controls && _started && _error == null) return _hideControls();
    if (fullscreen.value) {
      setFullscreen(false);
      return;
    }
    _leave();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _leaving,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _escape();
    },
    child: CallbackShortcuts(
      bindings: _keys,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (_, e) {
          // Moving between buttons keeps the controls on screen.
          if (!_onFilm && e is! KeyUpEvent) _wake();
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: MouseRegion(
            cursor: _controls ? SystemMouseCursors.basic : SystemMouseCursors.none,
            onHover: (_) => _wake(),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Semantics(
                  button: true,
                  label: 'Play or pause',
                  onTap: _togglePlay,
                  excludeSemantics: true,
                  child: GestureDetector(
                    onTap: _tapFilm,
                    onDoubleTapDown: (e) => _doubleTap = e.localPosition,
                    onDoubleTap: _doubleTapFilm,
                    child: Video(controller: _video, controls: NoVideoControls),
                  ),
                ),
                IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _started ? 0 : 1,
                    duration: const Duration(milliseconds: 450),
                    child: _Curtain(_title, _item),
                  ),
                ),
                if (_error != null) _failure() else _overlay(),
                if (_showStats)
                  Positioned(
                    left: context.gutter,
                    top: 110,
                    child: Text(_stats, style: Type.label.copyWith(height: 1.6, shadows: const [Shadow(blurRadius: 6)])),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _failure() => ColoredBox(
    color: ink,
    child: EmptyNote(
      'Can\'t play this file',
      '${_error == _realVideo ? _realVideo : 'Check that the server is on and that the file still exists.'}'
          '\n\n${p.basename(_item.path)}',
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PillButton(label: 'Try again', primary: true, autofocus: true, onPressed: () => _open(_item)),
          const SizedBox(width: 12),
          PillButton(label: 'Back', onPressed: _leave),
        ],
      ),
    ),
  );

  Widget _overlay() => Stack(
    children: [
      // The shade must let clicks through to the film underneath.
      Positioned.fill(
        child: IgnorePointer(
          child: AnimatedOpacity(
            opacity: _controls ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xA0000000), Colors.transparent, Colors.transparent, Color(0xD0000000)],
                  stops: [0, .22, .62, 1],
                ),
              ),
            ),
          ),
        ),
      ),
      IgnorePointer(
        ignoring: !_controls,
        child: AnimatedOpacity(
          opacity: _controls ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          onEnd: () => _controls ? null : setState(() => _faded = true),
          child: ExcludeFocus(
            excluding: !_controls || _tracksOpen,
            // Hidden controls must not go on following the film: every redraw of
            // the screen takes time from drawing the film itself.
            child: _faded && !_controls ? const SizedBox.expand() : Padding(
              padding: EdgeInsets.fromLTRB(context.gutter - 12, context.topInset + 8, context.gutter - 12, 26),
              child: Column(
                children: [
                  Row(
                    children: [
                      RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: _leave),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_title.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.row),
                            if (_item.isEpisode) Text([_item.code, ?_item.name].join('  ·  '), style: Type.small),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  _Scrubber(_player, tint: _title.tint, onTouch: _wake),
                  const SizedBox(height: 6),
                  _buttons(),
                ],
              ),
            ),
          ),
        ),
      ),
      _nextOffer(),
      if (_tracksOpen)
        Positioned.fill(
          child: BlockSemantics(
            child: Semantics(
              label: 'Close audio and subtitles',
              button: true,
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _toggleTracks),
            ),
          ),
        ),
      AnimatedPositioned(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        top: 0,
        bottom: 0,
        right: _tracksOpen ? 0 : -380,
        width: 360,
        child: ExcludeFocus(excluding: !_tracksOpen, child: _tracks()),
      ),
      StreamBuilder(
        stream: _player.stream.buffering,
        builder: (_, s) => (s.data ?? false) && _started
            ? const Center(child: SizedBox(width: 44, height: 44, child: CircularProgressIndicator(strokeWidth: 3)))
            : const SizedBox.shrink(),
      ),
    ],
  );

  Widget _buttons() => Row(
    children: [
      StreamBuilder(
        stream: _player.stream.playing,
        initialData: _player.state.playing,
        builder: (_, s) => RoundButton(
          icon: s.data! ? Icons.pause_rounded : Icons.play_arrow_rounded,
          label: s.data! ? 'Pause' : 'Play',
          focusNode: _playButton,
          size: 56,
          onPressed: _togglePlay,
        ),
      ),
      RoundButton(icon: Icons.replay_10, label: 'Back 10 seconds', onPressed: () => _seekBy(-10)),
      RoundButton(icon: Icons.forward_10, label: 'Forward 10 seconds', onPressed: () => _seekBy(10)),
      if (_next != null) RoundButton(icon: Icons.skip_next_rounded, label: 'Next episode', onPressed: _playNext),
      const SizedBox(width: 8),
      // Phones, tablets and remotes have volume keys.
      if (!widget.remote)
        StreamBuilder(
          stream: _player.stream.volume,
          initialData: _player.state.volume,
          builder: (_, s) => Row(
            children: [
              RoundButton(
                icon: s.data! == 0 ? Icons.volume_off : Icons.volume_up,
                label: s.data! == 0 ? 'Sound on' : 'Mute',
                onPressed: () => _player.setVolume(s.data! == 0 ? 100 : 0),
              ),
              SizedBox(
                width: 110,
                child: ExcludeFocus(
                  child: SliderTheme(
                    data: SliderThemeData(
                      trackHeight: 3,
                      overlayShape: SliderComponentShape.noOverlay,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      activeTrackColor: ivory,
                      inactiveTrackColor: Colors.white24,
                      thumbColor: ivory,
                    ),
                    child: Slider(
                      value: s.data!.clamp(0, 100),
                      max: 100,
                      onChanged: (v) {
                        _player.setVolume(v);
                        _wake();
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      if (!widget.remote) const Spacer(),
      RoundButton(icon: Icons.subtitles_outlined, label: 'Audio and subtitles', onPressed: () => _openPanel(settings: false)),
      RoundButton(icon: Icons.settings_outlined, label: 'Playback settings', onPressed: () => _openPanel(settings: true)),
      if (!widget.remote)
        ValueListenableBuilder(
          valueListenable: fullscreen,
          builder: (_, on, _) => RoundButton(
            icon: on ? Icons.fullscreen_exit : Icons.fullscreen,
            label: on ? 'Leave full screen' : 'Full screen',
            onPressed: () => setFullscreen(!on),
          ),
        ),
    ],
  );

  /// Offered during the credits.
  Widget _nextOffer() => StreamBuilder(
    // Once a second is enough, and only near the end.
    stream: _player.stream.position.map((at) => (_player.state.duration - at).inSeconds.clamp(0, 26)).distinct(),
    builder: (_, s) {
      final d = _player.state.duration;
      final left = Duration(seconds: s.data ?? 26);
      final show = _started && _next != null && d.inSeconds > 120 && left.inSeconds <= 25 && left.inSeconds > 0;
      return AnimatedPositioned(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        right: context.gutter,
        bottom: show ? 150 : 110,
        child: IgnorePointer(
          ignoring: !show,
          child: ExcludeFocus(
            excluding: !show,
            child: AnimatedOpacity(
              opacity: show ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: PillButton(
                label: 'Next episode in ${left.inSeconds}',
                icon: Icons.skip_next_rounded,
                primary: true,
                onPressed: _playNext,
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _tracks() => ColoredBox(
    color: const Color(0xF2121419),
    child: StreamBuilder(
      stream: _player.stream.track,
      builder: (context, _) => StreamBuilder(
        stream: _player.stream.tracks,
        builder: (context, _) {
          final all = _player.state.tracks, now = _player.state.track;
          final audio = all.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
          final subs = all.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
          return ListView(
            padding: EdgeInsets.fromLTRB(20, context.topInset + 12, 20, 30),
            children: [
              Row(
                children: [
                  // On the left: at the right it would sit right under the window's own close button.
                  RoundButton(icon: Icons.close, label: 'Close', focusNode: _closeTracks, onPressed: _toggleTracks),
                  const SizedBox(width: 4),
                  Text(_settingsPanel ? 'Settings' : 'Audio', style: Type.row),
                ],
              ),
              const SizedBox(height: 8),
              if (!_settingsPanel) ...[
              for (final (i, t) in audio.indexed)
                _TrackRow(
                  _trackName(t.title, t.language, i),
                  now.audio.id == t.id || (now.audio.id == 'auto' && i == 0),
                  () => _player.setAudioTrack(t),
                ),
              const SizedBox(height: 26),
              const Text('Subtitles', style: Type.row),
              const SizedBox(height: 8),
              _TrackRow('Off', now.subtitle.id == 'no', () => _player.setSubtitleTrack(SubtitleTrack.no())),
              for (final (i, t) in subs.indexed)
                _TrackRow(_trackName(t.title, t.language, i), now.subtitle.id == t.id, () => _player.setSubtitleTrack(t)),
              if (subs.isNotEmpty) ...[
                const SizedBox(height: 22),
                _stepper('Timing', '${_subDelay >= 0 ? '+' : ''}${_subDelay.toStringAsFixed(1)} s', (d) {
                  _subDelay += d * .1;
                  (_player.platform! as NativePlayer).setProperty('sub-delay', _subDelay.toStringAsFixed(2));
                }),
                _stepper('Size', '${(_subScale * 100).round()}%', (d) {
                  _subScale = (_subScale + d * .1).clamp(.5, 2);
                  (_player.platform! as NativePlayer).setProperty('sub-scale', _subScale.toStringAsFixed(2));
                  library.setSubtitleScale(_subScale);
                }),
              ],
              ] else ...[
              const Text('Loudness', style: Type.row),
              const SizedBox(height: 8),
              for (final b in SoundBoost.values) _TrackRow(b.label, library.sound == b, () => _setSound(b)),
              if (Platform.isAndroid && library.sound != SoundBoost.original)
                _TrackRow(
                  'Lighter filter, for a stuttering picture',
                  library.lightSound ?? false,
                  () => _setLightSound(!(library.lightSound ?? false)),
                ),
              const SizedBox(height: 26),
              const Text('Picture quality', style: Type.row),
              const SizedBox(height: 8),
              for (final q in PictureQuality.values) _TrackRow(q.label, library.picture == q, () => _setPicture(q)),
              const SizedBox(height: 26),
              const Text('Picture decoding', style: Type.row),
              const SizedBox(height: 8),
              _TrackRow('Automatic', !library.compatible.contains(widget.title.id), () => _setCompatible(false)),
              _TrackRow('Compatible, for a black or broken picture', library.compatible.contains(widget.title.id), () => _setCompatible(true)),
              const SizedBox(height: 26),
              const Text('Playback facts', style: Type.row),
              const SizedBox(height: 8),
              _TrackRow('Hidden', !_showStats, () => _showStats ? _toggleStats() : null),
              _TrackRow('Shown over the film', _showStats, () => _showStats ? null : _toggleStats()),
              ],
            ],
          );
        },
      ),
    ),
  );

  Widget _stepper(String name, String value, void Function(int) change) => Row(
    children: [
      const SizedBox(width: 12),
      Expanded(child: Text(name, style: Type.label)),
      RoundButton(icon: Icons.remove, label: '$name down', size: 38, onPressed: () => setState(() => change(-1))),
      SizedBox(
        width: 70,
        child: Text(value, textAlign: TextAlign.center, style: Type.label),
      ),
      RoundButton(icon: Icons.add, label: '$name up', size: 38, onPressed: () => setState(() => change(1))),
    ],
  );
}

String? _language(String? title, String? code) => languageName(code) ?? (title == null ? null : subtitleLanguage(title));

String _trackName(String? title, String? code, int index) {
  final lang = languageName(code) ?? code;
  final parts = [?lang, if (title != null && title != lang) title];
  return parts.isEmpty ? 'Track ${index + 1}' : parts.join('  ·  ');
}

class _TrackRow extends StatelessWidget {
  const _TrackRow(this.label, this.selected, this.onPressed);
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    onPressed: onPressed,
    builder: (context, lit) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: Colors.white.withValues(alpha: lit ? .1 : 0),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Type.label.copyWith(color: selected ? ivory : muted),
            ),
          ),
          if (selected) const Icon(Icons.check, size: 18),
        ],
      ),
    ),
  );
}

/// Artwork shown until the first frame arrives, instead of a black screen.
class _Curtain extends StatelessWidget {
  const _Curtain(this.title, this.item);
  final Title title;
  final VideoItem item;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: ink,
    child: Stack(
      fit: StackFit.expand,
      children: [
        Opacity(opacity: .35, child: Art(title.backdrop, width: MediaQuery.sizeOf(context).width)),
        Center(child: TitleLogo(title, style: Type.page.copyWith(fontSize: 44))),
      ],
    ),
  );
}

class _Scrubber extends StatefulWidget {
  const _Scrubber(this.player, {required this.onTouch, this.tint});
  final Player player;
  final int? tint;
  final VoidCallback onTouch;

  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  double? _drag, _hover;
  Timer? _settle;

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  void _commit() {
    final f = _drag;
    if (f == null) return;
    _jump(widget.player, widget.player.state.duration * f);
    // Holds the handle in place until the engine reports the new position.
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 500), () => mounted ? setState(() => _drag = null) : null);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: widget.player.stream.position,
    builder: (context, _) {
      final s = widget.player.state;
      final total = max(1, s.duration.inMilliseconds);
      final at = _drag ?? (s.position.inMilliseconds / total).clamp(0.0, 1.0);
      final ready = (s.buffer.inMilliseconds / total).clamp(0.0, 1.0);
      final tip = _drag ?? _hover;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Text(clock(s.duration * at), style: Type.label.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            const SizedBox(width: 16),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth;
                  double f(Offset o) => (o.dx / w).clamp(0, 1);
                  return MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onHover: (e) => setState(() => _hover = f(e.localPosition)),
                    onExit: (_) => setState(() => _hover = null),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (e) => setState(() => _drag = f(e.localPosition)),
                      onTapUp: (_) => _commit(),
                      onHorizontalDragUpdate: (e) {
                        widget.onTouch();
                        setState(() => _drag = f(e.localPosition));
                      },
                      onHorizontalDragEnd: (_) => _commit(),
                      child: SizedBox(
                        height: 34,
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.centerLeft,
                          children: [
                            _bar(w, Colors.white24, tip != null),
                            _bar(w * ready, Colors.white38, tip != null),
                            _bar(w * at, glow(widget.tint), tip != null),
                            Positioned(
                              left: w * at - 7,
                              child: Container(
                                width: 14,
                                height: 14,
                                decoration: const BoxDecoration(color: ivory, shape: BoxShape.circle),
                              ),
                            ),
                            if (tip != null)
                              Positioned(
                                left: (w * tip - 40).clamp(0, max(0, w - 80)),
                                bottom: 32,
                                width: 80,
                                child: Text(
                                  clock(s.duration * tip),
                                  textAlign: TextAlign.center,
                                  style: Type.label.copyWith(shadows: const [Shadow(blurRadius: 8)]),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 16),
            Text(clock(s.duration), style: Type.label.copyWith(color: muted)),
          ],
        ),
      );
    },
  );

  // Not animated: the position changes all the time, and an animation would never end.
  Widget _bar(double width, Color color, bool big) => Container(
    width: width,
    height: big ? 6 : 4,
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
  );
}
