import '../models/moment.dart';
import 'package:flutter/foundation.dart';

import '../models/iptv_channel.dart';
import '../models/video_item.dart';
import '../models/video_source.dart';
import '../models/watch_history.dart';
import 'cms_service.dart';
import 'm3u8_ad_filter_service.dart';
import 'm3u_service.dart';
import 'storage_service.dart';
import 'stream_probe_service.dart';

class AppController extends ChangeNotifier {
  AppController({
    required this.storage,
    required this.cms,
    required this.m3u,
    required this.adFilter,
    StreamProbeService? probe,
  }) : probe = probe ?? StreamProbeService() {
    _sources = storage.loadSources();
    _iptvSubscriptions = storage.loadIptvSubscriptions();
    // Older installs kept one entry per source. Storage returns newest first.
    for (final entry in storage.loadHistory()) {
      if (!_history.any((e) => _sameWork(e, entry))) _history.add(entry);
    }
    _favorites = storage.loadFavorites();
    _searchHistory = storage.loadSearchHistory();
    _settings = storage.loadPlaybackSettings();
  }

  late List<Moment> _moments = storage.loadMoments();
  List<Moment> get moments => List.unmodifiable(_moments);
  Future<void> _pending = Future.value();
  Future<bool> updateMoment(Moment moment, {bool remove = false}) {
    final task = _pending
        .then((_) async {
          final next = [..._moments];
          final idx = next.indexWhere((m) => m.id == moment.id);
          if (remove) {
            next.removeWhere((m) => m.id == moment.id);
          } else if (idx < 0) {
            next.insert(0, moment);
          } else {
            next[idx] = moment;
          }
          if (!await storage.saveMoments(
            next,
            changed: moment,
            remove: remove,
          )) {
            return false;
          }
          _moments = next;
          notifyListeners();
          return true;
        })
        .catchError((Object _) => false);
    _pending = task.then((_) {});
    return task;
  }

  final StorageService storage;
  final CmsService cms;
  final M3uService m3u;
  final M3u8AdFilterService adFilter;
  final StreamProbeService probe;

  List<VideoSource> _sources = [];
  List<IptvSubscription> _iptvSubscriptions = [];
  List<WatchHistoryEntry> _history = [];
  List<FavoriteItem> _favorites = [];
  List<String> _searchHistory = [];
  PlaybackSettings _settings = const PlaybackSettings();

  List<VideoSource> get sources => List.unmodifiable(_sources);
  List<VideoSource> get enabledSources =>
      _sources.where((s) => s.isEnabled).toList(growable: false);
  List<IptvSubscription> get iptvSubscriptions =>
      List.unmodifiable(_iptvSubscriptions);
  List<WatchHistoryEntry> get history => List.unmodifiable(_history);
  List<FavoriteItem> get favorites => List.unmodifiable(_favorites);
  List<String> get searchHistory => List.unmodifiable(_searchHistory);
  PlaybackSettings get settings => _settings;

