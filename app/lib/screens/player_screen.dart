import 'dart:async';
import 'dart:io' show Platform;

import 'package:drift/drift.dart' show Value;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'detail_screen.dart';
import '../services/audio_volume.dart';
import '../services/impeller.dart';

import '../models/media_list.dart';
import '../services/app_settings.dart';
import '../services/connectivity.dart';
import '../services/embedded_client.dart';
import '../services/library_store.dart';
import '../services/metadata.dart';
import '../services/metadata_service.dart';
import '../services/network_pause.dart';
import '../services/profiles.dart';
import '../services/seek_preview.dart';
import '../services/now_playing.dart';
import '../services/screen_wake.dart';
import '../services/season_grouping.dart' show episodeNameFromLabel;
import '../services/user_metadata.dart';
import '../services/watch_state.dart';
import '../theme/tokens.dart';
import '../services/tv_settings.dart';
import 'publish_screen.dart' show isDesktopPlatform;
import '../widgets/playback_stats.dart';
import '../widgets/player_shortcuts.dart';
import '../widgets/seek_preview_card.dart';
import '../widgets/seek_slider.dart';
import '../widgets/tv_player_controls.dart';
import '../widgets/tv_track_menu.dart';
import '../services/caption_file.dart';
import '../widgets/caption_text_dialog.dart';

/// Rewords a pre-first-frame streaming error when the real problem is
/// connectivity, not the file. An unreachable network makes `/xor` fail
/// and mpv print misleading lines ("Failed to recognize file format."),
/// so when the embedded client can't fetch chunks — paused, still
/// connecting, or ready with zero peers (e.g. a VPN blocking Autonomi) —
/// the overlay should say that instead of the raw mpv line. Returns null
/// when the client looks healthy (keep the player's own error).
({String title, String message})? connectivityErrorFor(ClientHealth health) {
  if (health.state == 'ready' && health.peers > 0) return null;
  return (
    title: "Can't reach the Autonomi network",
    message: health.state == 'paused'
        ? 'The network is paused — resume it in Settings, then try again.'
        : 'Wait for "Connected" with peers on the home screen, then try '
              'again.\nUsing a VPN? Some VPNs block Autonomi.',
  );
}

