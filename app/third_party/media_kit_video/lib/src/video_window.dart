// W@tch: mpv draws the picture into a window of its own (Linux X11, and
// Windows as a child window).
//
// See linux/include/media_kit_video/video_window.h and
// windows/video_window.h for the native halves. This
// file places that window from the widget tree:
//
// * [VideoWindowSurface] marks the area the picture fills (the video
//   controls wrap themselves in one, in the normal and the fullscreen route).
// * [VideoWindowHole] marks a widget that must stay visible above the
//   picture. Its rectangle is cut out of the window.
//
// Only widgets on the current route count, so a dialog or page pushed above
// the player hides the window.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class VideoWindow {
  VideoWindow._();

  static const _channel = MethodChannel('com.alexmercerind/media_kit_video');

  /// Whether the picture can be drawn by mpv in its own window. Set by
  /// [init]; false everywhere but Linux X11 and Windows, and with
  /// `WATCHIT_MPV_WINDOW=0`.
  static bool supported = false;

  /// Asks the platform once. Call before the first player is created.
  static Future<void> init() async {
    supported = false;
    if (kIsWeb || !(Platform.isLinux || Platform.isWindows)) return;
    if (Platform.environment['WATCHIT_MPV_WINDOW'] == '0') return;
    try {
      supported =
          await _channel.invokeMethod<bool>('VideoWindow.Supported') ?? false;
    } catch (_) {
      supported = false;
    }
  }

  static int? _xid;
  static Timer? _timer;
  static String? _lastSent;
  static bool _flushScheduled = false;
  static final List<_SurfaceState> _surfaces = [];
  static final Set<_HoleState> _holes = {};

  /// The X id of the window the widgets currently place, if any.
  static int? get xid => _xid;

  /// Creates a window. Null when it cannot be created.
  static Future<int?> create() async {
    if (!supported) return null;
    try {
      final id = await _channel.invokeMethod<int>('VideoWindow.Create');
      if (id == null || id == 0) return null;
      _xid = id;
      _lastSent = null;
      _timer ??= Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _flush(),
      );
      markDirty();
      return id;
    } catch (_) {
      return null;
    }
  }

  static Future<void> destroy(int id) async {
    if (_xid == id) {
      _xid = null;
      _lastSent = null;
      _timer?.cancel();
      _timer = null;
    }
    try {
      await _channel.invokeMethod('VideoWindow.Destroy', {'xid': id});
    } catch (_) {}
  }

  /// Re-reads the widget rectangles after the current frame.
  static void markDirty() {
    if (_xid == null || _flushScheduled) return;
    _flushScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _flushScheduled = false;
      _flush();
    });
  }

  static Rect? _rectOf(State state) {
    if (!state.mounted) return null;
    final box = state.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final dpr = View.of(state.context).devicePixelRatio;
    final origin = box.localToGlobal(Offset.zero);
    return Rect.fromLTWH(
      origin.dx * dpr,
      origin.dy * dpr,
      box.size.width * dpr,
      box.size.height * dpr,
    );
  }

  static void _flush() {
    final id = _xid;
    if (id == null) return;
    Rect? rect;
    for (final s in _surfaces.reversed) {
      if (!s.current) continue;
      rect = _rectOf(s);
      if (rect != null) break;
    }
    final holes = <int>[];
    if (rect != null) {
      for (final h in _holes) {
        if (!h.current) continue;
        final r = _rectOf(h);
        if (r == null || !r.overlaps(rect)) continue;
        holes.addAll([
          r.left.floor(),
          r.top.floor(),
          r.right.ceil() - r.left.floor(),
          r.bottom.ceil() - r.top.floor(),
        ]);
      }
    }
    final args = <String, Object?>{
      'xid': id,
      'visible': rect != null,
      'x': rect?.left.round() ?? 0,
      'y': rect?.top.round() ?? 0,
      'width': rect?.width.round() ?? 0,
      'height': rect?.height.round() ?? 0,
      'holes': holes,
    };
    final key = args.toString();
    if (key == _lastSent) return;
    _lastSent = key;
    unawaited(
      _channel.invokeMethod('VideoWindow.Update', args).catchError((_) {}),
    );
  }
}

/// The area the picture fills.
class VideoWindowSurface extends StatefulWidget {
  const VideoWindowSurface({super.key, required this.child});
  final Widget child;

  @override
  State<VideoWindowSurface> createState() => _SurfaceState();
}

class _SurfaceState extends State<VideoWindowSurface> {
  bool current = true;

  @override
  void initState() {
    super.initState();
    VideoWindow._surfaces.add(this);
  }

  @override
  void dispose() {
    VideoWindow._surfaces.remove(this);
    VideoWindow.markDirty();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    current = ModalRoute.of(context)?.isCurrent ?? true;
    VideoWindow.markDirty();
    return LayoutBuilder(
      builder: (context, _) {
        VideoWindow.markDirty();
        return widget.child;
      },
    );
  }
}

/// A widget that stays visible above the picture: its rectangle is cut out
/// of the video window. Costs nothing when no video window exists.
class VideoWindowHole extends StatefulWidget {
  const VideoWindowHole({super.key, required this.child});
  final Widget child;

  @override
  State<VideoWindowHole> createState() => _HoleState();
}

class _HoleState extends State<VideoWindowHole> {
  bool current = true;

  @override
  void initState() {
    super.initState();
    VideoWindow._holes.add(this);
  }

  @override
  void dispose() {
    VideoWindow._holes.remove(this);
    VideoWindow.markDirty();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    current = ModalRoute.of(context)?.isCurrent ?? true;
    VideoWindow.markDirty();
    return widget.child;
  }
}
