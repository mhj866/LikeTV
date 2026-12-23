import 'watch_history.dart';
import 'video_item.dart';
import '../services/vod_playback.dart';

class Moment {
  const Moment(this.entry, [this.note = '']);
  final WatchHistoryEntry entry;
  final String note;
  int get startMs => entry.positionMs > 5000 ? entry.positionMs - 5000 : 0;
  String get time {
    final d = Duration(milliseconds: entry.positionMs);
    String pad(int n) => n.toString().padLeft(2, '0');
    return [
      if (d.inHours > 0) pad(d.inHours),
      pad(d.inMinutes % 60),
      pad(d.inSeconds % 60),
    ].join(':');
  }

  String get id =>
      '${entry.key}|${entry.lineIndex}|${entry.episodeIndex}|${entry.positionMs ~/ 1000}';
  Map<String, dynamic> toJson() => {...entry.toJson(), 'note': note};
  factory Moment.fromJson(Map<String, dynamic> json) =>
      Moment(WatchHistoryEntry.fromJson(json), json['note']?.toString() ?? '');
  (int, int)? locate(VideoItem item) {
    if (item.uniqueKey != entry.key) return null;
    final target = VideoEpisode(title: entry.episodeTitle, url: entry.playUrl);
    return locateEpisode(target, item.playLines, entry.lineIndex);
  }
}
