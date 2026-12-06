import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The music volume (0–100), shared by every audio surface — the album
/// page, the playlist page and the full-screen audio player — and
/// remembered across launches. The players listen and apply it; the
/// volume control ([WiVolumeControl]) writes it.
class AudioVolume extends ValueNotifier<double> {
  AudioVolume() : super(100);

  static AudioVolume instance = AudioVolume();

  static const prefKey = 'audio_volume_v1';

  bool _loaded = false;

  /// Level to return to when mute is lifted.
  double _beforeMute = 100;

  /// Reads the remembered level once; listeners hear it when it differs.
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getDouble(prefKey);
    if (stored != null) value = stored.clamp(0.0, 100.0);
  }

  void set(double level) {
    _loaded = true;
    value = level.clamp(0.0, 100.0);
    unawaited(_persist());
  }

  void toggleMute() {
    if (value > 0) {
      _beforeMute = value;
      set(0);
    } else {
      set(_beforeMute > 0 ? _beforeMute : 100);
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(prefKey, value);
  }
}
