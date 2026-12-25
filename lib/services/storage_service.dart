import 'library_database.dart';
import '../models/moment.dart';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/iptv_channel.dart';
import '../models/video_source.dart';
import '../models/watch_history.dart';
import 'demo_catalog.dart';
import 'live_playback.dart';

class StorageService {
  StorageService._(this._prefs);

  static const _keySeeded = 'libretv_seeded_defaults_v4';
  static const _keySources = 'libretv_video_sources_v1';
  static const _keyIptv = 'libretv_iptv_subscriptions_v1';
  static const _keyHistory = 'libretv_watch_history_v1';
  static const _keyFavorites = 'libretv_favorites_v1';
  static const _keySearchHistory = 'libretv_search_history_v1';
  static const _keyPlaybackSettings = 'libretv_playback_settings_v1';
  static const _keyLocalIptvPrefix = 'libretv_local_iptv_content_';
  static const _keyWorkSkips = 'libretv_work_skips_v1';
  static const _keyRecentLive = 'live_recent_v1';

  final SharedPreferences _prefs;
  LibraryDatabase? _db;
  LibraryDatabase? get database => _db;
  void migrate(String path) {
    if (_db != null) return;
    _db = LibraryDatabase.open(
      path,
      () => {
        'history': {
          for (final e in loadHistory().reversed) e.key: jsonEncode(e.toJson()),
        },
        'favorites': {
          for (final e in loadFavorites().reversed)
            e.key: jsonEncode(e.toJson()),
        },
        'moments': {
          for (final e in loadMoments().reversed) e.id: jsonEncode(e.toJson()),
        },
      },
    );
  }

  void close() {
    _db?.close();
    _db = null;
  }

  Set<String> get starredChannels =>
      (_prefs.getStringList('live_stars_v1') ?? []).toSet();
  Future<bool> saveStarredChannels(Set<String> keys) =>
      _prefs.setStringList('live_stars_v1', keys.toList());

  List<String> get recentChannels =>
      List<String>.unmodifiable(_prefs.getStringList(_keyRecentLive) ?? const []);
  Future<bool> saveRecentChannels(List<String> keys) =>
      _prefs.setStringList(_keyRecentLive, keys.take(16).toList());

  Map<String, WorkSkipConfig> loadWorkSkips() {
    final raw = _prefs.getString(_keyWorkSkips);
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final entry in map.entries)
          if (entry.value is Map<String, dynamic>)
            entry.key: WorkSkipConfig.fromJson(
              entry.value as Map<String, dynamic>,
            ),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> saveWorkSkips(Map<String, WorkSkipConfig> skips) async {
    final cleaned = {
      for (final e in skips.entries)
        if (!e.value.isEmpty) e.key: e.value.toJson(),
    };
    await _prefs.setString(_keyWorkSkips, jsonEncode(cleaned));
  }

  String get liveMode => _prefs.getString('live_mode') ?? 'balanced';
  Future<bool> saveLiveMode(String mode) => _prefs.setString('live_mode', mode);
  int? preferredRoute(String key) => _prefs.getInt('live_route_$key');
  Future<bool> rememberRoute(String key, String url) =>
      _prefs.setInt('live_route_$key', routeId(url));

  static Future<StorageService> create() async {
    final prefs = await SharedPreferences.getInstance();
    final service = StorageService._(prefs);
    await service._seedDefaultsIfFirstLaunch();
    const flag = 'libretv_guangsu_v1';
    if (prefs.getBool(flag) != true) {
      final sources = service.loadSources();
      const added = DemoCatalog.guangsu;
      if (!sources.any(
        (s) =>
            s.id == added.id ||
            s.apiUrl.replaceFirst(RegExp(r'/+$'), '').toLowerCase() ==
                added.apiUrl,
      )) {
        await service.saveSources([...sources, added]);
      }
      await prefs.setBool(flag, true);
    }
    return service;
  }

  Future<void> _seedDefaultsIfFirstLaunch() async {
    if (_prefs.getBool(_keySeeded) == true) return;
    final current =
        loadSources()..removeWhere((s) => DemoCatalog.isDemoSource(s));
    for (final src in DemoCatalog.defaultSources()) {
      final exists = current.any(
        (s) => s.apiUrl.toLowerCase() == src.apiUrl.toLowerCase(),
      );
      if (!exists) {
        current.add(src);
      }
    }
    await saveSources(current);

    final currentIptv =
        loadIptvSubscriptions()..removeWhere(
          (s) =>
              s.id == 'local_cctv_32' ||
              s.url.toLowerCase() == 'http://127.0.0.1:8080/live/cctv.m3u',
        );
    for (final sub in DemoCatalog.defaultIptvSubscriptions().reversed) {
      final exists = currentIptv.any(
        (s) => s.url.toLowerCase() == sub.url.toLowerCase(),
      );
      if (!exists) {
        currentIptv.insert(0, sub);
      }
    }
    await saveIptvSubscriptions(currentIptv);
    await _prefs.setBool(_keySeeded, true);
  }

