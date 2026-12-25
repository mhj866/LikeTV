import 'dart:convert';
import 'dart:io' show Platform, Process;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/iptv_channel.dart';
import '../models/video_source.dart';
import '../services/app_controller.dart';
import '../services/cms_service.dart';
import '../theme/app_theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final Map<String, SourcePingResult> _pingResults = {};
  final Set<String> _pingingIds = {};
  bool _isPickingFile = false;
  bool _isBatchPinging = false;
  int _batchPingDone = 0;
  int _batchPingTotal = 0;

  Future<XFile?> _pickLocalFile({
    required String title,
    required String label,
    required List<String> extensions,
  }) async {
    if (_isPickingFile) return null;
    _isPickingFile = true;
    try {
      if (!kIsWeb && Platform.isWindows) {
        final patterns = extensions.map((e) => '*.$e').join(';');
        final safeTitle = title.replaceAll("'", "''");
        final safeLabel = label.replaceAll("'", "''");
        final filter = '$safeLabel ($patterns)|$patterns|所有文件 (*.*)|*.*';
        final script = '''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
\$owner = New-Object System.Windows.Forms.Form
\$owner.TopMost = \$true
\$dlg = New-Object System.Windows.Forms.OpenFileDialog
\$dlg.Title = '$safeTitle'
\$dlg.Filter = '$filter'
\$dlg.RestoreDirectory = \$true
if (\$dlg.ShowDialog(\$owner) -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::Out.Write(\$dlg.FileName)
}
\$owner.Dispose()
''';
        final result = await Process.run(
          'powershell',
          ['-NoProfile', '-STA', '-WindowStyle', 'Hidden', '-Command', script],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        final path = (result.stdout as String).trim();
        if (path.isEmpty) return null;
        return XFile(path);
      }

      final typeGroup = XTypeGroup(
        label: label,
        extensions: extensions,
      );
      return await openFile(acceptedTypeGroups: [typeGroup]);
    } finally {
      _isPickingFile = false;
    }
  }

  Future<void> _testSource(VideoSource source) async {
    setState(() => _pingingIds.add(source.id));
    final result = await widget.controller.cms.pingSource(source);
    if (!mounted) return;
    setState(() {
      _pingingIds.remove(source.id);
      _pingResults[source.id] = result;
    });
  }

  Future<void> _batchTestAllSources() async {
    if (_isBatchPinging) return;
    final list = List<VideoSource>.from(widget.controller.sources);
    if (list.isEmpty) return;
    setState(() {
      _isBatchPinging = true;
      _batchPingDone = 0;
      _batchPingTotal = list.length;
      _pingingIds.addAll(list.map((s) => s.id));
    });

    const batchSize = 5;
    for (var start = 0; start < list.length; start += batchSize) {
      if (!mounted) return;
      final end = (start + batchSize).clamp(0, list.length);
      final slice = list.sublist(start, end);
      await Future.wait(
        slice.map((src) async {
          final res = await widget.controller.cms.pingSource(src);
          if (!mounted) return;
          setState(() {
            _pingingIds.remove(src.id);
            _pingResults[src.id] = res;
            _batchPingDone++;
          });
        }),
      );
    }

    if (!mounted) return;
    setState(() => _isBatchPinging = false);
    final okCount =
        list.where((s) => _pingResults[s.id]?.ok == true).length;
    final failCount = list.length - okCount;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('全源体检完成：$okCount 个连通，$failCount 个未响应'),
      ),
    );
  }

  Future<void> _sortSourcesByLatency() async {
    final current = List<VideoSource>.from(widget.controller.sources);
    current.sort((a, b) {
      final pa = _pingResults[a.id];
      final pb = _pingResults[b.id];
      final rankA = pa == null ? 1 : (pa.ok ? 0 : 2);
      final rankB = pb == null ? 1 : (pb.ok ? 0 : 2);
      if (rankA != rankB) return rankA.compareTo(rankB);
      if (pa != null && pb != null && pa.ok && pb.ok) {
        return pa.latencyMs.compareTo(pb.latencyMs);
      }
      return 0;
    });
    await widget.controller.reorderSources(current);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已将响应最快的可用源排在最前')),
      );
    }
  }

  Future<void> _disableFailedSources() async {
    final failedIds =
        widget.controller.sources
            .where((s) => s.isEnabled && _pingResults[s.id]?.ok == false)
            .map((s) => s.id)
            .toList();
    final disabled = await widget.controller.disableSources(failedIds);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已自动停用 $disabled 个失效点播源')),
      );
    }
  }

  Future<void> _restoreBackupFromFile() async {
    try {
      final file = await _pickLocalFile(
        title: '选择 LikeTV 全量备份文件',
        label: 'LikeTV 全量备份文件',
        extensions: const ['json'],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final text =
          utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '').trim();
      final summary = await widget.controller.importFullBackupJson(text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '恢复完成：新增 ${summary.sourcesAdded} 源、${summary.iptvAdded} 直播、${summary.favoritesAdded} 收藏、${summary.historyAdded} 历史、${summary.momentsAdded} 瞬间',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('恢复备份失败：$e')),
        );
      }
    }
  }

  Future<void> _showPasteBackupRestoreDialog() async {
    final ctrl = TextEditingController();
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: const Text('从剪贴板/JSON 恢复全量备份'),
              content: SizedBox(
                width: 440,
                child: TextField(
                  controller: ctrl,
                  maxLines: 9,
                  decoration: const InputDecoration(
                    hintText: '粘贴由 LikeTV「时光机备份」导出的 JSON 内容...',
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('立即恢复'),
                ),
              ],
            ),
      );
      if (ok == true && ctrl.text.trim().isNotEmpty) {
        final summary = await widget.controller.importFullBackupJson(
          ctrl.text.trim(),
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                '恢复成功：新增 ${summary.sourcesAdded} 源、${summary.favoritesAdded} 收藏、${summary.historyAdded} 历史、${summary.momentsAdded} 瞬间',
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('解析备份数据失败：$e')),
        );
      }
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _showSourceDialog({VideoSource? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final apiCtrl = TextEditingController(text: existing?.apiUrl ?? '');
    final detailCtrl = TextEditingController(text: existing?.detailUrl ?? '');

    try {
      final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? '添加苹果 CMS 点播源' : '编辑点播源'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: '源名称',
                  hintText: '例如：我的资源站',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: apiCtrl,
                decoration: const InputDecoration(
                  labelText: 'API 地址（必填）',
                  hintText: 'https://example.com/api.php/provide/vod/',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: detailCtrl,
                decoration: const InputDecoration(
                  labelText: '详情接口地址（可选，默认同 API）',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );

    if (saved == true) {
      final api = apiCtrl.text.trim();
      final name = nameCtrl.text.trim();
      if (api.startsWith('http://') || api.startsWith('https://')) {
        await widget.controller.addOrUpdateSource(
          VideoSource(
            id: existing?.id ?? 'src_${DateTime.now().millisecondsSinceEpoch}',
            name: name.isEmpty ? '未命名源' : name,
            apiUrl: api,
            detailUrl: detailCtrl.text.trim().isEmpty ? null : detailCtrl.text.trim(),
            isEnabled: existing?.isEnabled ?? true,
          ),
        );
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('API 地址必须以 http:// 或 https:// 开头')),
          );
        }
      }
    } finally {
      nameCtrl.dispose();
      apiCtrl.dispose();
      detailCtrl.dispose();
    }
  }

  Future<void> _importVodFromFile() async {
    try {
      final file = await _pickLocalFile(
        title: '选择点播源配置文件',
        label: '点播源配置文件',
        extensions: const ['json', 'txt'],
      );
      if (file == null) return;

      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '').trim();
      final vodCount = await widget.controller.importSourcesJson(text);
      var iptvCount = 0;
      try {
        iptvCount = await widget.controller.importIptvJson(text);
      } catch (_) {}

      if (!mounted) return;
      if (vodCount > 0 || iptvCount > 0) {
        final parts = <String>[
          if (vodCount > 0) '$vodCount 个点播源',
          if (iptvCount > 0) '$iptvCount 个直播源',
        ];
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已从 ${file.name} 导入 ${parts.join("、")}')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${file.name} 中未发现新的可导入源（可能已全部存在）')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入文件失败：$e')),
        );
      }
    }
  }

  Future<void> _importIptvFromFile() async {
    try {
      final file = await _pickLocalFile(
        title: '选择直播源配置或播放列表',
        label: '直播源配置或播放列表',
        extensions: const ['json', 'm3u', 'm3u8', 'txt'],
      );
      if (file == null) return;

      final lowerName = file.name.toLowerCase();
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '').trim();

      final looksLikeJson = lowerName.endsWith('.json') ||
          text.startsWith('{') ||
          text.startsWith('[');

      if (looksLikeJson) {
        final count = await widget.controller.importIptvJson(text);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              count > 0
                  ? '已从 ${file.name} 导入 $count 个直播订阅'
                  : '${file.name} 中未发现新的直播订阅',
            ),
          ),
        );
        return;
      }

      // 本地 .m3u / .m3u8 / .txt 直播列表文件：持久化内容到应用存储，避免移动端临时文件路径重启失效
      if (text.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('所选直播文件内容为空')),
          );
        }
        return;
      }

      final displayName = file.name.replaceAll(RegExp(r'\.(m3u8?|txt)$', caseSensitive: false), '');
      await widget.controller.addLocalIptvContent(
        name: displayName.isEmpty ? '本地直播列表' : displayName,
        content: text,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已添加本地直播列表：${file.name}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入直播文件失败：$e')),
        );
      }
    }
  }

  Future<void> _showBatchImportDialog() async {
    final jsonCtrl = TextEditingController();
    const sample = '''[
  {
    "name": "示例资源站",
    "apiUrl": "https://example.com/api.php/provide/vod/"
  }
]''';

    try {
      final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('批量导入 JSON 源'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '支持标准 JSON 数组，或 LibreTV (`api_site`) / TVBox (`sites`) 格式：',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: jsonCtrl,
                  maxLines: 9,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: sample,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('导入'),
          ),
        ],
      ),
    );

    if (confirmed == true && jsonCtrl.text.trim().isNotEmpty) {
      try {
        final count = await widget.controller.importSourcesJson(jsonCtrl.text.trim());
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('成功导入 $count 个新点播源')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('JSON 解析失败：$e')),
          );
        }
      }
    }
    } finally {
      jsonCtrl.dispose();
    }
  }

  Future<void> _showIptvImportDialog() async {
    final jsonCtrl = TextEditingController();
    const sample = '''{
  "name": "LibreTV 直播源配置",
  "liveSources": [
    { "name": "央视+卫视精选", "url": "http://127.0.0.1:8080/live/cctv.m3u", "epg": "" }
  ]
}''';

    try {
      final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入直播源 JSON'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '支持 LibreTV (`liveSources`) 格式或标准 JSON 数组：',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: jsonCtrl,
                  maxLines: 8,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: sample,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('导入'),
          ),
        ],
      ),
    );

    if (confirmed == true && jsonCtrl.text.trim().isNotEmpty) {
      try {
        final count = await widget.controller.importIptvJson(jsonCtrl.text.trim());
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('成功导入 $count 个新直播订阅')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('JSON 解析失败：$e')),
          );
        }
      }
    }
    } finally {
      jsonCtrl.dispose();
    }
  }

  Future<void> _showIptvDialog({IptvSubscription? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.url ?? '');

    try {
      final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? '添加 IPTV 直播订阅' : '编辑直播订阅'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(
                labelText: '订阅名称',
                hintText: '例如：高清电视直播',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlCtrl,
              decoration: const InputDecoration(
                labelText: 'M3U / TXT 订阅地址',
                hintText: 'https://example.com/iptv.m3u',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );

    if (saved == true) {
      final url = urlCtrl.text.trim();
      final name = nameCtrl.text.trim();
      if (url.startsWith('http://') || url.startsWith('https://')) {
        await widget.controller.addOrUpdateIptv(
          IptvSubscription(
            id: existing?.id ?? 'iptv_${DateTime.now().millisecondsSinceEpoch}',
            name: name.isEmpty ? '直播订阅' : name,
            url: url,
          ),
        );
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('订阅地址必须以 http:// 或 https:// 开头')),
        );
      }
    }
    } finally {
      nameCtrl.dispose();
      urlCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final sources = widget.controller.sources;
        final iptvSubs = widget.controller.iptvSubscriptions;
        final settings = widget.controller.settings;

        return Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('源管理与设置'),
          ),
          body: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Text(
                    '点播源（${sources.length}）',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (sources.isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: _isBatchPinging ? null : _batchTestAllSources,
                          icon:
                              _isBatchPinging
                                  ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                  : const Icon(Icons.speed_rounded, size: 16),
                          label: Text(
                            _isBatchPinging
                                ? '测速 $_batchPingDone/$_batchPingTotal'
                                : '一键测速',
                          ),
                        ),
                      OutlinedButton.icon(
                        onPressed: _importVodFromFile,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('导入文件'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _showBatchImportDialog,
                        icon: const Icon(Icons.content_paste, size: 16),
                        label: const Text('粘贴导入'),
                      ),
                      if (sources.isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: () async {
                            final exported =
                                widget.controller.storage.exportSourcesJson(sources);
                            await Clipboard.setData(ClipboardData(text: exported));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('已复制源配置 JSON 到剪贴板')),
                              );
                            }
                          },
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('导出'),
                        ),
                      FilledButton.icon(
                        onPressed: () => _showSourceDialog(),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加'),
                      ),
                    ],
                  ),
                ],
              ),
              if (_pingResults.isNotEmpty && sources.isNotEmpty) ...[
                const SizedBox(height: 8),
                Builder(
                  builder: (_) {
                    final okCount =
                        sources
                            .where((s) => _pingResults[s.id]?.ok == true)
                            .length;
                    final failedEnabledCount =
                        sources
                            .where(
                              (s) =>
                                  s.isEnabled &&
                                  _pingResults[s.id]?.ok == false,
                            )
                            .length;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 6,
                        children: [
                          Text(
                            '体检结果：可用 $okCount 个 · 失效未停用 $failedEnabledCount 个',
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          Wrap(
                            spacing: 8,
                            children: [
                              if (okCount > 1)
                                TextButton.icon(
                                  onPressed: _sortSourcesByLatency,
                                  icon: const Icon(Icons.sort_rounded, size: 16),
                                  label: const Text('按延迟优选排序'),
                                ),
                              if (failedEnabledCount > 0)
                                TextButton.icon(
                                  onPressed: _disableFailedSources,
                                  icon: const Icon(
                                    Icons.power_off_outlined,
                                    size: 16,
                                    color: AppColors.warning,
                                  ),
                                  label: Text(
                                    '停用失效源 ($failedEnabledCount)',
                                    style: const TextStyle(
                                      color: AppColors.warning,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(height: 8),
              if (sources.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('暂无点播源。点击右上角“添加”或“导入”配置标准苹果 CMS V10 接口。'),
                  ),
                )
              else
                ...sources.map((src) {
                  final ping = _pingResults[src.id];
                  final pinging = _pingingIds.contains(src.id);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      title: Text(src.name),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            src.apiUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (ping != null)
                            Text(
                              ping.ok
                                  ? '测速通过 · ${ping.latencyMs}ms'
                                  : '测速失败：${ping.error}',
                              style: TextStyle(
                                fontSize: 12,
                                color: ping.ok ? Colors.green : Colors.redAccent,
                              ),
                            ),
                        ],
                      ),
                      leading: Switch(
                        value: src.isEnabled,
                        onChanged: (v) => widget.controller.toggleSource(src.id, v),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (pinging)
                            const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            IconButton(
                              tooltip: '测试连通性',
                              icon: const Icon(Icons.speed),
                              onPressed: () => _testSource(src),
                            ),
                          IconButton(
                            tooltip: '编辑',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showSourceDialog(existing: src),
                          ),
                          IconButton(
                            tooltip: '删除',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => widget.controller.deleteSource(src.id),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'IPTV 直播订阅（${iptvSubs.length}）',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _importIptvFromFile,
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('导入文件'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _showIptvImportDialog,
                        icon: const Icon(Icons.content_paste, size: 16),
                        label: const Text('粘贴导入'),
                      ),
                      FilledButton.icon(
                        onPressed: () => _showIptvDialog(),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('添加'),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (iptvSubs.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('暂无直播订阅。支持标准 M3U / M3U8 与 TXT 格式。'),
                  ),
                )
              else
                ...iptvSubs.map(
                  (sub) => Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: Switch(
                        value: sub.isEnabled,
                        onChanged:
                            (v) => widget.controller.toggleIptv(sub.id, v),
                      ),
                      title: Text(sub.name),
                      subtitle: Text(
                        sub.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _showIptvDialog(existing: sub),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => widget.controller.deleteIptv(sub.id),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              Text(
                '播放与去广告设置',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('本地 HLS (.m3u8) 切片去广告'),
                      subtitle: const Text('通过本地回环代理过滤常见插播广告切片'),
                      value: settings.adFilterEnabled,
                      onChanged: (v) => widget.controller.updateSettings(
                        settings.copyWith(adFilterEnabled: v),
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('自动连播下一集'),
                      value: settings.autoPlayNext,
                      onChanged: (v) => widget.controller.updateSettings(
                        settings.copyWith(autoPlayNext: v),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: Text('跳过片头：${settings.skipIntroSeconds} 秒'),
                      subtitle: Slider(
                        value: settings.skipIntroSeconds.toDouble(),
                        min: 0,
                        max: 180,
                        divisions: 18,
                        label: '${settings.skipIntroSeconds}s',
                        onChanged: (v) => widget.controller.updateSettings(
                          settings.copyWith(skipIntroSeconds: v.round()),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: Text('跳过片尾：${settings.skipOutroSeconds} 秒'),
                      subtitle: Slider(
                        value: settings.skipOutroSeconds.toDouble(),
                        min: 0,
                        max: 180,
                        divisions: 18,
                        label: '${settings.skipOutroSeconds}s',
                        onChanged: (v) => widget.controller.updateSettings(
                          settings.copyWith(skipOutroSeconds: v.round()),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      title: const Text('默认播放倍速'),
                      trailing: DropdownButton<double>(
                        value: settings.defaultSpeed,
                        underline: const SizedBox.shrink(),
                        items: const [0.75, 1.0, 1.25, 1.5, 2.0]
                            .map(
                              (s) => DropdownMenuItem(
                                value: s,
                                child: Text('${s}x'),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) {
                            widget.controller.updateSettings(
                              settings.copyWith(defaultSpeed: v),
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                '时光机 · 全量个人数据备份与跨端迁移',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前本地资产：${sources.length} 个点播源 · ${iptvSubs.length} 个直播源 · ${widget.controller.favorites.length} 部追剧收藏 · ${widget.controller.history.length} 条历史 · ${widget.controller.moments.length} 幕光影瞬间',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: () async {
                              final json =
                                  widget.controller.exportFullBackupJson();
                              await Clipboard.setData(ClipboardData(text: json));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      '已复制全量备份数据包到剪贴板，可粘贴保存或发往其他设备恢复',
                                    ),
                                  ),
                                );
                              }
                            },
                            icon: const Icon(
                              Icons.backup_outlined,
                              size: 17,
                            ),
                            label: const Text('复制全量备份'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _restoreBackupFromFile,
                            icon: const Icon(
                              Icons.restore_page_outlined,
                              size: 17,
                            ),
                            label: const Text('从备份文件恢复'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _showPasteBackupRestoreDialog,
                            icon: const Icon(
                              Icons.content_paste_go_rounded,
                              size: 17,
                            ),
                            label: const Text('粘贴备份恢复'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
