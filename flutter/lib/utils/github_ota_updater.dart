// SPDX-License-Identifier: AGPL-3.0-or-later
// Modified Fork Component for RustDesk (https://github.com/buiduchuy2010qn-prog/rustdesk)
// Upstream Project: RustDesk (https://github.com/rustdesk/rustdesk)
// Original Copyright © Purslane Tech Pte. Ltd. and RustDesk Contributors
// Fork Modifications Copyright © 2026 buiduchuy2010qn-prog (modified 2026-12-09)
// Licensed under the GNU Affero General Public License v3.0 (see LICENCE).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

const String kOtaRepoOwner = 'buiduchuy2010qn-prog';
const String kOtaRepoName = 'rustdesk';
// Automatically stamped by .github/workflows/custom-build.yml during CI build.
const String kCurrentOtaTag = '1.5.6';

class GithubOtaRelease {
  final String tagName;
  final String title;
  final String body;
  final String assetName;
  final String downloadUrl;
  final int assetSize;
  final String htmlUrl;

  const GithubOtaRelease({
    required this.tagName,
    required this.title,
    required this.body,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSize,
    required this.htmlUrl,
  });
}

class GithubOtaUpdater {
  static bool _startupScheduled = false;
  static bool _checking = false;

  static String get currentTag => kCurrentOtaTag;

  static Directory _windowsOtaDir() {
    return Directory(p.join(Directory.systemTemp.path, 'rustdesk_ota'));
  }