/// Full-screen video playback of an HTTP stream via media_kit (libmpv).
///
/// Streaming from Autonomi has a slow cold start (every chunk comes off
/// the network the first time), so while mpv is buffering this screen
/// overlays live progress from the embedded client — bytes fetched so
/// far — instead of a bare spinner, and surfaces mpv errors that would
/// otherwise leave the spinner running forever.
///
/// Playback progress is saved as a resume point every few seconds (and
/// on leaving); reaching the end marks the file watched and, for series
/// with a known next episode, offers "Up next" with a short auto-play
/// countdown.
///
/// Music files (audio extension in the name) get an AUDIO layout instead
/// of the video surface — artwork, track title, and simple transport via
/// [AudioPlayerView] — because rendering a Video widget for a music
/// track is a black screen. Same player, resume points, and watch-state
/// recording underneath, so every entry path (Continue Watching, search
/// → detail, album ⓘ → Play) is covered by the one seam.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.url,
    required this.title,
    required this.entry,
    this.isLocal = false,
    this.resumeFrom = Duration.zero,
    this.nextFor,
    this.sourceFor,
    this.bufferSizeMb = AppSettings.defaultBufferSizeMb,
    this.softwareDecode = false,
  });

  final String url;
  final String title;

  /// The library entry being played — keys the resume point.
  final MediaEntry entry;

  /// [url] is a downloaded file on this device rather than a network
  /// stream — the buffering overlay skips the network-progress copy.
  final bool isLocal;

  /// Start playback here instead of the beginning (Resume button).
  final Duration resumeFrom;

  /// Resolves the episode after [entry] within its show (null for movies
  /// and final episodes) — enables the end-of-episode "Up next" flow,
  /// including across auto-advanced episodes.
  final MediaEntry? Function(MediaEntry entry)? nextFor;

  /// Resolves the playback source for a chained next episode (downloaded
  /// file or network stream). Falls back to streaming when null.
  final ({String url, bool local})? Function(MediaEntry entry)? sourceFor;

  /// mpv demuxer cache cap (Settings → Streaming → Buffer size).
  final int bufferSizeMb;

  /// Decode video on the CPU instead of the hardware decoder (Settings →
  /// Software video decoding) — the workaround for devices whose hardware
  /// path renders a black picture with working sound. On Android this
  /// makes the vendored media_kit controller pass hwdec=no to mpv.
  final bool softwareDecode;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player;
  late final VideoController _controller;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<VideoParams>? _videoParamsSub;
  Timer? _healthTimer;
  Timer? _countdownTimer;

  bool _buffering = true;

  /// Set while the stream waits for the embedded client to finish
  /// connecting (the app was only just opened); holds the attempt count.
  int? _connectingAttempts;
  bool _playbackStarted = false;
  String? _error;

  /// Headline override for the error overlay when the real problem is
  /// connectivity, not the file ("Can't reach the Autonomi network"
  /// instead of "Playback failed").
  String? _errorTitle;
  int _fetchedBytes = 0;

  /// What is playing right now — advances past [widget.entry] when the
  /// user rolls into the next episode.
  late MediaEntry _entry;
  late String _title;
  late bool _isLocal;

  /// The playback source url for [_entry] — a file path when [_isLocal].
  late String _url;

  /// Keys the Video widget so keyboard shortcuts can drive fullscreen
  /// through [VideoState] (the theme's shortcut callbacks run with this
  /// screen's context, which sits ABOVE the video subtree the package's
  /// own context-based fullscreen helpers need).
  final _videoKey = GlobalKey<VideoState>();

  /// Last non-zero volume, restored by the M (mute) shortcut.
  double _lastVolume = 100;

  /// Hover-thumbnail source for the desktop seek bar — created only for
  /// LOCAL video on desktop (streamed sources would pay a network
  /// prefetch window per hover point; see SeekPreview docs).
  SeekPreview? _seekPreview;

  Duration _position = Duration.zero;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);

  /// Mirrored player state for the audio layout (the video layout's
  /// stock controls track these themselves).
  Duration _duration = Duration.zero;
  bool _playing = false;

  /// The playing file is music — swaps the video surface for the audio
  /// layout and skips the screensaver inhibit (music with the screen
  /// off is the point).
  bool get _isAudio => parseMediaName(_entry.name).isAudio;

  /// End reached for [_entry] (watched state already recorded).
  bool _completed = false;

  /// On TV the video surface opts out of the overscan frame (full-bleed
  /// video, controls inset — issue #2); audio keeps the framed layout.
  bool get _tvVideo => TvSettings.instance.enabled && !_isAudio;
  bool _fullBleedHeld = false;

  /// The `I`-key playback-statistics overlay (mpv counters; see
  /// PlaybackStatsOverlay). Diagnostic only, never persisted.
  bool _showStats = false;

  /// Host facts for the stats card's copied report, resolved once when the
  /// card first opens: app version, the media_kit render path (H/W EGL
  /// texture vs S/W pixel buffer — the Linux plugin answers), renderer.
  String? _appVersion;
  bool? _videoOutputHardware;

  /// The episode offered by the "Up next" overlay, when one exists.
  MediaEntry? _upNext;
  int _countdown = 0;
  bool _trackMenuOpen = false;

  /// Linux X11: mpv draws the picture into an X11 window of its own (see
  /// [VideoWindow]) and the frames never pass through Flutter. Decided once
  /// per player; `WATCHIT_MPV_WINDOW=0` keeps the texture path.
  bool _ownWindow = false;
  int? _windowXid;
  Future<void>? _windowReady;

  @override
  void initState() {
    super.initState();
    _entry = widget.entry;
    _title = widget.title;
    _isLocal = widget.isLocal;
    _url = widget.url;
    _rebuildSeekPreview();
    _syncFullBleed();
    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize: widget.bufferSizeMb * 1024 * 1024,
      ),
    );
    _ownWindow = VideoWindow.supported && !TvSettings.instance.enabled;
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: !widget.softwareDecode,
        vo: _ownWindow ? 'gpu' : null,
        hwdec: _ownWindow && widget.softwareDecode ? 'no' : null,
      ),
    );
    if (_ownWindow) _windowReady = _setUpOwnWindow();
    // Music follows the shared volume (the control under the transport).
    AudioVolume.instance.addListener(_applyAudioVolume);
    _applyAudioVolume();
    unawaited(AudioVolume.instance.ensureLoaded());
    final platform = _player.platform;
    if (platform is NativePlayer) {
      // Cold chunk fetches can exceed mpv's default 60s network timeout,
      // which kills playback with no visible error. Give the network room.
      platform.setProperty('network-timeout', '300');
    }
    _bufferingSub = _player.stream.buffering.listen((b) {
      if (mounted) setState(() => _buffering = b);
    });
    // Linux screensaver/lock inhibit while playback runs — the wakelock the
    // Video widget holds covers the other platforms (see ScreenWake docs).
    _playingSub = _player.stream.playing.listen((playing) {
      if (!_isAudio) ScreenWake.instance.setPlaying(playing);
      if (mounted) setState(() => _playing = playing);
      // Feeds the idle auto-pause: while something plays the network
      // never pauses itself, and pressing play lifts an automatic pause.
      NetworkPause.instance.setStreamingActive(this, playing);
      NowPlaying.instance.updatePlayback(this, playing: playing);
    });
    // mpv reports error-level log lines that are not fatal — e.g. a
    // hardware decoder that fails to open ("could not open codec")
    // right before it falls back to software and plays fine. Only treat
    // an error as fatal while nothing has played yet; once frames are
    // rendering, errors would show a "Playback failed" overlay on top
    // of a working video.
    _errorSub = _player.stream.error.listen((e) {
      if (!mounted || _playbackStarted) return;
      setState(() => _error = e);
      // A streamed file that errors before the first frame is usually a
      // connectivity problem, not a broken file — an unreachable network
      // makes /xor fail and mpv print misleading lines like "Failed to
      // recognize file format." Probe the client and reword.
      if (!_isLocal) unawaited(_explainStreamError());
    });
    _positionSub = _player.stream.position.listen(_onPosition);
    _durationSub = _player.stream.duration.listen((d) {
      if (mounted) setState(() => _duration = d);
    });
    _completedSub = _player.stream.completed.listen((done) {
      if (done) _onCompleted();
    });
    _videoParamsSub = _player.stream.videoParams.listen(_onVideoParams);
    _healthTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_isLocal || !_buffering || _error != null) return;
      final health = await EmbeddedClient.health();
      if (mounted) setState(() => _fetchedBytes = health.fetchedBytes);
    });
    _feedNowPlaying();
    unawaited(() async {
      // An idle auto-pause lifts the moment the user plays something —
      // cleared before mpv's first request can hit the local server.
      await NetworkPause.instance.noteActivity();
      if (!_isLocal) {
        await waitWhileConnecting(
          cancelled: () => !mounted,
          onWaiting: (h) {
            if (mounted) setState(() => _connectingAttempts = h.attempts);
          },
        );
        if (!mounted) return;
        if (_connectingAttempts != null) {
          setState(() => _connectingAttempts = null);
        }
      }
      await _windowReady;
      if (!mounted) return;
      await _player.open(
        Media(
          widget.url,
          start: widget.resumeFrom > Duration.zero ? widget.resumeFrom : null,
        ),
      );
    }());
  }

  /// Creates the X11 window and points mpv at it. mpv then decodes, times
  /// and presents the picture itself (its own GPU output and vsync), as the
  /// standalone player does.
  Future<void> _setUpOwnWindow() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await _controller.platform.future;
      final xid = await VideoWindow.create();
      if (xid == null) {
        debugPrint('player: no video window — the picture cannot be shown');
        return;
      }
      _windowXid = xid;
      if (!mounted) {
        unawaited(VideoWindow.destroy(xid));
        return;
      }
      final env = Platform.environment;
      final sync = env['WATCHIT_MPV_VIDEO_SYNC'] ?? '';
      // mpv's own log, for reports: WATCHIT_MPV_LOG_FILE=/path/mpv.log
      final logFile = env['WATCHIT_MPV_LOG_FILE'] ?? '';
      if (logFile.isNotEmpty) {
        await platform.setProperty('log-file', logFile);
      }
      // `wid` must be in place before the output is created.
      await platform.setProperty('wid', '$xid');
      await platform.setProperty('input-cursor', 'no');
      await platform.setProperty('input-vo-keyboard', 'no');
      await platform.setProperty('cursor-autohide', 'no');
      await platform.setProperty('force-window', 'no');
      // Flutter's subtitle text would sit under the window.
      await platform.setProperty('sub-visibility', 'yes');
      await platform.setProperty(
        'video-sync',
        sync.isEmpty ? 'display-resample' : sync,
      );
      // llvmpipe and other software GL: mpv's gpu output refuses them
      // unless told otherwise, and falls back to the plain X11 output.
      if (env['WATCHIT_MPV_GPU_SW'] == '1') {
        await platform.setProperty('gpu-sw', 'yes');
      }
      final vo = env['WATCHIT_MPV_VO'] ?? '';
      await platform.setProperty(
        'vo',
        vo.isNotEmpty ? vo : (Platform.isWindows ? 'gpu' : 'gpu,x11'),
      );
    } catch (e) {
      debugPrint('player: video window setup failed: $e');
    }
  }

  /// Stops mpv's output, then the player, then removes the X11 window (in
  /// that order: mpv's own window lives inside ours).
  Future<void> _tearDownPlayer() async {
    final xid = _windowXid;
    final platform = _player.platform;
    try {
      await _windowReady;
      if (xid != null && platform is NativePlayer) {
        await platform.setProperty('vo', 'null');
      }
    } catch (_) {}
    try {
      await _player.dispose();
    } finally {
      final id = _windowXid ?? xid;
      if (id != null) await VideoWindow.destroy(id);
    }
  }

  /// When a pre-first-frame error hits a network stream, check whether
  /// the embedded client can actually reach the Autonomi network and, if
  /// not, replace the raw mpv line with what is really wrong (see
  /// [connectivityErrorFor]).
  Future<void> _explainStreamError() async {
    final health = await EmbeddedClient.health();
    if (!mounted || _playbackStarted || _error == null) return;
    final reworded = connectivityErrorFor(health);
    if (reworded == null) return;
    setState(() {
      _errorTitle = reworded.title;
      _error = reworded.message;
    });
  }

  /// Music files opened via the detail page get the media notification
  /// (screen-off playback + lock-screen controls). Video stays out on
  /// purpose: it holds a screen wakelock while watched and stops
  /// mattering when backgrounded.
  void _feedNowPlaying() {
    if (!parseMediaName(_entry.name).isAudio) return;
    final meta = MetadataService.instance.metadataFor(_entry);
    final parsed = parseMediaName(_entry.name);
    NowPlaying.instance.setTrack(
      this,
      NowPlayingTrack(
        // For music, meta.title is the album; the track's own name comes
        // from its edited label or the parsed file name.
        title:
            episodeNameFromLabel(meta.episodeLabel) ??
            parsed.trackTitle ??
            meta.title,
        artist: meta.trackArtist ?? meta.artist,
        album: parsed.trackMarker == null ? null : meta.title,
        artworkPath: meta.episodePosterFilePath ?? meta.posterFilePath,
      ),
      handlers: NowPlayingHandlers(
        onPlay: () => unawaited(_player.play()),
        onPause: () => unawaited(_player.pause()),
        onSeek: (pos) => unawaited(_player.seek(pos)),
        onStop: () => unawaited(_player.pause()),
      ),
    );
  }

  /// Addresses whose resolution was recorded this session (mpv re-emits
  /// params on seeks and track changes).
  final Set<String> _resolutionNoted = {};

  /// Learn the playing file's resolution from mpv and persist it as the
  /// entry's format label — imported datamaps have no way to know it
  /// before first playback. Entries that already carry a label (the
  /// seed catalog's probed `480p H.264`) are left alone.
  void _onVideoParams(VideoParams params) {
    final h = params.dh ?? params.h;
    if (h == null || h <= 0) return;
    if (_entry.videoInfo != null && _entry.videoInfo!.isNotEmpty) return;
    if (!_resolutionNoted.add(_entry.address.toLowerCase())) return;
    unawaited(
      LibraryStore.noteEntryInfo(_entry.address, videoInfo: resolutionLabel(h)),
    );
  }

  void _onPosition(Duration pos) {
    if (pos <= Duration.zero) return;
    _position = pos;
    // The audio layout draws its own seek bar off _position.
    if ((_isAudio || TvSettings.instance.enabled) && mounted) setState(() {});
    NowPlaying.instance.updatePlayback(
      this,
      position: pos,
      duration: _player.state.duration,
    );
    if (!_playbackStarted) {
      _playbackStarted = true;
      // Playback is demonstrably working — drop any earlier error
      // (a failed decoder attempt that mpv recovered from).
      if (mounted) {
        setState(() {
          _error = null;
          _errorTitle = null;
        });
      }
    }
    // Throttled resume-point save; the final position is saved in
    // dispose so quitting mid-playback loses at most nothing.
    final now = DateTime.now();
    if (now.difference(_lastSave) >= const Duration(seconds: 5)) {
      _lastSave = now;
      _saveProgress();
    }
  }

  void _saveProgress({bool notify = false}) {
    // Nothing to save before the first frame (a start-and-quit during
    // buffering must not wipe an existing resume point), and nothing
    // after the end was recorded as watched.
    if (!_playbackStarted || _completed || _position <= Duration.zero) return;
    unawaited(
      WatchStateStore.instance.record(
        _entry,
        position: _position,
        duration: _player.state.duration,
        // Saves during playback stay quiet (the pages under the player
        // must not rebuild every five seconds); the save on close notifies.
        notify: notify,
      ),
    );
  }

  void _onCompleted() {
    if (!_playbackStarted || _completed) return;
    _completed = true;
    unawaited(
      WatchStateStore.instance.markCompleted(
        _entry,
        duration: _player.state.duration,
      ),
    );
    final next = widget.nextFor?.call(_entry);
    if (next == null || !mounted) return;
    // Chain rule: a downloaded next episode always chains; a streamed
    // one needs the network — offline the chain stops here, with no
    // skipping ahead to a later downloaded episode. Live probe, so a
    // connection lost mid-episode is caught between poll ticks.
    final nextIsLocal = widget.sourceFor?.call(next)?.local ?? false;
    unawaited(() async {
      var chain = await canChainInto(nextIsLocal: nextIsLocal);
      if (!chain && !nextIsLocal && NetworkPause.instance.paused) {
        // Offline mode, and the next one is not downloaded: ask rather
        // than stop without a word. "Go online" plays it at once.
        if (!mounted) return;
        final online = await confirmLeaveOfflineMode(
          context,
          message:
              'The next one is not downloaded, so playing it needs '
              'the network. Turn offline mode off and play it?',
        );
        if (!online || !mounted || !_completed || _upNext != null) return;
        chain = await canChainInto(nextIsLocal: false);
        if (!chain || !mounted || !_completed || _upNext != null) return;
        _upNext = next;
        _playNext();
        return;
      }
      if (!chain || !mounted || !_completed || _upNext != null) return;
      setState(() {
        _upNext = next;
        _countdown = 5;
      });
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _trackMenuOpen) return;
        if (_countdown <= 1) {
          _playNext();
        } else {
          setState(() => _countdown--);
        }
      });
    }());
  }

  /// Take or release the frame's full-bleed hold to match the current
  /// entry. Deferred to post-frame: the hold flips during build/unmount,
  /// when notifying the frame's listeners is illegal.
  void _syncFullBleed() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final want = _tvVideo;
      if (want == _fullBleedHeld) return;
      _fullBleedHeld = want;
      want
          ? TvSettings.instance.pushFullBleed()
          : TvSettings.instance.popFullBleed();
    });
  }

  /// Roll straight into the next episode inside this player. The
  /// pause-downloads decision made for the first episode carries over —
  /// chaining never re-prompts.
  void _playNext() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    final next = _upNext;
    if (next == null) return;
    final fallback = streamUrl(EmbeddedClient.baseUrl(), next);
    final source =
        widget.sourceFor?.call(next) ??
        (fallback == null ? null : (url: fallback, local: false));
    if (source == null) return;
    final meta = MetadataService.instance.metadataFor(next);
    setState(() {
      _entry = next;
      _syncFullBleed();
      _title = playerTitle(meta);
      _isLocal = source.local;
      _url = source.url;
      _upNext = null;
      _completed = false;
      _playbackStarted = false;
      _buffering = true;
      _error = null;
      _errorTitle = null;
      _position = Duration.zero;
      _duration = Duration.zero;
    });
    _rebuildSeekPreview();
    _applyAudioVolume();
    _feedNowPlaying();
    _player.open(Media(source.url));
  }

  /// (Re)creates the hover-thumbnail source when the playing file
  /// changes — local desktop video only, null otherwise.
  void _rebuildSeekPreview() {
    _seekPreview?.dispose();
    _seekPreview = null;
    if (_isLocal && isDesktopPlatform && !_isAudio) {
      _seekPreview = SeekPreview(source: _url);
    }
  }

  /// The vendored fork's seek-bar hover preview: thumbnails for local
  /// files, a bare timestamp bubble for streamed ones (where a frame
  /// grab would cost a network prefetch window per hover point).
  Widget _buildSeekPreview(BuildContext context, Duration position) =>
      VideoWindowHole(
        child: SeekPreviewCard(preview: _seekPreview, position: position),
      );

  void _seekRelative(Duration delta) {
    var target = _player.state.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    final duration = _player.state.duration;
    if (duration > Duration.zero && target > duration) target = duration;
    unawaited(_player.seek(target));
  }

  void _seekToFraction(double fraction) {
    final duration = _player.state.duration;
    if (duration <= Duration.zero) return;
    unawaited(_player.seek(duration * fraction));
  }

  void _applyAudioVolume() {
    if (_isAudio) unawaited(_player.setVolume(AudioVolume.instance.value));
  }

  void _volumeBy(double delta) {
    final volume = (_player.state.volume + delta).clamp(0.0, 100.0);
    unawaited(_player.setVolume(volume));
  }

  void _toggleMute() {
    final volume = _player.state.volume;
    if (volume > 0) {
      _lastVolume = volume;
      unawaited(_player.setVolume(0));
    } else {
      unawaited(_player.setVolume(_lastVolume > 0 ? _lastVolume : 100));
    }
  }

  /// The desktop keyboard map (UI-DESIGN §5) — replaces the vendored
  /// controls' stock bindings via the theme, so the app owns every key.
  Map<ShortcutActivator, VoidCallback> _desktopShortcuts() {
    final isKid = ProfileStore.instance.isKid;
    return playerKeyboardShortcuts(
      PlayerShortcutActions(
        playOrPause: () => unawaited(_player.playOrPause()),
        play: () => unawaited(_player.play()),
        pause: () => unawaited(_player.pause()),
        seekBy: _seekRelative,
        seekToFraction: _seekToFraction,
        volumeBy: _volumeBy,
        toggleMute: _toggleMute,
        toggleFullscreen: () =>
            unawaited(_videoKey.currentState?.toggleFullscreen()),
        exitFullscreen: () =>
            unawaited(_videoKey.currentState?.exitFullscreen()),
        showHelp: () => unawaited(
          showPlayerShortcutHelp(
            context,
            showScreenshotRow: !isKid,
            showStatsRow: !_isAudio,
          ),
        ),
        screenshot: isKid ? null : () => unawaited(_useFrameAsPoster()),
        toggleStats: _isAudio ? null : _toggleStats,
      ),
    );
  }

  void _toggleStats() {
    setState(() => _showStats = !_showStats);
    if (_showStats) unawaited(_resolveStatsEnvironment());
  }

  Future<void> _resolveStatsEnvironment() async {
    if (_appVersion == null) {
      try {
        final info = await PackageInfo.fromPlatform();
        _appVersion = 'v${info.version}-alpha.${info.buildNumber}';
      } catch (_) {
        _appVersion = 'unknown';
      }
    }
    try {
      _videoOutputHardware = await nativeVideoOutputIsHardware(
        await _player.handle,
      );
    } catch (_) {
      _videoOutputHardware = null;
    }
    if (mounted) setState(() {});
  }

  /// The environment section of the copied stats report (ordered).
  Map<String, String> _statsEnvironment(BuildContext context) {
    final view = View.of(context);
    final size = MediaQuery.sizeOf(context);
    final env = Platform.environment;
    String knob(String name, String fallback) =>
        (env[name] ?? '').isEmpty ? '$fallback (default)' : env[name]!;
    final refresh = view.display.refreshRate;
    return {
      'App': _appVersion ?? 'unknown',
      'OS': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      'Flutter renderer': ImpellerSettings.currentRenderer ?? 'default',
      if (_ownWindow)
        'Video output':
            'mpv window (${Platform.isWindows ? 'Windows child window' : 'X11'}): '
            'mpv presents the picture itself, not through Flutter'
      else
        'Video output': switch (_videoOutputHardware) {
          true => 'hardware (mpv → GL texture, isolated EGL context)',
          false => 'software (mpv → pixel buffer upload)',
          null => 'unknown',
        },
      'Display':
          '${refresh > 0 ? '${refresh.toStringAsFixed(0)} Hz' : 'refresh unknown'}'
          ' · window ${size.width.round()}×${size.height.round()}'
          ' @${view.devicePixelRatio.toStringAsFixed(2)}x',
      'Source': _isLocal ? 'local file' : 'network stream',
      'Software decoding setting': widget.softwareDecode ? 'on' : 'off',
      // With mpv's own render thread (Linux hardware path, default on)
      // the default is display-resample; the mpv `video-sync` property in
      // the raw block below is what is really in force.
      'Pacing: video-sync': knob(
        'WATCHIT_MPV_VIDEO_SYNC',
        _ownWindow || (Platform.isLinux && env['WATCHIT_RENDER_THREAD'] != '0')
            ? 'display-resample'
            : 'audio',
      ),
      'Pacing: video-timing-offset': knob('WATCHIT_MPV_TIMING_OFFSET', '0.025'),
      'Pacing: block-for-target-time': knob(
        'WATCHIT_MPV_BLOCK_FOR_TARGET_TIME',
        '0',
      ),
      // The GDK frame-sync knob (Linux X11): `0` takes the window out of
      // the compositor's _NET_WM_FRAME_DRAWN pacing from the start, `1`
      // keeps it in; unset, it goes off at the first fullscreen video.
      'Pacing: gdk-frame-sync': knob(
        'WATCHIT_GDK_FRAME_SYNC',
        'off at fullscreen video',
      ),
      // Desktop-session facts for the judder triage: the session type and
      // desktop name the compositor, the GDK_* variables and the NVIDIA /
      // Mesa vblank overrides are the knobs a tester may have set. Only
      // the set ones print (plus the always-useful session pair).
      'Session':
          '${env['XDG_SESSION_TYPE'] ?? 'unknown'} · '
          '${env['XDG_CURRENT_DESKTOP'] ?? env['DESKTOP_SESSION'] ?? 'unknown desktop'}',
      for (final name in const [
        'GDK_SCALE',
        'GDK_DPI_SCALE',
        'GDK_BACKEND',
        'GDK_GL',
        '__GL_SYNC_TO_VBLANK',
        '__GL_THREADED_OPTIMIZATIONS',
        'vblank_mode',
        'LIBGL_ALWAYS_SOFTWARE',
        'GDK_DEBUG',
      ])
        if ((env[name] ?? '').isNotEmpty) 'Env: $name': env[name]!,
    };
  }

  /// One display refresh in ms (60 Hz when the platform reports none).
  double _frameBudgetMs(BuildContext context) {
    final r = View.of(context).display.refreshRate;
    return r > 0 ? 1000 / r : 1000 / 60;
  }

  Widget _statsOverlay(BuildContext context) => PlaybackStatsOverlay(
    read: _readMpvProperty,
    readRender: _readRenderInfo,
    environment: _statsEnvironment(context),
    frameBudgetMs: _frameBudgetMs(context),
  );

  /// The native output's render counters for the stats card — null when
  /// the platform plugin has none (not Linux, fake backends, disposed).
  Future<Map<String, Object?>?> _readRenderInfo() async {
    if (_player.platform is! NativePlayer) return null;
    try {
      return await nativeVideoOutputRenderInfo(await _player.handle);
    } catch (_) {
      return null;
    }
  }

  /// One mpv property for the stats overlay — null whenever the native
  /// player can't answer (web/fake backends, disposed, unknown property).
  Future<String?> _readMpvProperty(String property) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return null;
    try {
      return await platform.getProperty(property);
    } catch (_) {
      return null;
    }
  }

  /// The stats card as a top-button-bar member (fullscreen themes): the bar
  /// is a fixed-height Row, so the card hangs below it through an
  /// OverflowBox instead of overflowing the Row.
  Widget _statsCardInBar(double barHeight) => SizedBox(
    width: 460,
    height: barHeight,
    child: OverflowBox(
      alignment: Alignment.topLeft,
      minHeight: 0,
      maxHeight: double.infinity,
      maxWidth: 460,
      child: VideoWindowHole(child: Builder(builder: _statsOverlay)),
    ),
  );

  /// The desktop controls' top-right stats toggle (beside the frame-capture
  /// button); the same action the `I` key runs.
  Widget _statsButton({required bool desktop}) => desktop
      ? MaterialDesktopCustomButton(
          onPressed: _toggleStats,
          icon: const Icon(Icons.query_stats),
        )
      : MaterialCustomButton(
          onPressed: _toggleStats,
          icon: const Icon(Icons.query_stats),
        );

  void _dismissUpNext() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    setState(() => _upNext = null);
  }

  /// "Use this frame as artwork": grab the current video frame off mpv
  /// and save it as the playing entry's user poster (pause at the
  /// perfect moment, tap the camera). The companion to Edit details'
  /// sampled-frame picker; the row keeps its displayed title/details.
  Future<void> _useFrameAsPoster() async {
    final bytes = await _player.screenshot();
    if (!mounted) return;
    if (bytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No frame to capture yet — wait for the video '
            'to start.',
          ),
        ),
      );
      return;
    }
    final key = parseMediaName(_entry.name).lookupKey;
    final meta = MetadataService.instance.metadataFor(_entry);
    final name = await saveUserPoster(key, bytes);
    await saveUserDetails(
      lookupKey: key,
      title: meta.title,
      year: meta.year,
      overview: meta.overview,
      posterFile: Value(name),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Frame saved as this title\'s artwork')),
    );
  }

  @override
  void dispose() {
    if (_fullBleedHeld) {
      _fullBleedHeld = false;
      final tv = TvSettings.instance;
      WidgetsBinding.instance.addPostFrameCallback((_) => tv.popFullBleed());
    }
    AudioVolume.instance.removeListener(_applyAudioVolume);
    _saveProgress(notify: true);
    _healthTimer?.cancel();
    _countdownTimer?.cancel();
    _bufferingSub?.cancel();
    _playingSub?.cancel();
    ScreenWake.instance.setPlaying(false);
    NetworkPause.instance.setStreamingActive(this, false);
    NowPlaying.instance.clear(this);
    _errorSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completedSub?.cancel();
    _videoParamsSub?.cancel();
    _seekPreview?.dispose();
    if (_ownWindow) {
      unawaited(_tearDownPlayer());
    } else {
      _player.dispose();
    }
    super.dispose();
  }

  Widget _bufferingOverlay(BuildContext context) {
    final t = WiTokens.of(context);
    if (_isLocal) {
      // Local files open near-instantly — no network progress to narrate.
      return Container(
        color: Colors.black54,
        alignment: Alignment.center,
        child: CircularProgressIndicator(color: t.accent),
      );
    }
    final attempts = _connectingAttempts;
    if (attempts != null) {
      return ConnectingOverlay(attempts: attempts);
    }
    return Container(
      color: Colors.black54,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: t.accent),
          const SizedBox(height: 16),
          Text(
            'Fetching from the Autonomi network…',
            style: TextStyle(color: t.bone, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            _fetchedBytes > 0
                ? '${byteLabel(_fetchedBytes)} retrieved'
                : 'waiting for first chunks',
            style: TextStyle(color: t.boneDim, fontSize: 12),
          ),
          const SizedBox(height: 12),
          Text(
            'First start can take a few minutes\nwhile chunks are located.',
            textAlign: TextAlign.center,
            style: TextStyle(color: t.ash, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _errorOverlay(BuildContext context) {
    final t = WiTokens.of(context);
    return Container(
      color: Colors.black87,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, color: t.accent, size: 40),
          const SizedBox(height: 12),
          Text(
            _errorTitle ?? 'Playback failed',
            style: TextStyle(
              color: t.bone,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _error ?? '',
            textAlign: TextAlign.center,
            style: TextStyle(color: t.boneDim, fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// Bottom "Up next" banner shown when an episode ends: the next
  /// episode's name with an auto-play countdown, Play now, and dismiss.
  Widget _upNextOverlay(BuildContext context, MediaEntry next) {
    final t = WiTokens.of(context);
    final meta = MetadataService.instance.metadataFor(next);
    return Align(
      alignment: Alignment.bottomCenter,
      child: VideoWindowHole(
        child: Container(
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
          decoration: BoxDecoration(
            color: t.ink2.withValues(alpha: 0.95),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'UP NEXT',
                      style: TextStyle(
                        fontSize: 10,
                        letterSpacing: 1.5,
                        fontWeight: FontWeight.w700,
                        color: t.accent,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      playerTitle(meta),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: t.bone,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Playing in $_countdown s',
                      style: TextStyle(fontSize: 11.5, color: t.boneDim),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              FilledButton(
                onPressed: _playNext,
                style: FilledButton.styleFrom(
                  backgroundColor: t.accent,
                  foregroundColor: t.ink,
                ),
                child: const Text('Play now'),
              ),
              IconButton(
                tooltip: 'Dismiss',
                onPressed: _dismissUpNext,
                icon: Icon(Icons.close, color: t.boneDim, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tv = TvSettings.instance.enabled;
    // Full-bleed video: the frame's padding is gone, so the player insets
    // its own overlays (transport, buffering/error/up-next) by the same
    // overscan margins the frame would have applied.
    final overlayInset = _tvVideo
        ? TvSettings.instance.overscanInsets(MediaQuery.sizeOf(context))
        : EdgeInsets.zero;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: tv
          ? null
          : AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(_title, style: const TextStyle(fontSize: 15)),
            ),
      body: SafeArea(
        child: _tvTransport(
          Stack(
            fit: StackFit.expand,
            children: [
              // Music: artwork + transport instead of a black video surface
              // (no frame-capture button — there are no frames).
              if (_isAudio)
                AudioPlayerView(
                  entry: _entry,
                  position: _position,
                  duration: _duration,
                  playing: _playing,
                  onPlayPause: () => unawaited(_player.playOrPause()),
                  onSeek: (pos) => unawaited(_player.seek(pos)),
                )
              else if (tv)
                Video(
                  controller: _controller,
                  controls: null,
                  subtitleViewConfiguration: const SubtitleViewConfiguration(
                    visible: false,
                  ),
                )
              else
                // The stock controls draw their own grey buffering spinner in
                // the centre of the video; our branded overlay already covers
                // buffering, so blank out the built-in one on all platforms.
                // The bottom controls default to zero bottom margin, which puts
                // them on top of the Android navigation buttons — lift them
                // clear, and draw the seek bar at twice the stock thickness.
                MaterialVideoControlsTheme(
                  normal: kDefaultMaterialVideoControlsThemeData.copyWith(
                    bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
                    bottomButtonBarMargin: const EdgeInsets.only(
                      left: 16,
                      right: 8,
                      bottom: 48,
                    ),
                    seekBarMargin: const EdgeInsets.only(
                      left: 16,
                      right: 16,
                      bottom: 48,
                    ),
                    seekBarHeight: 4.8,
                    topButtonBar: [
                      const Spacer(),
                      _statsButton(desktop: false),
                      if (!ProfileStore.instance.isKid)
                        MaterialCustomButton(
                          onPressed: () => unawaited(_useFrameAsPoster()),
                          icon: const Icon(Icons.photo_camera_outlined),
                        ),
                    ],
                  ),
                  fullscreen: kDefaultMaterialVideoControlsThemeDataFullscreen
                      .copyWith(
                        bufferingIndicatorBuilder: (_) =>
                            const SizedBox.shrink(),
                        bottomButtonBarMargin: const EdgeInsets.only(
                          left: 16,
                          right: 8,
                          bottom: 64,
                        ),
                        seekBarMargin: const EdgeInsets.only(
                          left: 16,
                          right: 16,
                          bottom: 64,
                        ),
                        seekBarHeight: 4.8,
                        topButtonBar: [
                          // Fullscreen is its own route above this Stack,
                          // so the stats card rides the top bar there.
                          if (_showStats)
                            _statsCardInBar(
                              kDefaultMaterialVideoControlsThemeDataFullscreen
                                  .buttonBarHeight,
                            ),
                          const Spacer(),
                          _statsButton(desktop: false),
                          if (!ProfileStore.instance.isKid)
                            MaterialCustomButton(
                              onPressed: () => unawaited(_useFrameAsPoster()),
                              icon: const Icon(Icons.photo_camera_outlined),
                            ),
                        ],
                      ),
                  child: MaterialDesktopVideoControlsTheme(
                    normal: desktopControlsTheme(
                      kDefaultMaterialDesktopVideoControlsThemeData,
                      keyboardShortcuts: _desktopShortcuts(),
                      seekBarHoverPreviewBuilder: _buildSeekPreview,
                      topButtonBar: [
                        const Spacer(),
                        _statsButton(desktop: true),
                        if (!ProfileStore.instance.isKid)
                          MaterialDesktopCustomButton(
                            onPressed: () => unawaited(_useFrameAsPoster()),
                            icon: const Icon(Icons.photo_camera_outlined),
                          ),
                      ],
                    ),
                    fullscreen: desktopControlsTheme(
                      kDefaultMaterialDesktopVideoControlsThemeDataFullscreen,
                      keyboardShortcuts: _desktopShortcuts(),
                      seekBarHoverPreviewBuilder: _buildSeekPreview,
                      topButtonBar: [
                        // Fullscreen is its own route above this Stack,
                        // so the stats card rides the top bar there.
                        if (_showStats)
                          _statsCardInBar(
                            kDefaultMaterialDesktopVideoControlsThemeDataFullscreen
                                .buttonBarHeight,
                          ),
                        const Spacer(),
                        _statsButton(desktop: true),
                        if (!ProfileStore.instance.isKid)
                          MaterialDesktopCustomButton(
                            onPressed: () => unawaited(_useFrameAsPoster()),
                            icon: const Icon(Icons.photo_camera_outlined),
                          ),
                      ],
                    ),
                    child: Video(key: _videoKey, controller: _controller),
                  ),
                ),
              // The dim scrims stay full-bleed (their content is centered,
              // overscan-safe); only the bottom-anchored banner insets.
              if (_error != null)
                VideoWindowHole(child: _errorOverlay(context))
              else if (_buffering)
                VideoWindowHole(child: _bufferingOverlay(context)),
              if (_upNext != null)
                Padding(
                  padding: overlayInset,
                  child: _upNextOverlay(context, _upNext!),
                ),
              // `I` — playback statistics, top-left (windowed mode; the
              // fullscreen route carries its own copy in the top button
              // bar, see the desktop fullscreen theme below).
              if (_showStats && !_isAudio)
                Padding(
                  padding: overlayInset,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: VideoWindowHole(
                      child: Builder(builder: _statsOverlay),
                    ),
                  ),
                ),
            ],
          ),
          overlayInset,
        ),
      ),
    );
  }

  Widget _tvTransport(Widget child, EdgeInsets inset) {
    // Music renders its own transport (AudioPlayerView's seek bar +
    // play/skip buttons, D-pad-traversable since the WiSeekSlider fix);
    // wrapping it in the TV video overlay stacked a SECOND control bar
    // on top (Fire TV report, 2026-09-13). The TV overlay exists for
    // the bare video surface only — the remote's Back key still exits.
    // The overlay's media fast-forward/rewind handling was lost with
    // it, so AudioMediaKeys restores those keys from any focus
    // (Google TV Streamer report, issue #11).
    if (_isAudio) {
      return AudioMediaKeys(
        position: _position,
        duration: _duration,
        onSeek: (position) => unawaited(_player.seek(position)),
        child: child,
      );
    }
    if (!TvSettings.instance.enabled) return child;
    return TvPlayerControls(
      inset: inset,
      title: _title,
      position: _position,
      duration: _duration,
      playing: _playing,
      onPlayPause: () => unawaited(_player.playOrPause()),
      onSeek: (position) => unawaited(_player.seek(position)),
      onExit: () => Navigator.of(context).pop(),
      onNext: _upNext == null ? null : _playNext,
      onTracks: _showTracks,
      captions: SubtitleView(
        controller: _controller,
        configuration: SubtitleViewConfiguration(
          textScaler: MediaQuery.textScalerOf(context),
          style: const TextStyle(
            fontSize: 24,
            height: 1.4,
            color: Colors.white,
            backgroundColor: Color(0xbb000000),
          ),
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        ),
      ),
      child: child,
    );
  }

  Future<void> _showTracks() async {
    _trackMenuOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => StreamBuilder<Tracks>(
          stream: _player.stream.tracks,
          initialData: _player.state.tracks,
          builder: (_, available) => StreamBuilder<Track>(
            stream: _player.stream.track,
            initialData: _player.state.track,
            builder: (_, selected) => TvTrackMenu(
              tracks: available.data ?? const Tracks(),
              selected: selected.data ?? const Track(),
              onAudio: _player.setAudioTrack,
              onCaption: _player.setSubtitleTrack,
              onLoadCaptions: _loadCaptionFile,
              onPasteCaptions: _pasteCaptionText,
            ),
          ),
        ),
      );
    } finally {
      _trackMenuOpen = false;
    }
  }

  Future<void> _loadCaptionFile() async {
    final entry = _entry;
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Captions',
          extensions: ['srt', 'vtt'],
          mimeTypes: ['application/x-subrip', 'text/vtt', 'text/plain'],
        ),
      ],
    );
    if (file == null || !mounted || entry != _entry) return;
    if (await file.length() > CaptionFile.maxBytes) {
      throw const FormatException('Caption size');
    }
    final caption = CaptionFile.parse(file.name, await file.readAsBytes());
    if (!mounted || entry != _entry) return;
    await _player.setSubtitleTrack(
      SubtitleTrack.data(
        caption.text,
        title: caption.name,
        language: caption.language,
      ),
    );
  }

  Future<void> _pasteCaptionText() async {
    final entry = _entry;
    final caption = await showDialog<CaptionFile>(
      context: context,
      builder: (_) => const CaptionTextDialog(),
    );
    if (caption == null || !mounted || entry != _entry) return;
    await _player.setSubtitleTrack(
      SubtitleTrack.data(
        caption.text,
        title: caption.name,
        language: caption.language,
      ),
    );
  }
}

/// Player/app-bar title for [meta]: `Show · S01E02 · Name` for episodes,
/// the plain title otherwise.
String playerTitle(MediaMetadata meta) => meta.episodeLabel == null
    ? meta.title
    : '${meta.title} · ${meta.episodeLabel}';

/// The audio layout [PlayerScreen] shows for music: square artwork
/// (the track's own art beats the album cover), track title and credit,
/// a seek bar, and play/pause with ±10s/30s skips. The heavy lifting —
/// mpv, resume points, watch states, the media notification — stays in
/// [PlayerScreen]; this widget only renders and forwards taps.
class AudioPlayerView extends StatelessWidget {
  const AudioPlayerView({
    super.key,
    required this.entry,
    required this.position,
    required this.duration,
    required this.playing,
    required this.onPlayPause,
    required this.onSeek,
  });

  final MediaEntry entry;
  final Duration position;
  final Duration duration;
  final bool playing;
  final VoidCallback onPlayPause;
  final ValueChanged<Duration> onSeek;

  static String _clock(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  void _seekBy(Duration delta) {
    var target = position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (duration > Duration.zero && target > duration) target = duration;
    onSeek(target);
  }

  @override
  Widget build(BuildContext context) {
    final t = WiTokens.of(context);
    // Rebuild as the artwork lands in the metadata cache.
    return ListenableBuilder(
      listenable: MetadataService.instance,
      builder: (context, _) {
        final meta = MetadataService.instance.metadataFor(entry);
        final parsed = parseMediaName(entry.name);
        final trackTitle =
            episodeNameFromLabel(meta.episodeLabel) ??
            parsed.trackTitle ??
            meta.title;
        final artist = meta.trackArtist ?? meta.artist;
        // For music meta.title is the album — show it under the credit
        // when this is a numbered album track.
        final album = parsed.trackMarker == null ? null : meta.title;
        final maxMs = duration.inMilliseconds;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 320,
                      maxHeight: 320,
                    ),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child:
                            entryPosterImage(meta, fit: BoxFit.cover) ??
                            Container(
                              color: t.ink2,
                              child: Icon(
                                Icons.music_note,
                                color: t.ash,
                                size: 96,
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                trackTitle,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: t.bone,
                ),
              ),
              if (artist != null || album != null) ...[
                const SizedBox(height: 4),
                Text(
                  [artist, album].nonNulls.join(' · '),
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: t.boneDim),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    _clock(position),
                    style: TextStyle(
                      fontSize: 11,
                      color: t.ash,
                      fontFamily: wiMonoFamily,
                      fontFamilyFallback: wiMonoFallback,
                    ),
                  ),
                  Expanded(
                    child: WiSeekSlider(
                      // On TV the remote should seek the moment the
                      // player opens — nothing else pulls focus to the
                      // bar, so left/right otherwise did nothing until
                      // focus happened to land on it (issue #11).
                      autofocus: TvSettings.instance.enabled,
                      value: maxMs == 0
                          ? 0
                          : position.inMilliseconds.clamp(0, maxMs).toDouble(),
                      max: maxMs == 0 ? 1 : maxMs.toDouble(),
                      activeColor: t.accent,
                      inactiveColor: t.ink2,
                      onChanged: maxMs == 0
                          ? null
                          : (v) => onSeek(Duration(milliseconds: v.round())),
                    ),
                  ),
                  Text(
                    _clock(duration),
                    style: TextStyle(
                      fontSize: 11,
                      color: t.ash,
                      fontFamily: wiMonoFamily,
                      fontFamilyFallback: wiMonoFallback,
                    ),
                  ),
                ],
              ),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Back 10 seconds',
                        onPressed: () => _seekBy(const Duration(seconds: -10)),
                        icon: Icon(Icons.replay_10, size: 28, color: t.bone),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: playing ? 'Pause' : 'Play',
                        style: IconButton.styleFrom(
                          backgroundColor: t.accent,
                          foregroundColor: t.ink,
                        ),
                        onPressed: onPlayPause,
                        icon: Icon(
                          playing ? Icons.pause : Icons.play_arrow,
                          size: 32,
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Forward 30 seconds',
                        onPressed: () => _seekBy(const Duration(seconds: 30)),
                        icon: Icon(Icons.forward_30, size: 28, color: t.bone),
                      ),
                    ],
                  ),
                  WiVolumeControl(
                    activeColor: t.accent,
                    inactiveColor: t.ink2,
                    iconColor: t.ash,
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Desktop controls theme tweaks: the branded overlay replaces the stock
/// buffering spinner, and the mouse cursor fades out with the controls
/// instead of sitting on the film forever. [topButtonBar] carries the
/// screen's own buttons (frame-as-artwork capture); [keyboardShortcuts]
/// is the app-owned keyboard map (player_shortcuts.dart — replaces the
/// package's stock bindings); [seekBarHoverPreviewBuilder] renders the
/// hover thumbnail/timestamp above the seek bar (vendored-fork field).
MaterialDesktopVideoControlsThemeData desktopControlsTheme(
  MaterialDesktopVideoControlsThemeData base, {
  List<Widget> topButtonBar = const [],
  Map<ShortcutActivator, VoidCallback>? keyboardShortcuts,
  Widget Function(BuildContext context, Duration position)?
  seekBarHoverPreviewBuilder,
}) => base.copyWith(
  bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
  hideMouseOnControlsRemoval: true,
  topButtonBar: topButtonBar,
  keyboardShortcuts: keyboardShortcuts,
  seekBarHoverPreviewBuilder: seekBarHoverPreviewBuilder,
);

/// Shown over the player while the embedded client is still connecting
/// to the network; playback starts by itself once it is connected.
class ConnectingOverlay extends StatelessWidget {
  const ConnectingOverlay({super.key, required this.attempts});

  /// Connect attempts so far (shown from the second one on).
  final int attempts;

  @override
  Widget build(BuildContext context) {
    final t = WiTokens.of(context);
    return Container(
      color: Colors.black54,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: t.accent),
          const SizedBox(height: 16),
          Text(
            'Connecting to the Autonomi network…',
            style: TextStyle(color: t.bone, fontSize: 13),
          ),
          const SizedBox(height: 6),
          Text(
            attempts > 1
                ? 'Playback starts once connected · attempt $attempts'
                : 'Playback starts once connected',
            style: TextStyle(color: t.boneDim, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
