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
const String kCurrentOtaTag = '1.5.9';

class GithubOtaRelease {
  final String tagName;
  final String title;
  final String body;
  final String assetName;
  final String downloadUrl;
  final int assetSize;
  final String htmlUrl;
  final String? expectedSha256;
  final String? sha256SumsUrl;

  const GithubOtaRelease({
    required this.tagName,
    required this.title,
    required this.body,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSize,
    required this.htmlUrl,
    this.expectedSha256,
    this.sha256SumsUrl,
  });
}

class GithubOtaUpdater {
  static bool _startupScheduled = false;
  static bool _checking = false;
  static bool _downloading = false;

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
                  lower.endsWith('.ps1') ||
                  lower.endsWith('.vbs') ||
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
        'https://api.github.com/repos/$kOtaRepoOwner/$kOtaRepoName/releases?per_page=30');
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
      final rawAssets = entry['assets'] as List<dynamic>? ?? [];
      final picked = _pickPlatformAsset(rawAssets);
      if (picked == null) continue;
      String? expectedSha256;
      final digest = (picked['digest'] as String? ?? '').trim();
      if (digest.toLowerCase().startsWith('sha256:')) {
        final hex = digest.substring(7).trim().toLowerCase();
        if (RegExp(r'^[a-f0-9]{64}$').hasMatch(hex)) {
          expectedSha256 = hex;
        }
      }
      String? sha256SumsUrl;
      for (final a in rawAssets.whereType<Map<String, dynamic>>()) {
        if ((a['name'] as String? ?? '').trim().toLowerCase() ==
            'sha256sums.txt') {
          final u = (a['browser_download_url'] as String? ?? '').trim();
          if (u.isNotEmpty) sha256SumsUrl = u;
          break;
        }
      }
      return GithubOtaRelease(
        tagName: tagName,
        title: (entry['name'] as String? ?? tagName).trim(),
        body: (entry['body'] as String? ?? '').trim(),
        assetName: (picked['name'] as String? ?? '').trim(),
        downloadUrl: (picked['browser_download_url'] as String? ?? '').trim(),
        assetSize: (picked['size'] as num? ?? 0).toInt(),
        htmlUrl: (entry['html_url'] as String? ?? '').trim(),
        expectedSha256: expectedSha256,
        sha256SumsUrl: sha256SumsUrl,
      );
    }
    return null;
  }

  static Future<String?> _resolveExpectedSha256(
      GithubOtaRelease release) async {
    final direct = release.expectedSha256?.trim().toLowerCase();
    if (direct != null && RegExp(r'^[a-f0-9]{64}$').hasMatch(direct)) {
      return direct;
    }
    final sumsUrl = release.sha256SumsUrl;
    if (sumsUrl == null || sumsUrl.isEmpty) return null;
    try {
      final resp = await http.get(
        Uri.parse(sumsUrl),
        headers: {'User-Agent': 'RustDesk-Huy-OTA/$kCurrentOtaTag'},
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final targetName = release.assetName.toLowerCase();
      for (final rawLine in resp.body.split(RegExp(r'\r?\n'))) {
        final match = RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$')
            .firstMatch(rawLine.trim());
        if (match == null) continue;
        final hash = match.group(1)!.toLowerCase();
        final fileName = match.group(2)!.trim().toLowerCase();
        if (fileName == targetName || p.basename(fileName) == targetName) {
          return hash;
        }
      }
    } catch (e) {
      debugPrint('Failed to fetch SHA256SUMS.txt: $e');
    }
    return null;
  }

  static Future<String?> _computeLocalFileSha256(String filePath) async {
    try {
      if (isAndroid) {
        final hex = await gFFI.invokeMethodWithResult<String>(
            'ota_sha256_file', filePath);
        final cleaned = (hex ?? '').trim().toLowerCase();
        if (RegExp(r'^[a-f0-9]{64}$').hasMatch(cleaned)) {
          return cleaned;
        }
      } else if (isWindows) {
        final res = await Process.run(
          'certutil',
          ['-hashfile', filePath, 'SHA256'],
          runInShell: false,
        );
        if (res.exitCode == 0) {
          final lines = res.stdout.toString().split(RegExp(r'\r?\n'));
          for (final line in lines) {
            final compact = line.replaceAll(RegExp(r'\s+'), '').toLowerCase();
            if (RegExp(r'^[a-f0-9]{64}$').hasMatch(compact)) {
              return compact;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Local SHA-256 computation failed: $e');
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
    if (_downloading) {
      showToast('Đang tải bản cập nhật OTA...');
      return;
    }
    _downloading = true;
    try {
      // Check Android "Install unknown apps" permission BEFORE downloading 28+ MB.
      if (isAndroid) {
        try {
          final permStatus = await gFFI
              .invokeMethodWithResult<String>('ota_ensure_install_permission');
          if (permStatus == 'need_permission') {
            showToast(
                'Hãy bật "Cho phép từ nguồn này" cho RustDesk rồi bấm Cập nhật đè lại.');
            return;
          }
        } catch (_) {}
      }

      await cleanupLeftoverInstallers();

      String? targetDir;
      if (isAndroid) {
        targetDir =
            await gFFI.invokeMethodWithResult<String>('ota_get_cache_dir');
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
      BuildContext? progressDialogCtx;
      http.Client? client;

      if (!context.mounted) return;
      var dialogOpen = true;

      void safeSetDialogState(VoidCallback fn) {
        if (!dialogOpen || cancelled) return;
        if (progressDialogCtx != null && !progressDialogCtx!.mounted) return;
        try {
          dialogSetState?.call(fn);
        } catch (_) {}
      }

      void closeProgressDialog() {
        if (!dialogOpen) return;
        dialogOpen = false;
        dialogSetState = null;
        final dCtx = progressDialogCtx;
        progressDialogCtx = null;
        if (dCtx != null && dCtx.mounted && Navigator.of(dCtx).canPop()) {
          Navigator.of(dCtx).pop();
        }
      }

      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          progressDialogCtx = ctx;
          return StatefulBuilder(
            builder: (ctx, setState) {
              dialogSetState = setState;
              final progress = totalBytes > 0
                  ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                  : null;
              final pct = progress != null
                  ? '${(progress * 100).toStringAsFixed(0)}%'
                  : '';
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
                      closeProgressDialog();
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
        dialogSetState = null;
        progressDialogCtx = null;
      });

      final tmpFile = File(tmpPath);
      IOSink? sink;
      try {
        client = http.Client();
        final req = http.Request('GET', Uri.parse(release.downloadUrl));
        req.headers['User-Agent'] = 'RustDesk-Huy-OTA/$kCurrentOtaTag';
        final streamed =
            await client.send(req).timeout(const Duration(seconds: 30));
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
            safeSetDialogState(() {});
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
          throw Exception(
              'Kích thước tệp tải về không khớp ($receivedBytes / $totalBytes)');
        }

        final finalFile = File(finalPath);
        if (await finalFile.exists()) {
          await finalFile.delete();
        }
        await tmpFile.rename(finalPath);

        safeSetDialogState(() {
          statusText = 'Đang xác thực mã băm SHA-256...';
        });
        final expectedHash = await _resolveExpectedSha256(release);
        if (expectedHash != null) {
          final actualHash = await _computeLocalFileSha256(finalPath);
          if (actualHash == null || actualHash != expectedHash) {
            try {
              if (await finalFile.exists()) await finalFile.delete();
            } catch (_) {}
            throw Exception(
                'Mã kiểm tra SHA-256 không khớp (tệp tải bị lỗi hoặc bị sửa đổi).');
          }
        }

        safeSetDialogState(() {
          statusText = 'Đang khởi chạy cài đặt đè...';
        });

        if (isAndroid) {
          final installRes = await gFFI.invokeMethodWithResult<String>(
              'ota_install_apk', finalPath);
          closeProgressDialog();
          if (installRes == 'need_permission') {
            showToast(
                'Hãy bật "Cho phép từ nguồn này" cho RustDesk rồi bấm Cập nhật đè lại.');
          } else if (installRes == 'started') {
            showToast(
                'Đang mở trình cài đặt đè — APK sẽ tự xóa sau khi cài xong!');
          } else {
            await cleanupLeftoverInstallers();
            showToast('Không thể mở trình cài đặt APK ($installRes).');
          }
        } else if (isWindows) {
          closeProgressDialog();
          await _applyWindowsOverwriteAndSelfClean(finalPath, release.tagName);
        }
      } catch (e) {
        debugPrint('OTA download/install failed: $e');
        try {
          await sink?.close();
        } catch (_) {}
        try {
          if (await tmpFile.exists()) await tmpFile.delete();
        } catch (_) {}
        closeProgressDialog();
        if (!cancelled) {
          showToast('Tải/cài cập nhật OTA thất bại: $e');
        }
      } finally {
        client?.close();
      }
    } finally {
      _downloading = false;
    }
  }

  /// Applies overwrite update on Windows via headless `conhost.exe` + PowerShell,
  /// elevating the updater with `-Verb RunAs` (UAC), waiting for the async portable
  /// wrapper to finish replacing the installed binary, auto-cleaning temporary files,
  /// and relaunching RustDesk cleanly in the user session.
  ///
  /// Spawning `powershell.exe` directly with `ProcessStartMode.detached` passes
  /// `DETACHED_PROCESS` on Windows 10/11, causing console-subsystem PowerShell to
  /// exit immediately with code 0 without executing the script; wrapping it via
  /// `conhost.exe --headless` avoids that silent exit while keeping zero console flash.
  static Future<void> _applyWindowsOverwriteAndSelfClean(
      String downloadedExePath, String targetTag) async {
    final otaDir = _windowsOtaDir();
    final scriptPath = p.join(otaDir.path, 'apply_ota_update.ps1');
    final isInstalled = bind.mainIsInstalled();
    final currentPid = pid;
    final relaunchPath = Platform.resolvedExecutable;
    final targetVer = targetTag.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final escapedExe = downloadedExePath.replaceAll("'", "''");
    final escapedRelaunch = relaunchPath.replaceAll("'", "''");
    final escapedTargetVer = targetVer.replaceAll("'", "''");
    final psIsInstalled = isInstalled ? r'$true' : r'$false';

    // Write UTF-8 with BOM so Windows PowerShell 5.1 parses Vietnamese user paths reliably.
    final scriptContent = '\uFEFF'
        '\$ErrorActionPreference = "SilentlyContinue"\r\n'
        '\$targetPid = $currentPid\r\n'
        '\$exePath = \'$escapedExe\'\r\n'
        '\$relaunchPath = \'$escapedRelaunch\'\r\n'
        '\$targetVer = \'$escapedTargetVer\'\r\n'
        '\$isInstalled = $psIsInstalled\r\n'
        'try { Wait-Process -Id \$targetPid -Timeout 20 -ErrorAction SilentlyContinue } catch {}\r\n'
        'Start-Sleep -Milliseconds 500\r\n'
        '\$shouldRelaunch = \$isInstalled\r\n'
        'try {\r\n'
        '  if (\$isInstalled) {\r\n'
        '    \$svcBefore = Get-Service -Name \'RustDesk\' -ErrorAction SilentlyContinue\r\n'
        '    \$expectSvcRunning = (\$null -ne \$svcBefore -and \$svcBefore.Status -eq \'Running\')\r\n'
        '    \$proc = Start-Process -FilePath \$exePath -ArgumentList \'--update\' -Verb RunAs -PassThru -ErrorAction Stop\r\n'
        '    if (\$proc) {\r\n'
        '      try { Wait-Process -Id \$proc.Id -Timeout 30 -ErrorAction SilentlyContinue } catch {}\r\n'
        '    }\r\n'
        '    \$updated = \$false\r\n'
        '    for (\$w = 0; \$w -lt 60; \$w++) {\r\n'
        '      if ((Test-Path -LiteralPath \$relaunchPath) -and (\$targetVer -ne \'\')) {\r\n'
        '        \$ver = (Get-Item -LiteralPath \$relaunchPath -ErrorAction SilentlyContinue).VersionInfo.ProductVersion\r\n'
        '        if (\$ver -and \$ver.StartsWith(\$targetVer, [System.StringComparison]::OrdinalIgnoreCase)) {\r\n'
        '          if (-not \$expectSvcRunning) {\r\n'
        '            \$updated = \$true\r\n'
        '            break\r\n'
        '          }\r\n'
        '          \$svc = Get-Service -Name \'RustDesk\' -ErrorAction SilentlyContinue\r\n'
        '          if (\$svc -and \$svc.Status -eq \'Running\') {\r\n'
        '            \$updated = \$true\r\n'
        '            break\r\n'
        '          }\r\n'
        '        }\r\n'
        '      }\r\n'
        '      Start-Sleep -Seconds 1\r\n'
        '    }\r\n'
        '    if (\$updated) {\r\n'
        '      Start-Sleep -Seconds 4\r\n'
        '    } else {\r\n'
        '      Start-Sleep -Seconds 3\r\n'
        '    }\r\n'
        '  } else {\r\n'
        '    \$proc = Start-Process -FilePath \$exePath -PassThru -ErrorAction Stop\r\n'
        '    if (\$proc) {\r\n'
        '      try { Wait-Process -Id \$proc.Id -Timeout 30 -ErrorAction SilentlyContinue } catch {}\r\n'
        '    }\r\n'
        '    Start-Sleep -Seconds 6\r\n'
        '  }\r\n'
        '} catch {\r\n'
        '  \$shouldRelaunch = \$true\r\n'
        '} finally {\r\n'
        '  for (\$i = 0; \$i -lt 6; \$i++) {\r\n'
        '    if (-not (Test-Path -LiteralPath \$exePath)) { break }\r\n'
        '    Remove-Item -LiteralPath \$exePath -Force -ErrorAction SilentlyContinue\r\n'
        '    if (Test-Path -LiteralPath \$exePath) { Start-Sleep -Seconds 2 }\r\n'
        '  }\r\n'
        '  if (\$isInstalled -and \$env:LOCALAPPDATA) {\r\n'
        '    \$unpackDir = Join-Path \$env:LOCALAPPDATA \'RustDesk\'\r\n'
        '    if ((Test-Path -LiteralPath \$unpackDir) -and (-not \$relaunchPath.StartsWith(\$unpackDir, [System.StringComparison]::OrdinalIgnoreCase))) {\r\n'
        '      Remove-Item -LiteralPath \$unpackDir -Recurse -Force -ErrorAction SilentlyContinue\r\n'
        '    }\r\n'
        '  }\r\n'
        '  if (\$shouldRelaunch -and (Test-Path -LiteralPath \$relaunchPath)) {\r\n'
        '    try { Start-Process -FilePath \$relaunchPath -ErrorAction SilentlyContinue } catch {}\r\n'
        '  }\r\n'
        '  Remove-Item -LiteralPath \$PSCommandPath -Force -ErrorAction SilentlyContinue\r\n'
        '}\r\n';

    await File(scriptPath).writeAsString(scriptContent, flush: true);
    showToast(
        'Đang mở xác nhận UAC để cài đè bản mới (sẽ tự mở lại & xóa file tạm)...');
    try {
      await rustDeskWinManager.closeAllSubWindows();
    } catch (_) {}

    final sysRoot = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final conhostCandidate = p.join(sysRoot, 'System32', 'conhost.exe');
    final psCandidate = p.join(
      sysRoot,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    );
    final psExe = await File(psCandidate).exists() ? psCandidate : 'powershell.exe';
    final psArgs = <String>[
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      scriptPath,
    ];

    if (await File(conhostCandidate).exists()) {
      await Process.start(
        conhostCandidate,
        ['--headless', psExe, ...psArgs],
        mode: ProcessStartMode.detached,
        runInShell: false,
      );
    } else {
      final vbsPath = p.join(otaDir.path, 'launch_ota_update.vbs');
      final vbsPs = psExe.replaceAll('"', '""');
      final vbsScript = scriptPath.replaceAll('"', '""');
      final vbsContent =
          'Set sh = CreateObject("WScript.Shell")\r\n'
          'sh.Run """$vbsPs"" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File ""$vbsScript""", 0, False\r\n'
          'CreateObject("Scripting.FileSystemObject").DeleteFile WScript.ScriptFullName, True\r\n';
      await File(vbsPath).writeAsString(vbsContent, flush: true);
      final wscriptCandidate = p.join(sysRoot, 'System32', 'wscript.exe');
      final wscriptExe =
          await File(wscriptCandidate).exists() ? wscriptCandidate : 'wscript.exe';
      await Process.start(
        wscriptExe,
        ['//B', '//Nologo', vbsPath],
        mode: ProcessStartMode.detached,
        runInShell: false,
      );
    }
    await Future.delayed(const Duration(milliseconds: 300));
    exit(0);
  }
}
