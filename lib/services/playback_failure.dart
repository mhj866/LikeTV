/// mpv may still report "playing" after rejecting the input.
String? playbackFailure(String message) {
  final s = message.toLowerCase();
  if (s.contains('recognize file format') || s.contains('invalid data found')) {
    return '线路没有返回有效视频';
  }
  if (s.contains('failed to open') ||
      s.contains('loading failed') ||
      s.contains('connection refused') ||
      s.contains('http error 4') ||
      s.contains('http error 5') ||
      s.contains('name resolution')) {
    return '视频地址暂时不可用';
  }
  return null;
}

class VideoStartup {
  int _missing = 0;
  bool stalled({
    required bool paused,
    required bool videoTrack,
    required int height,
    required Duration position,
  }) {
    if (paused || !videoTrack || height > 0 || position == Duration.zero) {
      _missing = 0;
      return false;
    }
    return ++_missing >= 6;
  }

  void reset() => _missing = 0;
}
