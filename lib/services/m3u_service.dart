import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import '../models/iptv_channel.dart';

class M3uService {
  M3uService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  final _backup = <String, (DateTime, List<IptvChannel>)>{};
  Future<List<IptvChannel>> backupChannels(
    IptvSubscription sub,
    String? Function(String) loader,
  ) async {
    final cached = _backup[sub.url];
    if (cached != null && cached.$1.isAfter(DateTime.now())) return cached.$2;
    final channels = await fetchSubscription(sub, localContentLoader: loader);
    if (_backup.length >= 8) _backup.remove(_backup.keys.first);
    if (!sub.url.startsWith('local://')) {
      _backup[sub.url] = (
        DateTime.now().add(const Duration(minutes: 5)),
        channels,
      );
    }
    return channels;
  }

  Future<List<IptvChannel>> fetchSubscription(
    IptvSubscription sub, {
    String? Function(String id)? localContentLoader,
  }) async {
    final rawUrl = sub.url.trim();
    final lower = rawUrl.toLowerCase();

    // 支持内置资产列表（asset://assets/...）
    if (lower.startsWith('asset://')) {
      final assetPath = rawUrl.substring('asset://'.length);
      final raw = await rootBundle.loadString(assetPath);
      final content = raw.replaceFirst('\uFEFF', '');
      return parsePlaylist(content, subscriptionId: sub.id);
    }

    // 支持持久化在应用本地存储中的直播列表（local://<id>），避免移动端临时路径重启失效
    if (lower.startsWith('local://')) {
      final localId = rawUrl.substring('local://'.length);
      final saved = localContentLoader?.call(localId);
      if (saved == null || saved.isEmpty) {
        throw Exception('本地直播列表内容已失效，请重新导入');
      }
      final content = saved.replaceFirst('\uFEFF', '');
      return parsePlaylist(content, subscriptionId: sub.id);
    }

    // 支持直接读取本地 .m3u / .m3u8 / .txt 文件（无需启动本地 HTTP 服务器）
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      final path =
          lower.startsWith('file://') ? Uri.parse(rawUrl).toFilePath() : rawUrl;
      final file = File(path);
      if (!await file.exists()) {
        throw Exception('本地文件不存在：$path');
      }
      final bytes = await file.readAsBytes();
      final content = utf8
          .decode(bytes, allowMalformed: true)
          .replaceFirst('\uFEFF', '');
      return parsePlaylist(content, subscriptionId: sub.id);
    }

    final response = await _client
        .get(
          Uri.parse(rawUrl),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final content = utf8
        .decode(response.bodyBytes, allowMalformed: true)
        .replaceFirst('\uFEFF', '');
    return parsePlaylist(content, subscriptionId: sub.id);
  }

  static List<IptvChannel> parsePlaylist(
    String content, {
    String subscriptionId = '',
  }) {
    final lines =
        content
            .split(RegExp(r'\r?\n'))
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .toList();

    if (lines.any((l) => l.startsWith('#EXTINF'))) {
      return _parseM3u(lines, subscriptionId: subscriptionId);
    }
    return _parseTxt(lines, subscriptionId: subscriptionId);
  }

  static List<IptvChannel> _parseM3u(
    List<String> lines, {
    required String subscriptionId,
  }) {
    final channels = <IptvChannel>[];
    String? pendingName;
    String pendingGroup = '默认分组';
    String pendingLogo = '';
    String pendingTvgId = '';

    final attrRegex = RegExp(r'([a-zA-Z0-9\-_]+)="([^"]*)"');

    for (final line in lines) {
      if (line.startsWith('#EXTINF')) {
        pendingGroup = '默认分组';
        pendingLogo = '';
        pendingTvgId = '';

        for (final match in attrRegex.allMatches(line)) {
          final key = match.group(1)?.toLowerCase() ?? '';
          final val = match.group(2) ?? '';
          if (key == 'group-title' && val.isNotEmpty) {
            pendingGroup = val;
          } else if (key == 'tvg-logo') {
            pendingLogo = val;
          } else if (key == 'tvg-id') {
            pendingTvgId = val;
          }
        }
        final commaIdx = line.lastIndexOf(',');
        pendingName =
            commaIdx >= 0 ? line.substring(commaIdx + 1).trim() : '未命名频道';
      } else if (!line.startsWith('#') &&
          (line.startsWith('http://') ||
              line.startsWith('https://') ||
              line.startsWith('rtmp://') ||
              line.startsWith('rtsp://'))) {
        channels.add(
          IptvChannel(
            name:
                (pendingName == null || pendingName.isEmpty)
                    ? '未命名频道'
                    : pendingName,
            url: line,
            group: pendingGroup,
            logoUrl: pendingLogo,
            tvgId: pendingTvgId,
            subscriptionId: subscriptionId,
          ),
        );
        pendingName = null;
      }
    }
    return channels;
  }

  static List<IptvChannel> _parseTxt(
    List<String> lines, {
    required String subscriptionId,
  }) {
    final channels = <IptvChannel>[];
    var currentGroup = '默认分组';

    for (final line in lines) {
      if (line.contains(',#genre#')) {
        currentGroup = line.split(',#genre#').first.trim();
        if (currentGroup.isEmpty) currentGroup = '默认分组';
        continue;
      }
      final commaIdx = line.indexOf(',');
      if (commaIdx <= 0) continue;
      final name = line.substring(0, commaIdx).trim();
      final url = line.substring(commaIdx + 1).trim();
      if (url.startsWith('http://') ||
          url.startsWith('https://') ||
          url.startsWith('rtmp://')) {
        channels.add(
          IptvChannel(
            name: name,
            url: url,
            group: currentGroup,
            subscriptionId: subscriptionId,
          ),
        );
      }
    }
    return channels;
  }

  void dispose() {
    _client.close();
  }
}