  /// Cleans up leftover APK / EXE / temporary OTA files to keep storage light.
  static Future<void> cleanupLeftoverInstallers() async {
    if (isWeb) return;
    try {
      if (isAndroid) {
        await gFFI.invokeMethod('ota_cleanup');
      } else if (isWindows) {
        final dir = _windowsOtaDir();
        if (await dir.exists()) {
          await for (final entity in dir.list()) {
            if (entity is File) {
              final lower = entity.path.toLowerCase();
              if (lower.endsWith('.exe') ||
                  lower.endsWith('.tmp') ||
                  lower.endsWith('.cmd') ||
                  lower.endsWith('.bat')) {
                try {
                  await entity.delete();
                } catch (_) {}
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('OTA cleanup skipped: $e');
    }
  }

  /// Called once on app startup (Android HomePage / Desktop TabPage):
  /// 1. Deletes any leftover OTA APK/EXE from a previous update.
  /// 2. Silently checks GitHub Releases after a short delay.
  static void startupInit(BuildContext? Function() contextGetter) {
    if (_startupScheduled || isWeb || !(isAndroid || isWindows)) return;
    _startupScheduled = true;
    unawaited(cleanupLeftoverInstallers());
    Future.delayed(const Duration(seconds: 4), () async {
      final ctx = contextGetter();
      if (ctx == null || !ctx.mounted) return;
      await checkForUpdates(ctx, silent: true);
    });
  }

  static List<int> _parseTagNumbers(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final matches = RegExp(r'\d+').allMatches(cleaned);
    return matches.map((m) => int.tryParse(m.group(0) ?? '0') ?? 0).toList();
  }

  /// Returns true when [remoteTag] is strictly newer than [currentTag].
  /// Supports both standard semver (1.5.6 > 1.5.5) and custom build tags
  /// (v1.5.5-huy.2 > v1.5.5-huy.1).
  static bool isNewerTag(String remoteTag, String currentTag) {
    if (remoteTag.trim().isEmpty) return false;
    if (remoteTag.trim().toLowerCase() == currentTag.trim().toLowerCase()) {
      return false;
    }
    final r = _parseTagNumbers(remoteTag);
    final c = _parseTagNumbers(currentTag);
    final maxLen = r.length > c.length ? r.length : c.length;
    for (var i = 0; i < maxLen; i++) {
      final rv = i < r.length ? r[i] : 0;
      final cv = i < c.length ? c[i] : 0;
      if (rv != cv) {
        return rv > cv;
      }
    }
    return false;
  }

  static Map<String, dynamic>? _pickPlatformAsset(List<dynamic> rawAssets) {
    final assets = rawAssets.whereType<Map<String, dynamic>>().toList();
    Map<String, dynamic>? picked;
    if (isAndroid) {
      picked = assets.firstWhere(
        (a) {
          final n = (a['name'] as String? ?? '').toLowerCase();
          return n.endsWith('.apk') &&
              (n.contains('aarch64') || n.contains('arm64'));
        },
        orElse: () => assets.firstWhere(
          (a) => (a['name'] as String? ?? '').toLowerCase().endsWith('.apk'),
          orElse: () => <String, dynamic>{},
        ),
      );
    } else if (isWindows) {
      picked = assets.firstWhere(
        (a) {
          final n = (a['name'] as String? ?? '').toLowerCase();
          return n.endsWith('.exe') &&
              (n.contains('x86_64') || n.contains('x64'));
        },
        orElse: () => assets.firstWhere(
          (a) => (a['name'] as String? ?? '').toLowerCase().endsWith('.exe'),
          orElse: () => <String, dynamic>{},
        ),
      );
    }
    if (picked == null || picked.isEmpty) return null;
    final downloadUrl = (picked['browser_download_url'] as String? ?? '').trim();
    if (downloadUrl.isEmpty) return null;
    return picked;
  }

  /// Queries recent non-prerelease GitHub Releases and returns the newest one
  /// that ships a matching binary for the current OS (APK for Android, EXE for Windows).
  static Future<GithubOtaRelease?> fetchLatestRelease() async {
    final uri = Uri.parse(
        'https://api.github.com/repos/$kOtaRepoOwner/$kOtaRepoName/releases?per_page=15');
    final resp = await http.get(
      uri,
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'RustDesk-Huy-OTA/$kCurrentOtaTag',
      },
    ).timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      return null;
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! List) return null;
    for (final entry in decoded) {
      if (entry is! Map<String, dynamic>) continue;
      if (entry['draft'] == true || entry['prerelease'] == true) continue;
      final tagName = (entry['tag_name'] as String? ?? '').trim();
      if (tagName.isEmpty) continue;
      final picked = _pickPlatformAsset(entry['assets'] as List<dynamic>? ?? []);
      if (picked == null) continue;
      return GithubOtaRelease(
        tagName: tagName,
        title: (entry['name'] as String? ?? tagName).trim(),
        body: (entry['body'] as String? ?? '').trim(),
        assetName: (picked['name'] as String? ?? '').trim(),
        downloadUrl: (picked['browser_download_url'] as String? ?? '').trim(),
        assetSize: (picked['size'] as num? ?? 0).toInt(),
        htmlUrl: (entry['html_url'] as String? ?? '').trim(),
      );
    }
    return null;
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static Future<void> checkForUpdates(
    BuildContext context, {
    bool silent = false,
  }) async {
    if (_checking || !(isAndroid || isWindows)) return;
    _checking = true;
    try {
      if (!silent) {
        showToast('Đang kiểm tra cập nhật OTA...');
      }
      final release = await fetchLatestRelease();
      if (release == null) {
        if (!silent) {
          showToast('Chưa tìm thấy bản phát hành OTA mới trên GitHub.');
        }
        return;
      }
      if (!isNewerTag(release.tagName, kCurrentOtaTag)) {
        if (!silent) {
          showToast('Bạn đang dùng bản mới nhất ($kCurrentOtaTag)');
        }
        return;
      }
      if (!context.mounted) return;
      _showUpdatePromptDialog(context, release);
    } catch (e) {
      debugPrint('OTA update check error: $e');
      if (!silent) {
        showToast('Không thể kiểm tra cập nhật OTA.');
      }
    } finally {
      _checking = false;
    }
  }

  static void _showUpdatePromptDialog(
    BuildContext context,
    GithubOtaRelease release,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          title: Text('Có bản cập nhật OTA mới (${release.tagName})'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Hiện tại: $kCurrentOtaTag  →  Mới: ${release.tagName}'),
                if (release.assetSize > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Tệp: ${release.assetName} (${_formatBytes(release.assetSize)})',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  isAndroid
                      ? 'Cài đè trực tiếp không mất dữ liệu và tự động xóa file APK sau khi cài xong.'
                      : 'Tự động cài đè lên bản hiện tại và tự xóa file cài đặt tạm sau khi hoàn tất.',
                  style: const TextStyle(fontSize: 12),
                ),
                if (release.body.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 160),
                    child: SingleChildScrollView(
                      child: Text(
                        release.body,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('Để sau'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                _downloadAndInstall(context, release);
              },
              child: const Text('Cập nhật đè ngay'),
            ),
          ],
        );
      },
    );
  }

  static Future<void> _downloadAndInstall(
    BuildContext context,
    GithubOtaRelease release,
  ) async {
    await cleanupLeftoverInstallers();

    String? targetDir;
    if (isAndroid) {
      targetDir = await gFFI.invokeMethodWithResult<String>('ota_get_cache_dir');
    } else if (isWindows) {
      final dir = _windowsOtaDir();
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      targetDir = dir.path;
    }
    if (targetDir == null || targetDir.isEmpty) {
      showToast('Không thể chuẩn bị thư mục tạm OTA.');
      return;
    }

    final finalFileName =
        isAndroid ? 'rustdesk-ota-update.apk' : 'rustdesk-ota-update.exe';
    final finalPath = p.join(targetDir, finalFileName);
    final tmpPath = '$finalPath.tmp';

    var cancelled = false;
    var receivedBytes = 0;
    final totalBytes = release.assetSize;
    var statusText = 'Đang tải bản cập nhật...';
    StateSetter? dialogSetState;
    http.Client? client;

    if (!context.mounted) return;
    bool dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setState) {
            dialogSetState = setState;
            final progress =
                totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
            final pct = progress != null ? '${(progress * 100).toStringAsFixed(0)}%' : '';
            return AlertDialog(
              title: Text('Cập nhật OTA ${release.tagName}'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(statusText),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  Text(
                    totalBytes > 0
                        ? '${_formatBytes(receivedBytes)} / ${_formatBytes(totalBytes)}  $pct'
                        : _formatBytes(receivedBytes),
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    cancelled = true;
                    client?.close();
                    if (dialogOpen && Navigator.of(ctx).canPop()) {
                      dialogOpen = false;
                      Navigator.of(ctx).pop();
                    }
                  },
                  child: const Text('Hủy'),
                ),
              ],
            );
          },
        );
      },
    ).then((_) {
      dialogOpen = false;
    });

    final tmpFile = File(tmpPath);
    IOSink? sink;
    try {
      client = http.Client();
      final req = http.Request('GET', Uri.parse(release.downloadUrl));
      req.headers['User-Agent'] = 'RustDesk-Huy-OTA/$kCurrentOtaTag';
      final streamed = await client.send(req).timeout(const Duration(seconds: 30));
      if (streamed.statusCode != 200) {
        throw Exception('HTTP ${streamed.statusCode}');
      }
      sink = tmpFile.openWrite();
      var lastUiTick = DateTime.now().millisecondsSinceEpoch;
      await for (final chunk in streamed.stream) {
        if (cancelled) break;
        sink.add(chunk);
        receivedBytes += chunk.length;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastUiTick >= 100) {
          lastUiTick = now;
          dialogSetState?.call(() {});
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (cancelled) {
        try {
          if (await tmpFile.exists()) await tmpFile.delete();
        } catch (_) {}
        return;
      }

      if (totalBytes > 0 && receivedBytes != totalBytes) {
        throw Exception('Kích thước tệp tải về không khớp ($receivedBytes / $totalBytes)');
      }

      final finalFile = File(finalPath);
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await tmpFile.rename(finalPath);

      dialogSetState?.call(() {
        statusText = 'Đang khởi chạy cài đặt đè...';
      });

      if (isAndroid) {
        final installRes =
            await gFFI.invokeMethodWithResult<String>('ota_install_apk', finalPath);
        if (dialogOpen && context.mounted && Navigator.of(context).canPop()) {
          dialogOpen = false;
          Navigator.of(context).pop();
        }
        if (installRes == 'need_permission') {
          showToast(
              'Hãy bật "Cho phép từ nguồn này" cho RustDesk rồi bấm Cập nhật đè lại.');
        } else if (installRes == 'started') {
          showToast('Đang mở trình cài đặt đè — APK sẽ tự xóa sau khi cài xong!');
        } else {
          await cleanupLeftoverInstallers();
          showToast('Không thể mở trình cài đặt APK ($installRes).');
        }
      } else if (isWindows) {
        await _applyWindowsOverwriteAndSelfClean(finalPath);
      }
    } catch (e) {
      debugPrint('OTA download/install failed: $e');
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      if (dialogOpen && context.mounted && Navigator.of(context).canPop()) {
        dialogOpen = false;
        Navigator.of(context).pop();
      }
      if (!cancelled) {
        showToast('Tải/cài cập nhật OTA thất bại: $e');
      }
    } finally {
      client?.close();
    }
  }

  /// Applies overwrite update on Windows and deletes both the downloaded EXE
  /// and the helper script automatically after installation completes.
  static Future<void> _applyWindowsOverwriteAndSelfClean(
      String downloadedExePath) async {
    final otaDir = _windowsOtaDir();
    final scriptPath = p.join(otaDir.path, 'apply_ota_update.cmd');
    final isInstalled = bind.mainIsInstalled();
    final currentExe = Platform.resolvedExecutable;
    final currentPid = pid;
    final inTemp = currentExe
        .toLowerCase()
        .startsWith(Directory.systemTemp.path.toLowerCase());

    final String scriptContent;
    if (isInstalled) {
      // Installed mode: invoke --update on the new self-extracting binary to overwrite
      // C:\Program Files\RustDesk, then delete downloaded EXE and self-delete this script.
      scriptContent = '@echo off\r\n'
          'setlocal\r\n'
          'timeout /t 2 /nobreak >nul\r\n'
          'start /wait "" "$downloadedExePath" --update\r\n'
          'timeout /t 3 /nobreak >nul\r\n'
          'del /f /q "$downloadedExePath" >nul 2>&1\r\n'
          '(goto) 2>nul & del /f /q "%~f0"\r\n';
    } else if (!inTemp) {
      // Standalone non-temp portable binary: wait for PID exit, overwrite EXE in-place,
      // relaunch, then delete downloaded EXE and self-delete this script.
      scriptContent = '@echo off\r\n'
          'setlocal\r\n'
          ':waitloop\r\n'
          'tasklist /FI "PID eq $currentPid" 2>nul | find "$currentPid" >nul\r\n'
          'if not errorlevel 1 (\r\n'
          '  timeout /t 1 /nobreak >nul\r\n'
          '  goto waitloop\r\n'
          ')\r\n'
          'copy /y "$downloadedExePath" "$currentExe" >nul\r\n'
          'if errorlevel 1 (\r\n'
          '  timeout /t 2 /nobreak >nul\r\n'
          '  copy /y "$downloadedExePath" "$currentExe" >nul\r\n'
          ')\r\n'
          'start "" "$currentExe"\r\n'
          'timeout /t 2 /nobreak >nul\r\n'
          'del /f /q "$downloadedExePath" >nul 2>&1\r\n'
          '(goto) 2>nul & del /f /q "%~f0"\r\n';
    } else {
      // Extracted self-extracting portable session: launch the new self-extracting EXE
      // and delete the temporary download once it exits (plus startup cleanup fallback).
      scriptContent = '@echo off\r\n'
          'setlocal\r\n'
          'timeout /t 1 /nobreak >nul\r\n'
          'start /wait "" "$downloadedExePath"\r\n'
          'del /f /q "$downloadedExePath" >nul 2>&1\r\n'
          '(goto) 2>nul & del /f /q "%~f0"\r\n';
    }

    await File(scriptPath).writeAsString(scriptContent, flush: true);
    showToast('Đang cài đè bản mới và sẽ tự xóa file tạm...');
    try {
      await rustDeskWinManager.closeAllSubWindows();
    } catch (_) {}
    await Process.start(
      'cmd.exe',
      ['/c', scriptPath],
      mode: ProcessStartMode.detached,
      runInShell: false,
    );
    await Future.delayed(const Duration(milliseconds: 300));
    exit(0);
  }
}
