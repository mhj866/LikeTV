import '../models/video_item.dart';

String episodeKey(String title) {
  final s = title.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  final n = RegExp(r'^(?:第|ep?|episode)?0*(\d+)(?:集|话|期)?$').firstMatch(s);
  return n == null ? s : 'episode-${n[1]}';
}

int matchingEpisode(
  VideoEpisode current,
  List<VideoEpisode> targets, {
  bool singleton = false,
}) {
  final key = episodeKey(current.title);
  final matches =
      targets.indexed
          .where((p) => key.isNotEmpty && episodeKey(p.$2.title) == key)
          .toList();
  if (matches.length == 1) return matches.first.$1;
  final sameUrl = targets.indexed.where(
    (p) => current.url.isNotEmpty && p.$2.url == current.url,
  );
  final compatible = sameUrl.where(
    (p) =>
        key.isEmpty ||
        episodeKey(p.$2.title).isEmpty ||
        episodeKey(p.$2.title) == key,
  );
  if (compatible.length == 1) return compatible.first.$1;
  final movie = RegExp(r'^(正片|电影|完整版|hd|bd|蓝光|超清|高清|1080p|720p|4k)$');
  if (singleton &&
      targets.length == 1 &&
      movie.hasMatch(key) &&
      movie.hasMatch(episodeKey(targets.first.title))) {
    return 0;
  }
  return -1;
}

(int, int)? locateEpisode(
  VideoEpisode episode,
  List<VideoPlayLine> lines,
  int preferred, {
  bool onlyPreferred = false,
}) {
  for (final i in {
    preferred,
    if (!onlyPreferred) ...List.generate(lines.length, (i) => i),
  }) {
    if (i < 0 || i >= lines.length) continue;
    final idx = matchingEpisode(episode, lines[i].episodes, singleton: true);
    if (idx >= 0) return (i, idx);
  }
  return null;
}

class VodHealth {
  int failures = 0, stable = 0, stuck = 0, stalls = 0, slow = 0;
  Duration last = Duration.zero;
  bool stopped = false;
  void reset({bool manual = true}) {
    if (manual) failures = 0;
    stable = stuck = slow = 0;
    last = Duration.zero;
    stopped = false;
  }

  bool sample({
    required Duration position,
    required bool paused,
    required bool failed,
    required bool starving,
    bool activelyDownloading = false,
    bool seeking = false,
  }) {
    if (stopped) return false;
    if (paused || seeking) {
      last = position;
      if (paused) stable = stuck = slow = 0;
      if (seeking) stuck = 0;
      return false;
    }
    // 若底层仍在以有效速率拉流填充缓冲区（例如刚拖动进度条到大切片），给予更宽容的等待，绝不误杀重开
    if (!failed && activelyDownloading) {
      last = position;
      if (stuck > 0) stuck--;
      return false;
    }
    slow = starving ? slow + 1 : 0;
    if (!failed && position > last) {
      stable++;
      stuck = 0;
      if (stable >= 30) failures = 0;
    } else {
      stable = 0;
      stuck++;
      if (stuck == 2) stalls++;
    }
    last = position;
    if (stuck <
            (failed
                ? 2 + failures * 2
                : position == Duration.zero
                ? 18
                : 10) &&
        !(slow >= 6 && stuck >= 3)) {
      return false;
    }
    if (failures >= 3) {
      stopped = true;
      return false;
    }
    failures++;
    return true;
  }
}
