import 'dart:convert';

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

class BackupRestoreSummary {
  const BackupRestoreSummary({
    required this.sourcesAdded,
    required this.iptvAdded,
    required this.favoritesAdded,
    required this.historyAdded,
    required this.momentsAdded,
  });

  final int sourcesAdded;
  final int iptvAdded;
  final int favoritesAdded;
  final int historyAdded;
  final int momentsAdded;

  int get totalItems =>
      sourcesAdded + iptvAdded + favoritesAdded + historyAdded + momentsAdded;
}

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
    _workSkips = storage.loadWorkSkips();
    _recentChannels = List<String>.from(storage.recentChannels);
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
  Map<String, WorkSkipConfig> _workSkips = {};
  List<String> _recentChannels = [];
  bool _isCheckingUpdates = false;

  List<VideoSource> get sources => List.unmodifiable(_sources);
  List<VideoSource> get enabledSources =>
      _sources.where((s) => s.isEnabled).toList(growable: false);
  List<IptvSubscription> get iptvSubscriptions =>
      List.unmodifiable(_iptvSubscriptions);
  List<WatchHistoryEntry> get history => List.unmodifiable(_history);
  List<FavoriteItem> get favorites => List.unmodifiable(_favorites);
  List<String> get searchHistory => List.unmodifiable(_searchHistory);
  PlaybackSettings get settings => _settings;
  List<String> get recentChannels => List.unmodifiable(_recentChannels);
  bool get isCheckingUpdates => _isCheckingUpdates;
  int get updatedFavoritesCount => _favorites.where((f) => f.hasUpdate).length;

  int get totalWatchedMinutes {
    var totalMs = 0;
    for (final h in _history) {
      if (h.positionMs > 0) totalMs += h.positionMs;
    }
    return (totalMs / 60000).round();
  }

  VideoSource? findSourceById(String id) {
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  VideoSource? findEnabledSourceById(String id) {
    for (final source in _sources) {
      if (source.id == id && source.isEnabled) return source;
    }
    return null;
  }

  Future<void> reorderSources(List<VideoSource> ordered) async {
    _sources = List<VideoSource>.from(ordered);
    await storage.saveSources(_sources);
    notifyListeners();
  }

  Future<int> disableSources(Iterable<String> ids) async {
    final target = ids.toSet();
    var count = 0;
    for (var i = 0; i < _sources.length; i++) {
      if (target.contains(_sources[i].id) && _sources[i].isEnabled) {
        _sources[i] = _sources[i].copyWith(isEnabled: false);
        count++;
      }
    }
    if (count > 0) {
      await storage.saveSources(_sources);
      notifyListeners();
    }
    return count;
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

  Future<void> toggleIptv(String id, bool enabled) async {
    final idx = _iptvSubscriptions.indexWhere((s) => s.id == id);
    if (idx < 0) return;
    _iptvSubscriptions[idx] = _iptvSubscriptions[idx].copyWith(
      isEnabled: enabled,
    );
    await storage.saveIptvSubscriptions(_iptvSubscriptions);
    notifyListeners();
  }

  Future<void> recordRecentChannel(String channelKey) async {
    final trimmed = channelKey.trim();
    if (trimmed.isEmpty) return;
    _recentChannels.remove(trimmed);
    _recentChannels.insert(0, trimmed);
    if (_recentChannels.length > 16) {
      _recentChannels = _recentChannels.take(16).toList();
    }
    await storage.saveRecentChannels(_recentChannels);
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

  FavoriteItem? favoriteFor(VideoItem item) {
    for (final f in _favorites) {
      if (f.key == item.uniqueKey) return f;
    }
    final norm = CmsService.normalizeTitle(item.title);
    if (norm.isEmpty) return null;
    for (final f in _favorites) {
      if (CmsService.normalizeTitle(f.title) != norm) continue;
      if (f.year.isEmpty ||
          item.year.isEmpty ||
          CmsService.workKey(f.title, f.year, f.typeName) ==
              CmsService.workKey(item.title, item.year, item.typeName)) {
        return f;
      }
    }
    return null;
  }

  bool isWorkFavorite(VideoItem item) => favoriteFor(item) != null;

  Future<void> toggleFavorite(VideoItem item) async {
    var idx = _favorites.indexWhere((f) => f.key == item.uniqueKey);
    if (idx < 0) {
      final matched = favoriteFor(item);
      if (matched != null) {
        idx = _favorites.indexWhere((f) => f.key == matched.key);
      }
    }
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
          year: item.year,
          typeName: item.typeName,
          latestRemarks: item.remarks,
          addedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    await storage.saveFavorites(_favorites);
    notifyListeners();
  }

  Future<void> markFavoriteSeen(VideoItem item) async {
    final matched = favoriteFor(item);
    if (matched == null) return;
    final idx = _favorites.indexWhere((f) => f.key == matched.key);
    if (idx < 0) return;
    final freshRemarks =
        item.remarks.trim().isNotEmpty
            ? item.remarks.trim()
            : matched.displayRemarks;
    final next = matched.copyWith(
      hasUpdate: false,
      remarks: freshRemarks,
      latestRemarks: freshRemarks,
      posterUrl:
          matched.posterUrl.isEmpty && item.posterUrl.isNotEmpty
              ? item.posterUrl
              : null,
      year: matched.year.isEmpty && item.year.isNotEmpty ? item.year : null,
      typeName:
          matched.typeName.isEmpty && item.typeName.isNotEmpty
              ? item.typeName
              : null,
    );
    if (matched.hasUpdate ||
        matched.remarks != next.remarks ||
        matched.posterUrl != next.posterUrl) {
      _favorites[idx] = next;
      await storage.saveFavorites(_favorites);
      notifyListeners();
    }
  }

  static int? _extractEpisodeCount(String remarks) {
    final m = RegExp(
      r'(?:更新至|更至|至|第|全|共)\s*(\d+)\s*(?:集|话|期|回)?',
      caseSensitive: false,
    ).firstMatch(remarks);
    if (m != null) return int.tryParse(m.group(1)!);
    final ep = RegExp(
      r'(?:ep|e)\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(remarks);
    if (ep != null) return int.tryParse(ep.group(1)!);
    return null;
  }

  static bool hasRemarkAdvanced(String previous, String latest) {
    final oldText = previous.trim();
    final newText = latest.trim();
    if (newText.isEmpty || oldText == newText) return false;
    final oldNum = _extractEpisodeCount(oldText);
    final newNum = _extractEpisodeCount(newText);
    if (oldNum != null && newNum != null) {
      if (newNum > oldNum) return true;
      if (newNum < oldNum) return false;
    }
    final oldOngoing = RegExp('更新|连载|至|第').hasMatch(oldText);
    final newCompleted = RegExp('完结|全集|全\\d+').hasMatch(newText);
    if (oldOngoing && newCompleted) return true;
    if (oldText.isEmpty) return newNum != null;
    return oldNum == null && newNum != null;
  }

  Future<int> checkFavoritesUpdates() async {
    if (_isCheckingUpdates || _favorites.isEmpty || enabledSources.isEmpty) {
      return 0;
    }
    _isCheckingUpdates = true;
    notifyListeners();
    var newlyUpdated = 0;
    var dirty = false;
    try {
      const batchSize = 4;
      final snapshot = List<FavoriteItem>.from(_favorites);
      for (var start = 0; start < snapshot.length; start += batchSize) {
        final end = (start + batchSize).clamp(0, snapshot.length);
        await Future.wait(
          snapshot.sublist(start, end).map((fav) async {
            VideoItem? fresh;
            final origin = findEnabledSourceById(fav.sourceId);
            if (origin != null) {
              try {
                fresh = await cms
                    .fetchDetail(
                      origin,
                      VideoItem(
                        vodId: fav.vodId,
                        sourceId: fav.sourceId,
                        sourceName: fav.sourceName,
                        title: fav.title,
                        posterUrl: fav.posterUrl,
                        remarks: fav.remarks,
                        year: fav.year,
                        typeName: fav.typeName,
                      ),
                    )
                    .timeout(const Duration(seconds: 6));
              } catch (_) {}
            }
            if (fresh == null || !fresh.hasPlayableLines) {
              try {
                final rescue = await cms.searchAll(
                  enabledSources.take(4).toList(),
                  fav.title,
                );
                final norm = CmsService.normalizeTitle(fav.title);
                for (final g in rescue.groups) {
                  if (g.normalizedTitle == norm && g.variants.isNotEmpty) {
                    fresh = g.primary;
                    break;
                  }
                }
              } catch (_) {}
            }
            if (fresh == null) return;
            final idx = _favorites.indexWhere((f) => f.key == fav.key);
            if (idx < 0) return;
            final cur = _favorites[idx];
            final baseline = cur.displayRemarks;
            final advanced = hasRemarkAdvanced(baseline, fresh.remarks);
            final needMetaHeal =
                (cur.posterUrl.isEmpty && fresh.posterUrl.isNotEmpty) ||
                (cur.year.isEmpty && fresh.year.isNotEmpty) ||
                (cur.typeName.isEmpty && fresh.typeName.isNotEmpty);
            if (advanced || needMetaHeal) {
              dirty = true;
              if (advanced && !cur.hasUpdate) newlyUpdated++;
              _favorites[idx] = cur.copyWith(
                posterUrl: cur.posterUrl.isEmpty ? fresh.posterUrl : null,
                year: cur.year.isEmpty ? fresh.year : null,
                typeName: cur.typeName.isEmpty ? fresh.typeName : null,
                latestRemarks:
                    fresh.remarks.isNotEmpty
                        ? fresh.remarks
                        : cur.latestRemarks,
                hasUpdate: cur.hasUpdate || advanced,
              );
            }
          }),
        );
      }
      if (dirty) {
        await storage.saveFavorites(_favorites);
      }
      return newlyUpdated;
    } finally {
      _isCheckingUpdates = false;
      notifyListeners();
    }
  }

  List<Moment> momentsFor(VideoItem item) {
    final norm = CmsService.normalizeTitle(item.title);
    final list =
        _moments.where((m) {
          if (m.entry.key == item.uniqueKey) return true;
          if (norm.isEmpty || CmsService.normalizeTitle(m.entry.title) != norm) {
            return false;
          }
          if (m.entry.year.isEmpty || item.year.isEmpty) return true;
          return CmsService.workKey(
                m.entry.title,
                m.entry.year,
                m.entry.typeName,
              ) ==
              CmsService.workKey(item.title, item.year, item.typeName);
        }).toList();
    list.sort((a, b) {
      final ep = a.entry.episodeIndex.compareTo(b.entry.episodeIndex);
      if (ep != 0) return ep;
      return a.entry.positionMs.compareTo(b.entry.positionMs);
    });
    return list;
  }

  String _workSkipKey(VideoItem item) {
    final norm = CmsService.normalizeTitle(item.title);
    return norm.isEmpty ? item.uniqueKey : norm;
  }

  WorkSkipConfig? workSkipFor(VideoItem? item) {
    if (item == null) return null;
    return _workSkips[_workSkipKey(item)] ?? _workSkips[item.uniqueKey];
  }

  int skipIntroFor(VideoItem? item) =>
      workSkipFor(item)?.introSeconds ?? _settings.skipIntroSeconds;

  int skipOutroFor(VideoItem? item) =>
      workSkipFor(item)?.outroSeconds ?? _settings.skipOutroSeconds;

  Future<void> setWorkSkip(
    VideoItem item, {
    int? introSeconds,
    int? outroSeconds,
    bool clearIntro = false,
    bool clearOutro = false,
  }) async {
    final key = _workSkipKey(item);
    final prev = _workSkips[key] ?? const WorkSkipConfig();
    final next = prev.copyWith(
      introSeconds: introSeconds,
      outroSeconds: outroSeconds,
      clearIntro: clearIntro,
      clearOutro: clearOutro,
    );
    if (next.isEmpty) {
      _workSkips.remove(key);
    } else {
      _workSkips[key] = next;
    }
    await storage.saveWorkSkips(_workSkips);
    notifyListeners();
  }

  Future<void> clearWorkSkip(VideoItem item) async {
    final key = _workSkipKey(item);
    _workSkips.remove(key);
    _workSkips.remove(item.uniqueKey);
    await storage.saveWorkSkips(_workSkips);
    notifyListeners();
  }

  String exportFullBackupJson() {
    final payload = <String, dynamic>{
      'app': 'LikeTV',
      'backupVersion': 2,
      'exportedAt': DateTime.now().toIso8601String(),
      'sources': _sources.map((e) => e.toJson()).toList(),
      'iptvSubscriptions': _iptvSubscriptions.map((e) => e.toJson()).toList(),
      'localIptvContents': storage.exportAllLocalIptvContents(
        _iptvSubscriptions,
      ),
      'favorites': _favorites.map((e) => e.toJson()).toList(),
      'history': _history.map((e) => e.toJson()).toList(),
      'moments': _moments.map((e) => e.toJson()).toList(),
      'starredChannels': storage.starredChannels.toList(),
      'recentChannels': _recentChannels,
      'searchHistory': _searchHistory,
      'playbackSettings': _settings.toJson(),
      'workSkips': {
        for (final e in _workSkips.entries)
          if (!e.value.isEmpty) e.key: e.value.toJson(),
      },
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<BackupRestoreSummary> importFullBackupJson(String rawJson) async {
    final cleaned = rawJson.replaceFirst('\uFEFF', '').trim();
    final decoded = jsonDecode(cleaned);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('备份文件不是有效的 JSON 对象');
    }

    var sourcesAdded = 0;
    var iptvAdded = 0;
    var favoritesAdded = 0;
    var historyAdded = 0;
    var momentsAdded = 0;

    if (decoded['localIptvContents'] is Map) {
      for (final e in (decoded['localIptvContents'] as Map).entries) {
        await storage.saveLocalIptvContent(
          e.key.toString(),
          e.value.toString(),
        );
      }
    }

    if (decoded['sources'] is List) {
      for (final raw in decoded['sources'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final src = VideoSource.fromJson(raw);
        if (src.apiUrl.isEmpty) continue;
        final exists = _sources.any(
          (s) => s.apiUrl.toLowerCase() == src.apiUrl.toLowerCase(),
        );
        if (!exists) {
          _sources.add(src);
          sourcesAdded++;
        }
      }
      if (sourcesAdded > 0) await storage.saveSources(_sources);
    }

    if (decoded['iptvSubscriptions'] is List) {
      for (final raw in decoded['iptvSubscriptions'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final sub = IptvSubscription.fromJson(raw);
        if (sub.url.isEmpty) continue;
        final exists = _iptvSubscriptions.any(
          (s) => s.url.toLowerCase() == sub.url.toLowerCase(),
        );
        if (!exists) {
          _iptvSubscriptions.add(sub);
          iptvAdded++;
        }
      }
      if (iptvAdded > 0) {
        await storage.saveIptvSubscriptions(_iptvSubscriptions);
      }
    }

    if (decoded['favorites'] is List) {
      for (final raw in decoded['favorites'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final fav = FavoriteItem.fromJson(raw);
        if (fav.title.isEmpty) continue;
        final exists = _favorites.any(
          (f) =>
              f.key == fav.key ||
              CmsService.normalizeTitle(f.title) ==
                  CmsService.normalizeTitle(fav.title),
        );
        if (!exists) {
          _favorites.add(fav);
          favoritesAdded++;
        }
      }
      if (favoritesAdded > 0) {
        _favorites.sort((a, b) => b.addedAtMs.compareTo(a.addedAtMs));
        await storage.saveFavorites(_favorites);
      }
    }

    if (decoded['history'] is List) {
      for (final raw in decoded['history'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final entry = WatchHistoryEntry.fromJson(raw);
        if (entry.title.isEmpty) continue;
        final existingIdx = _history.indexWhere((e) => _sameWork(e, entry));
        if (existingIdx < 0) {
          _history.add(entry);
          historyAdded++;
        } else if (entry.updatedAtMs > _history[existingIdx].updatedAtMs) {
          _history[existingIdx] = entry;
          historyAdded++;
        }
      }
      if (historyAdded > 0) {
        _history.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
        if (_history.length > 100) _history = _history.take(100).toList();
        await storage.saveHistory(_history);
      }
    }

    if (decoded['moments'] is List) {
      final nextMoments = [..._moments];
      for (final raw in decoded['moments'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final m = Moment.fromJson(raw);
        if (!nextMoments.any((x) => x.id == m.id)) {
          nextMoments.add(m);
          momentsAdded++;
        }
      }
      if (momentsAdded > 0) {
        nextMoments.sort(
          (a, b) => b.entry.updatedAtMs.compareTo(a.entry.updatedAtMs),
        );
        await storage.saveMoments(nextMoments);
        _moments = nextMoments;
      }
    }

    if (decoded['starredChannels'] is List) {
      final merged = {
        ...storage.starredChannels,
        ...(decoded['starredChannels'] as List).map((e) => e.toString()),
      };
      await storage.saveStarredChannels(merged);
    }

    if (decoded['recentChannels'] is List) {
      for (final k in (decoded['recentChannels'] as List).reversed) {
        final s = k.toString().trim();
        if (s.isNotEmpty && !_recentChannels.contains(s)) {
          _recentChannels.insert(0, s);
        }
      }
      if (_recentChannels.length > 16) {
        _recentChannels = _recentChannels.take(16).toList();
      }
      await storage.saveRecentChannels(_recentChannels);
    }

    if (decoded['playbackSettings'] is Map<String, dynamic>) {
      _settings = PlaybackSettings.fromJson(
        decoded['playbackSettings'] as Map<String, dynamic>,
      );
      await storage.savePlaybackSettings(_settings);
    }

    if (decoded['workSkips'] is Map<String, dynamic>) {
      for (final e in (decoded['workSkips'] as Map<String, dynamic>).entries) {
        if (e.value is Map<String, dynamic>) {
          _workSkips[e.key] = WorkSkipConfig.fromJson(
            e.value as Map<String, dynamic>,
          );
        }
      }
      await storage.saveWorkSkips(_workSkips);
    }

    notifyListeners();
    return BackupRestoreSummary(
      sourcesAdded: sourcesAdded,
      iptvAdded: iptvAdded,
      favoritesAdded: favoritesAdded,
      historyAdded: historyAdded,
      momentsAdded: momentsAdded,
    );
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
