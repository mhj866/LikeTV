class WatchHistoryEntry {
  const WatchHistoryEntry({
    required this.key,
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.title,
    this.year = '',
    this.typeName = '',
    required this.posterUrl,
    required this.lineIndex,
    required this.episodeIndex,
    required this.episodeTitle,
    required this.playUrl,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAtMs,
  });

  final String key;
  final String sourceId;
  final String sourceName;
  final String vodId;
  final String title;
  final String year, typeName;
  final String posterUrl;
  final int lineIndex;
  final int episodeIndex;
  final String episodeTitle;
  final String playUrl;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;

  double get progress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'sourceId': sourceId,
    'sourceName': sourceName,
    'vodId': vodId,
    'title': title,
    'year': year,
    'typeName': typeName,
    'posterUrl': posterUrl,
    'lineIndex': lineIndex,
    'episodeIndex': episodeIndex,
    'episodeTitle': episodeTitle,
    'playUrl': playUrl,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'updatedAtMs': updatedAtMs,
  };

  factory WatchHistoryEntry.fromJson(Map<String, dynamic> json) {
    return WatchHistoryEntry(
      key: (json['key'] ?? '').toString(),
      sourceId: (json['sourceId'] ?? '').toString(),
      sourceName: (json['sourceName'] ?? '').toString(),
      vodId: (json['vodId'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      typeName: (json['typeName'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      lineIndex: (json['lineIndex'] as num?)?.toInt() ?? 0,
      episodeIndex: (json['episodeIndex'] as num?)?.toInt() ?? 0,
      episodeTitle: (json['episodeTitle'] ?? '').toString(),
      playUrl: (json['playUrl'] ?? '').toString(),
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class FavoriteItem {
  const FavoriteItem({
    required this.key,
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.title,
    required this.posterUrl,
    required this.remarks,
    required this.addedAtMs,
  });

  final String key;
  final String sourceId;
  final String sourceName;
  final String vodId;
  final String title;
  final String posterUrl;
  final String remarks;
  final int addedAtMs;

  Map<String, dynamic> toJson() => {
    'key': key,
    'sourceId': sourceId,
    'sourceName': sourceName,
    'vodId': vodId,
    'title': title,
    'posterUrl': posterUrl,
    'remarks': remarks,
    'addedAtMs': addedAtMs,
  };

  factory FavoriteItem.fromJson(Map<String, dynamic> json) {
    return FavoriteItem(
      key: (json['key'] ?? '').toString(),
      sourceId: (json['sourceId'] ?? '').toString(),
      sourceName: (json['sourceName'] ?? '').toString(),
      vodId: (json['vodId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      remarks: (json['remarks'] ?? '').toString(),
      addedAtMs: (json['addedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class PlaybackSettings {
  const PlaybackSettings({
    this.adFilterEnabled = true,
    this.autoPlayNext = true,
    this.skipIntroSeconds = 0,
    this.skipOutroSeconds = 0,
    this.defaultSpeed = 1.0,
  });

  final bool adFilterEnabled;
  final bool autoPlayNext;
  final int skipIntroSeconds;
  final int skipOutroSeconds;
  final double defaultSpeed;

  PlaybackSettings copyWith({
    bool? adFilterEnabled,
    bool? autoPlayNext,
    int? skipIntroSeconds,
    int? skipOutroSeconds,
    double? defaultSpeed,
  }) {
    return PlaybackSettings(
      adFilterEnabled: adFilterEnabled ?? this.adFilterEnabled,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      skipIntroSeconds: skipIntroSeconds ?? this.skipIntroSeconds,
      skipOutroSeconds: skipOutroSeconds ?? this.skipOutroSeconds,
      defaultSpeed: defaultSpeed ?? this.defaultSpeed,
    );
  }

  Map<String, dynamic> toJson() => {
    'adFilterEnabled': adFilterEnabled,
    'autoPlayNext': autoPlayNext,
    'skipIntroSeconds': skipIntroSeconds,
    'skipOutroSeconds': skipOutroSeconds,
    'defaultSpeed': defaultSpeed,
  };

  factory PlaybackSettings.fromJson(Map<String, dynamic> json) {
    return PlaybackSettings(
      adFilterEnabled:
          json['adFilterEnabled'] is bool
              ? json['adFilterEnabled'] as bool
              : true,
      autoPlayNext:
          json['autoPlayNext'] is bool ? json['autoPlayNext'] as bool : true,
      skipIntroSeconds: (json['skipIntroSeconds'] as num?)?.toInt() ?? 0,
      skipOutroSeconds: (json['skipOutroSeconds'] as num?)?.toInt() ?? 0,
      defaultSpeed: (json['defaultSpeed'] as num?)?.toDouble() ?? 1.0,
    );
  }
}