  List<VideoSource> loadSources() {
    final raw = _prefs.getString(_keySources);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(VideoSource.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveSources(List<VideoSource> sources) async {
    final encoded = jsonEncode(sources.map((e) => e.toJson()).toList());
    await _prefs.setString(_keySources, encoded);
  }

  List<IptvSubscription> loadIptvSubscriptions() {
    final raw = _prefs.getString(_keyIptv);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(IptvSubscription.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveIptvSubscriptions(List<IptvSubscription> subs) async {
    final encoded = jsonEncode(subs.map((e) => e.toJson()).toList());
    await _prefs.setString(_keyIptv, encoded);
  }

  Future<void> saveLocalIptvContent(String id, String content) async {
    await _prefs.setString('$_keyLocalIptvPrefix$id', content);
  }

  String? loadLocalIptvContent(String id) {
    return _prefs.getString('$_keyLocalIptvPrefix$id');
  }

  Future<void> deleteLocalIptvContent(String id) async {
    await _prefs.remove('$_keyLocalIptvPrefix$id');
  }

  List<Moment> loadMoments() {
    if (_db != null) {
      return _db!.rows('moments').map(Moment.fromJson).toList()
        ..sort((a, b) => b.entry.updatedAtMs.compareTo(a.entry.updatedAtMs));
    }
    final result = <Moment>[];
    for (final row in _prefs.getStringList('moments_v1') ?? <String>[]) {
      try {
        result.add(Moment.fromJson(jsonDecode(row) as Map<String, dynamic>));
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return result;
  }

  Future<bool> saveMoments(
    List<Moment> moments, {
    Moment? changed,
    bool remove = false,
  }) async {
    if (_db != null) {
      if (changed == null) {
        _db!.sync('moments', {
          for (final e in moments) e.id: jsonEncode(e.toJson()),
        });
      } else {
        _db!.edit(
          'moments',
          changed.id,
          remove ? null : jsonEncode(changed.toJson()),
        );
      }
      return true;
    }
    return _prefs.setStringList(
      'moments_v1',
      moments.map((m) => jsonEncode(m.toJson())).toList(),
    );
  }

  List<WatchHistoryEntry> loadHistory() {
    if (_db != null) {
      return _db!.rows('history').map(WatchHistoryEntry.fromJson).toList()
        ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    }
    final raw = _prefs.getString(_keyHistory);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(WatchHistoryEntry.fromJson)
          .toList()
        ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    } catch (_) {
      return [];
    }
  }

  Future<void> saveProgress(
    List<WatchHistoryEntry> entries,
    Iterable<String> obsolete,
  ) async {
    if (_db == null) return saveHistory(entries);
    final e = entries.first;
    _db!.progress(e.key, jsonEncode(e.toJson()), obsolete);
  }

  Future<void> saveHistory(List<WatchHistoryEntry> entries) async {
    final trimmed = entries.take(100).toList();
    if (_db != null) {
      _db!.sync('history', {
        for (final e in trimmed) e.key: jsonEncode(e.toJson()),
      });
      return;
    }
    final encoded = jsonEncode(trimmed.map((e) => e.toJson()).toList());
    await _prefs.setString(_keyHistory, encoded);
  }

  List<FavoriteItem> loadFavorites() {
    if (_db != null) {
      return _db!.rows('favorites').map(FavoriteItem.fromJson).toList()
        ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    }
    final raw = _prefs.getString(_keyFavorites);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(FavoriteItem.fromJson)
          .toList()
        ..sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
    } catch (_) {
      return [];
    }
  }

  Future<void> saveFavorites(List<FavoriteItem> items) async {
    if (_db != null) {
      _db!.sync('favorites', {
        for (final e in items) e.key: jsonEncode(e.toJson()),
      });
      return;
    }
    final encoded = jsonEncode(items.map((e) => e.toJson()).toList());
    await _prefs.setString(_keyFavorites, encoded);
  }

  List<String> loadSearchHistory() {
    return _prefs.getStringList(_keySearchHistory) ?? [];
  }

  Future<void> saveSearchHistory(List<String> keywords) async {
    await _prefs.setStringList(_keySearchHistory, keywords.take(20).toList());
  }

  PlaybackSettings loadPlaybackSettings() {
    final raw = _prefs.getString(_keyPlaybackSettings);
    if (raw == null || raw.isEmpty) return const PlaybackSettings();
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return PlaybackSettings.fromJson(map);
    } catch (_) {
      return const PlaybackSettings();
    }
  }

  Future<void> savePlaybackSettings(PlaybackSettings settings) async {
    await _prefs.setString(_keyPlaybackSettings, jsonEncode(settings.toJson()));
  }

  String exportSourcesJson(List<VideoSource> sources) {
    return const JsonEncoder.withIndent(
      '  ',
    ).convert(sources.map((e) => e.toJson()).toList());
  }

  Map<String, String> exportAllLocalIptvContents(List<IptvSubscription> subs) {
    final out = <String, String>{};
    for (final s in subs) {
      if (s.url.toLowerCase().startsWith('local://')) {
        final id = s.url.substring('local://'.length);
        final content = loadLocalIptvContent(id);
        if (content != null && content.isNotEmpty) {
          out[id] = content;
        }
      }
    }
    return out;
  }
}
