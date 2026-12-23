import '../models/video_item.dart';
import 'stream_probe_service.dart';
import 'vod_playback.dart';

typedef PlaybackPoint =
    ({
      VideoItem item,
      int line,
      int episode,
      int position,
      String? raw,
      List<QualityOption> options,
      QualityOption? quality,
      bool pinned,
    });

/// Owns selection order and the last working stream during a manual change.
class VodSession {
  final health = VodHealth();
  final tried = <String>{};
  int selection = 0, epoch = 0;
  bool pinned = false;
  PlaybackPoint? _previous;
  bool get switching => _previous != null;
  void stage(PlaybackPoint old) {
    _previous ??= old;
    pinned = true;
  }

  void confirm() => _previous = null;
  PlaybackPoint? rollback() {
    final old = _previous;
    if (old != null) pinned = old.pinned;
    _previous = null;
    return old;
  }

  int begin({required bool recovery}) {
    selection++;
    health.reset(manual: !recovery);
    if (!recovery) tried.clear();
    return ++epoch;
  }

  Future<void> _tail = Future.value();
  Future<void> open(int token, Future<void> Function() action) {
    final result = _tail.then((_) async {
      if (token == epoch) await action().timeout(const Duration(seconds: 12));
    });
    _tail = result.catchError((Object _) {});
    return result;
  }

  void invalidate() {
    epoch++;
    selection++;
    confirm();
  }
}