  VideoSource? findSourceById(String id) {
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  Future<void> addOrUpdateSource(VideoSource source) async {
    final idx = _sources.indexWhere((s) => s.id == source.id);
    if (idx >= 0) {
      _sources[idx] = source;
    } else {
      _sources.add(source);
    }
    await storage.saveSources(_sources);
    notifyListeners();
  }

  Future<int> importSourcesJson(String rawJson) async {
    final parsed = VideoSource.parseImportJson(rawJson);
    var added = 0;
    for (final item in parsed) {
      final exists = _sources.any(
        (s) => s.apiUrl.toLowerCase() == item.apiUrl.toLowerCase(),
      );
      if (!exists) {
        _sources.add(item);
        added++;
      }
    }
    if (added > 0) {
      await storage.saveSources(_sources);
      notifyListeners();
    }
    return added;
  }

  Future<void> toggleSource(String id, bool enabled) async {
    final idx = _sources.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith(isEnabled: enabled);
    await storage.saveSources(_sources);
    notifyListeners();
  }

  Future<void> deleteSource(String id) async {
    _sources.removeWhere((s) => s.id == id);
    await storage.saveSources(_sources);
    notifyListeners();
  }

  Future<void> addOrUpdateIptv(IptvSubscription sub) async {
    final idx = _iptvSubscriptions.indexWhere((s) => s.id == sub.id);
    if (idx >= 0) {
      _iptvSubscriptions[idx] = sub;
    } else {
      _iptvSubscriptions.add(sub);
    }
    await storage.saveIptvSubscriptions(_iptvSubscriptions);
    notifyListeners();
  }

  Future<int> importIptvJson(String rawJson) async {
    final parsed = IptvSubscription.parseImportJson(rawJson);
    var added = 0;
    for (final item in parsed) {
      final exists = _iptvSubscriptions.any(
        (s) => s.url.toLowerCase() == item.url.toLowerCase(),
      );
      if (!exists) {
        _iptvSubscriptions.insert(0, item);
        added++;
      }
    }
    if (added > 0) {
      await storage.saveIptvSubscriptions(_iptvSubscriptions);
      notifyListeners();
    }
    return added;
  }

  Future<void> addLocalIptvContent({
    required String name,
    required String content,
  }) async {
    final id = 'iptv_file_${DateTime.now().millisecondsSinceEpoch}';
    await storage.saveLocalIptvContent(id, content);
    await addOrUpdateIptv(
      IptvSubscription(
        id: id,
        name: name.isEmpty ? '本地直播列表' : name,
        url: 'local://$id',
      ),
    );
  }

  Future<void> deleteIptv(String id) async {
    _iptvSubscriptions.removeWhere((s) => s.id == id);
    await storage.deleteLocalIptvContent(id);
    await storage.saveIptvSubscriptions(_iptvSubscriptions);
    notifyListeners();
  }

  Future<void> addSearchKeyword(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;
    _searchHistory.remove(trimmed);
    _searchHistory.insert(0, trimmed);
    if (_searchHistory.length > 20) {
      _searchHistory = _searchHistory.take(20).toList();
    }
    await storage.saveSearchHistory(_searchHistory);
    notifyListeners();
  }

  Future<void> clearSearchHistory() async {
    _searchHistory = [];
    await storage.saveSearchHistory(_searchHistory);
    notifyListeners();
  }

  bool isFavorite(String uniqueKey) {
    return _favorites.any((f) => f.key == uniqueKey);
  }

  Future<void> toggleFavorite(VideoItem item) async {
    final idx = _favorites.indexWhere((f) => f.key == item.uniqueKey);
    if (idx >= 0) {
      _favorites.removeAt(idx);
    } else {
      _favorites.insert(
        0,
        FavoriteItem(
          key: item.uniqueKey,
          sourceId: item.sourceId,
          sourceName: item.sourceName,
          vodId: item.vodId,
          title: item.title,
          posterUrl: item.posterUrl,
          remarks: item.remarks,
          addedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    await storage.saveFavorites(_favorites);
    notifyListeners();
  }

  static bool _sameWork(WatchHistoryEntry a, WatchHistoryEntry b) {
    if (a.key == b.key) return true;
    final name = CmsService.normalizeTitle(a.title);
    if (name.isEmpty || name != CmsService.normalizeTitle(b.title)) {
      return false;
    }
    if (a.year.isEmpty && a.typeName.isEmpty ||
        b.year.isEmpty && b.typeName.isEmpty) {
      // Legacy records lack year and category. Separate numbered series from movies.
      bool numbered(WatchHistoryEntry e) => RegExp(
        r'^(?:第|ep?)?\s*\d+\s*(?:集|话|期)?$',
        caseSensitive: false,
      ).hasMatch(e.episodeTitle.trim());
      return numbered(a) == numbered(b);
    }
    return CmsService.workKey(a.title, a.year, a.typeName) ==
        CmsService.workKey(b.title, b.year, b.typeName);
  }

  WatchHistoryEntry? historyFor(VideoItem item) {
    final exact = findHistory(item.uniqueKey);
    if (exact != null) return exact;
    final key = CmsService.workKey(item.title, item.year, item.typeName);
    for (final entry in _history) {
      if (CmsService.workKey(entry.title, entry.year, entry.typeName) == key) {
        return entry;
      }
    }
    return null;
  }

  WatchHistoryEntry? findHistory(String uniqueKey) {
    for (final entry in _history) {
      if (entry.key == uniqueKey) return entry;
    }
    return null;
  }

  Future<void> saveWatchProgress(
    WatchHistoryEntry entry, {
    bool notify = true,
  }) async {
    if (_history.any(
      (e) => e.updatedAtMs > entry.updatedAtMs && _sameWork(e, entry),
    )) {
      return;
    }
    final previous = _history.map((e) => e.key).toSet();
    _history.removeWhere((e) => _sameWork(e, entry));
    _history.insert(0, entry);
    if (_history.length > 100) _history.removeRange(100, _history.length);
    previous.removeAll(_history.map((e) => e.key));
    await storage.saveProgress(_history, previous);
    if (notify) {
      notifyListeners();
    }
  }

  Future<void> removeHistory(String key) async {
    _history.removeWhere((e) => e.key == key);
    await storage.saveHistory(_history);
    notifyListeners();
  }

  Future<void> clearHistory() async {
    _history = [];
    await storage.saveHistory(_history);
    notifyListeners();
  }

  Future<void> updateSettings(PlaybackSettings next) async {
    _settings = next;
    await storage.savePlaybackSettings(next);
    notifyListeners();
  }

  @override
  void dispose() {
    cms.dispose();
    m3u.dispose();
    adFilter.dispose();
    probe.dispose();
    super.dispose();
  }
}
