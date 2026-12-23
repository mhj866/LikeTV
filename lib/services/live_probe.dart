import 'dart:convert';
import 'dart:io';

/// Only sample alternates, never download a second copy of the active stream.
Future<int?> liveLatency(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !['http', 'https'].contains(uri.scheme)) return null;
  final client =
      HttpClient()
        ..userAgent =
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
  final clock = Stopwatch()..start();
  Future<int?> probe(Uri target, int depth) async {
    final response = await (await client.getUrl(target)).close();
    if (response.statusCode < 200 || response.statusCode >= 300) return -1;
    final bytes = <int>[];
    var playlist = target.path.toLowerCase().endsWith('.m3u8');
    await for (final chunk in response) {
      bytes.addAll(chunk.take(65536 - bytes.length));
      if (bytes.length >= 64 && !playlist) {
        playlist = utf8
            .decode(bytes.take(64).toList(), allowMalformed: true)
            .trimLeft()
            .startsWith('#EXTM3U');
      }
      if (bytes.length >= 65536 || (!playlist && bytes.length >= 64)) break;
    }
    final head = utf8.decode(bytes, allowMalformed: true).trimLeft();
    if (bytes.isEmpty ||
        head.startsWith('<') ||
        (playlist && !head.startsWith('#EXTM3U'))) {
      return -1;
    }
    if (head.startsWith('#EXTM3U')) {
      if (depth >= 2) return -1;
      final base = response.redirects.fold<Uri>(
        target,
        (u, r) => u.resolveUri(r.location),
      );
      final urls =
          const LineSplitter()
              .convert(head)
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty && !s.startsWith('#'))
              .toList();
      if (urls.isEmpty) return -1;
      final next = base.resolve(
        head.contains('#EXT-X-STREAM-INF')
            ? urls.first
            : urls[urls.length > 1 ? urls.length - 2 : 0],
      );
      if (next.scheme != 'http' && next.scheme != 'https') return -1;
      return probe(next, depth + 1);
    }
    return clock.elapsedMilliseconds;
  }

  try {
    return await probe(uri, 0).timeout(const Duration(seconds: 3));
  } catch (_) {
    return -1;
  } finally {
    client.close(force: true);
  }
}
