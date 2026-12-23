class VideoEpisode {
  const VideoEpisode({
    required this.title,
    required this.url,
  });

  final String title;
  final String url;

  bool get isDirectPlayable {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') ||
        lower.contains('.mp4') ||
        lower.contains('.flv') ||
        lower.contains('.mkv') ||
        lower.contains('.ts');
  }
}

class VideoPlayLine {
  const VideoPlayLine({
    required this.name,
    required this.episodes,
  });

  final String name;
  final List<VideoEpisode> episodes;
}

class VideoItem {
  const VideoItem({
    required this.vodId,
    required this.sourceId,
    required this.sourceName,
    required this.title,
    this.posterUrl = '',
    this.remarks = '',
    this.typeName = '',
    this.year = '',
    this.area = '',
    this.actor = '',
    this.director = '',
    this.description = '',
    this.updatedAt = '',
    this.playLines = const [],
  });

  final String vodId;
  final String sourceId;
  final String sourceName;
  final String title;
  final String posterUrl;
  final String remarks;
  final String typeName;
  final String year;
  final String area;
  final String actor;
  final String director;
  final String description;
  final String updatedAt;
  final List<VideoPlayLine> playLines;

  String get uniqueKey => '$sourceId::$vodId';

  bool get hasPlayableLines => playLines.any((line) => line.episodes.isNotEmpty);

  VideoItem copyWith({
    String? posterUrl,
    String? remarks,
    String? typeName,
    String? year,
    String? area,
    String? actor,
    String? director,
    String? description,
    String? updatedAt,
    List<VideoPlayLine>? playLines,
  }) {
    return VideoItem(
      vodId: vodId,
      sourceId: sourceId,
      sourceName: sourceName,
      title: title,
      posterUrl: posterUrl ?? this.posterUrl,
      remarks: remarks ?? this.remarks,
      typeName: typeName ?? this.typeName,
      year: year ?? this.year,
      area: area ?? this.area,
      actor: actor ?? this.actor,
      director: director ?? this.director,
      description: description ?? this.description,
      updatedAt: updatedAt ?? this.updatedAt,
      playLines: playLines ?? this.playLines,
    );
  }
}

class AggregatedVideo {
  const AggregatedVideo({
    required this.normalizedTitle,
    required this.variants,
  });

  final String normalizedTitle;
  final List<VideoItem> variants;

  VideoItem get primary => variants.first;
  int get sourceCount => variants.length;
}
