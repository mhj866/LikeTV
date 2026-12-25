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
    this.year = '',
    this.typeName = '',
    this.latestRemarks = '',
    this.hasUpdate = false,
  });

  final String key;
  final String sourceId;
  final String sourceName;
  final String vodId;
  final String title;
  final String posterUrl;
  final String remarks;
  final int addedAtMs;
  final String year;
  final String typeName;
  final String latestRemarks;
  final bool hasUpdate;

  String get displayRemarks =>
      latestRemarks.isNotEmpty ? latestRemarks : remarks;

  FavoriteItem copyWith({
    String? sourceId,
    String? sourceName,
    String? vodId,
    String? posterUrl,
    String? remarks,
    String? year,
    String? typeName,
    String? latestRemarks,
    bool? hasUpdate,
  }) {
    return FavoriteItem(
      key: key,
      sourceId: sourceId ?? this.sourceId,
      sourceName: sourceName ?? this.sourceName,
      vodId: vodId ?? this.vodId,
      title: title,
      posterUrl: posterUrl ?? this.posterUrl,
      remarks: remarks ?? this.remarks,
      addedAtMs: addedAtMs,
      year: year ?? this.year,
      typeName: typeName ?? this.typeName,
      latestRemarks: latestRemarks ?? this.latestRemarks,
      hasUpdate: hasUpdate ?? this.hasUpdate,
    );
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'sourceId': sourceId,
    'sourceName': sourceName,
    'vodId': vodId,
    'title': title,
    'posterUrl': posterUrl,
    'remarks': remarks,
    'addedAtMs': addedAtMs,
    if (year.isNotEmpty) 'year': year,
    if (typeName.isNotEmpty) 'typeName': typeName,
    if (latestRemarks.isNotEmpty) 'latestRemarks': latestRemarks,
    if (hasUpdate) 'hasUpdate': hasUpdate,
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
      year: (json['year'] ?? '').toString(),
      typeName: (json['typeName'] ?? '').toString(),
      latestRemarks: (json['latestRemarks'] ?? '').toString(),
      hasUpdate: json['hasUpdate'] == true,
    );
  }
}

class WorkSkipConfig {
  const WorkSkipConfig({
    this.introSeconds,
    this.outroSeconds,
  });

  final int? introSeconds;
  final int? outroSeconds;

  bool get isEmpty => introSeconds == null && outroSeconds == null;

  WorkSkipConfig copyWith({
    int? introSeconds,
    int? outroSeconds,
    bool clearIntro = false,
    bool clearOutro = false,
  }) {
    return WorkSkipConfig(
      introSeconds: clearIntro ? null : (introSeconds ?? this.introSeconds),
      outroSeconds: clearOutro ? null : (outroSeconds ?? this.outroSeconds),
    );
  }

  Map<String, dynamic> toJson() => {
    if (introSeconds != null) 'introSeconds': introSeconds,
    if (outroSeconds != null) 'outroSeconds': outroSeconds,
  };

  factory WorkSkipConfig.fromJson(Map<String, dynamic> json) {
    return WorkSkipConfig(
      introSeconds: (json['introSeconds'] as num?)?.toInt(),
      outroSeconds: (json['outroSeconds'] as num?)?.toInt(),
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
