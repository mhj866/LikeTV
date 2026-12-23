import 'dart:convert';

class VideoSource {
  const VideoSource({
    required this.id,
    required this.name,
    required this.apiUrl,
    this.detailUrl,
    this.isEnabled = true,
    this.headers = const {},
  });

  final String id;
  final String name;
  final String apiUrl;
  final String? detailUrl;
  final bool isEnabled;
  final Map<String, String> headers;

  VideoSource copyWith({
    String? id,
    String? name,
    String? apiUrl,
    String? detailUrl,
    bool? isEnabled,
    Map<String, String>? headers,
  }) {
    return VideoSource(
      id: id ?? this.id,
      name: name ?? this.name,
      apiUrl: apiUrl ?? this.apiUrl,
      detailUrl: detailUrl ?? this.detailUrl,
      isEnabled: isEnabled ?? this.isEnabled,
      headers: headers ?? this.headers,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'apiUrl': apiUrl,
        if (detailUrl != null && detailUrl!.isNotEmpty) 'detailUrl': detailUrl,
        'isEnabled': isEnabled,
        if (headers.isNotEmpty) 'headers': headers,
      };

  factory VideoSource.fromJson(Map<String, dynamic> json) {
    final rawApi = (json['apiUrl'] ?? json['api'] ?? json['url'] ?? '').toString().trim();
    final rawName = (json['name'] ?? json['title'] ?? '未命名源').toString().trim();
    final rawId = (json['id'] ?? json['key'] ?? rawApi.hashCode.toRadixString(16)).toString();
    final rawDetail = (json['detailUrl'] ?? json['detail'] ?? '').toString().trim();
    final rawHeaders = json['headers'];
    final parsedHeaders = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        parsedHeaders[entry.key.toString()] = entry.value.toString();
      }
    }
    return VideoSource(
      id: rawId,
      name: rawName.isEmpty ? '未命名源' : rawName,
      apiUrl: rawApi,
      detailUrl: rawDetail.isEmpty ? null : rawDetail,
      isEnabled: json['isEnabled'] is bool ? json['isEnabled'] as bool : true,
      headers: parsedHeaders,
    );
  }

  static List<VideoSource> parseImportJson(String rawJson) {
    final cleaned = rawJson.replaceFirst('\uFEFF', '').trim();
    final decoded = jsonDecode(cleaned);
    final results = <VideoSource>[];

    void tryAdd(dynamic item, {String? fallbackKey}) {
      if (item is Map<String, dynamic>) {
        final merged = Map<String, dynamic>.from(item);
        if (fallbackKey != null && !merged.containsKey('id') && !merged.containsKey('key')) {
          merged['id'] = fallbackKey;
        }
        final source = VideoSource.fromJson(merged);
        if (source.apiUrl.startsWith('http://') || source.apiUrl.startsWith('https://')) {
          results.add(source);
        }
      }
    }

    if (decoded is List) {
      for (final item in decoded) {
        tryAdd(item);
      }
    } else if (decoded is Map<String, dynamic>) {
      if (decoded['sites'] is List) {
        for (final item in decoded['sites'] as List) {
          tryAdd(item);
        }
      } else if (decoded['sources'] is List) {
        for (final item in decoded['sources'] as List) {
          tryAdd(item);
        }
      } else if (decoded['api_site'] is Map) {
        final map = decoded['api_site'] as Map;
        for (final entry in map.entries) {
          tryAdd(entry.value, fallbackKey: entry.key.toString());
        }
      } else {
        for (final entry in decoded.entries) {
          if (entry.value is Map) {
            tryAdd(entry.value, fallbackKey: entry.key);
          }
        }
      }
    }
    return results;
  }
}
