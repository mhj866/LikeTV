import '../models/iptv_channel.dart';

enum LiveMode {
  fast('低延迟', 1, 3, 20),
  balanced('均衡', 2, 7, 45),
  smooth('流畅优先', 4, 12, 60);

  const LiveMode(this.label, this.start, this.resume, this.ahead);
  final String label;
  final int start, resume, ahead;
}

String channelKey(String name) {
  final normalized = name
      .toUpperCase()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll('＋', '+')
      .replaceFirst(RegExp(r'\((?:\d{3,4}P|HD|SD)\)$'), '')
      .replaceFirst(
        RegExp(r'(1080P|720P|2160P|高清|标清|高码率|超高清|HD|FHD|4K)+$'),
        '',
      );
  final cctv = RegExp(
    r'^CCTV-?(\d{1,2})(\+|PLUS)?(?:综合|财经|综艺|中文国际|体育赛事|体育|电影|国防军事|电视剧|纪录|科教|戏曲|社会与法|新闻|少儿|音乐|奥林匹克|农业农村|赛事)?$',
  ).firstMatch(normalized);
  if (cctv != null) {
    return 'CCTV${cctv[1]}${cctv[2] != null || normalized.endsWith("体育赛事") ? "+" : ""}';
  }
  return normalized;
}

bool sameChannel(IptvChannel a, IptvChannel b) {
  if (a.tvgId.isNotEmpty &&
      b.tvgId.isNotEmpty &&
      a.tvgId != '0' &&
      b.tvgId != '0' &&
      a.tvgId.split('@').first != b.tvgId.split('@').first) {
    return false;
  }
  final key = channelKey(a.name);
  return key.isNotEmpty && key != '未命名频道' && key == channelKey(b.name);
}

enum Recovery { wait, retry, stop }

/// Called once per foreground second. Only advancing media time earns stability.
class LiveHealth {
  int attempts = 0, stalls = 0, stable = 0, idle = 0, recent = 0;
  bool started = false;
  Duration last = Duration.zero;
  void opened({bool manual = false}) {
    if (manual) attempts = 0;
    last = Duration.zero;
    idle = stable = recent = 0;
    started = false;
  }

  Recovery tick({
    required Duration position,
    required bool paused,
    required bool ended,
    required int target,
    required bool canSwitch,
  }) {
    if (paused) {
      last = position;
      idle = stable = recent = 0;
      return Recovery.wait;
    }
    if (!ended && position > last) {
      started = true;
      idle = 0;
      stable++;
      if (stable >= 30) attempts = recent = 0;
      last = position;
      return Recovery.wait;
    }
    last = position;
    stable = 0;
    idle++;
    if (started && idle == 2) {
      stalls++;
      recent++;
    }
    final limit =
        ended
            ? 2
            : !started
            ? canSwitch
                ? 5
                : 6
            : recent >= 2 && canSwitch
            ? 4
            : target + 8;
    if (idle < limit) return Recovery.wait;
    if (attempts >= 3) return Recovery.stop;
    attempts++;
    return Recovery.retry;
  }
}

int routeId(String url) =>
    url.codeUnits.fold<int>(17, (hash, c) => (hash * 31 + c) & 0x7fffffff);

String liveChannelIdentity(IptvChannel c) {
  final id = c.tvgId.trim();
  return '${channelKey(c.name)}|${id == "0" ? "" : id.split("@").first}';
}

String cleanLiveChannelName(String rawName) {
  final trimmed = rawName.replaceFirst(RegExp(r'\s+\d{3,4}P.*$'), '').trim();
  return trimmed.isEmpty ? rawName : trimmed;
}

class MergedLiveChannel {
  const MergedLiveChannel({
    required this.identity,
    required this.displayName,
    required this.primary,
    required this.routes,
  });

  final String identity;
  final String displayName;
  final IptvChannel primary;
  final List<String> routes;

  String get group => primary.group;
  String get logoUrl => primary.logoUrl;
  int get routeCount => routes.length;
}

List<MergedLiveChannel> mergeLiveChannels(List<IptvChannel> rawChannels) {
  final groups = <MergedLiveChannel>[];
  for (final ch in rawChannels) {
    final existingIdx = groups.indexWhere((g) => sameChannel(g.primary, ch));
    if (existingIdx < 0) {
      groups.add(
        MergedLiveChannel(
          identity: liveChannelIdentity(ch),
          displayName: cleanLiveChannelName(ch.name),
          primary: ch,
          routes: [ch.url],
        ),
      );
    } else {
      final prev = groups[existingIdx];
      final nextRoutes =
          prev.routes.contains(ch.url) ? prev.routes : [...prev.routes, ch.url];
      final betterPrimary =
          prev.primary.logoUrl.isEmpty && ch.logoUrl.isNotEmpty
              ? IptvChannel(
                name: prev.primary.name,
                url: prev.primary.url,
                group: prev.primary.group,
                logoUrl: ch.logoUrl,
                tvgId:
                    prev.primary.tvgId.isNotEmpty
                        ? prev.primary.tvgId
                        : ch.tvgId,
                subscriptionId: prev.primary.subscriptionId,
              )
              : prev.primary;
      groups[existingIdx] = MergedLiveChannel(
        identity: prev.identity,
        displayName: prev.displayName,
        primary: betterPrimary,
        routes: nextRoutes,
      );
    }
  }
  return groups;
}
