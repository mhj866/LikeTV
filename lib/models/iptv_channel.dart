import 'dart:convert';

class IptvSubscription {
  const IptvSubscription({
    required this.id,
    required this.name,
    required this.url,
    this.epg = '',
    this.isEnabled = true,
  });

  final String id;
  final String name;
  final String url;
  final String epg;
  final bool isEnabled;

  IptvSubscription copyWith({
    String? id,
    String? name,
    String? url,
    String? epg,
    bool? isEnabled,
  }) {
    return IptvSubscription(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      epg: epg ?? this.epg,
      isEnabled: isEnabled ?? this.isEnabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        if (epg.isNotEmpty) 'epg': epg,
        'isEnabled': isEnabled,
      };

  factory IptvSubscription.fromJson(Map<String, dynamic> json) {
    final url = (json['url'] ?? '').toString().trim();
    final name = (json['name'] ?? '直播订阅').toString().trim();
    final id = (json['id'] ?? 'iptv_${url.hashCode.toRadixString(16)}').toString();
    return IptvSubscription(
      id: id,
      name: name.isEmpty ? '直播订阅' : name,
      url: url,
      epg: (json['epg'] ?? '').toString().trim(),
      isEnabled: json['isEnabled'] is bool ? json['isEnabled'] as bool : true,
    );
  }

  static List<IptvSubscription> parseImportJson(String rawJson) {
    final cleaned = rawJson.replaceFirst('\uFEFF', '').trim();
    final decoded = jsonDecode(cleaned);
    final results = <IptvSubscription>[];

    void tryAdd(dynamic item) {
      if (item is Map<String, dynamic>) {
        final sub = IptvSubscription.fromJson(item);
        if (sub.url.isNotEmpty) {
          results.add(sub);
        }
      }
    }

    if (decoded is List) {
      for (final item in decoded) {
        tryAdd(item);
      }
    } else if (decoded is Map<String, dynamic>) {
      final list = decoded['liveSources'] ?? decoded['sources'] ?? decoded['channels'];
      if (list is List) {
        for (final item in list) {
          tryAdd(item);
        }
      }
    }
    return results;
  }
}

class IptvChannel {
  const IptvChannel({
    required this.name,
    required this.url,
    this.group = '默认分组',
    this.logoUrl = '',
    this.tvgId = '',
    this.subscriptionId = '',
  });

  final String name;
  final String url;
  final String group;
  final String logoUrl;
  final String tvgId;
  final String subscriptionId;
}
