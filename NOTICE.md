# Copyright, Attribution & Modification Notice (GNU AGPL-3.0)

This repository (`buiduchuy2010qn-prog/rustdesk`) is a **modified fork** of the open-source **RustDesk** project.

## Original Project & Copyright
- **Upstream Project:** RustDesk — https://github.com/rustdesk/rustdesk
- **Official Website:** https://rustdesk.com
- **Original Copyright:** Copyright © Purslane Tech Pte. Ltd. and RustDesk Contributors
- **License:** GNU Affero General Public License v3.0 (**GNU AGPL-3.0**) — full license text is preserved unmodified in [`LICENCE`](LICENCE).

## Prominent Notice of Modifications (GNU AGPL-3.0, Section 5(a))
- **Fork Maintainer:** Bùi Đức Huy (`buiduchuy2010qn-prog`)
- **Corresponding Source:** https://github.com/buiduchuy2010qn-prog/rustdesk
- **Date of Modifications:** 2026-12-09 (and subsequent commits in git history)

Summary of modifications made in this fork:
1. **Rust Connection & 4G Latency Tuning (`src/client.rs`):**
   - Tightened relay fallback preference window (`RELAY_FALLBACK_DELAY_MS`), UDP NAT test grace, WebRTC ICE resend interval, progressive punch-hole deadlines, and direct-connect timeout caps when a relay server is available, with accompanying Rust unit tests.
2. **Android Host Control & Screen Capture Optimization (`flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/InputService.kt`, `MainService.kt`):**
   - Raised screen capture thread priority (`THREAD_PRIORITY_DISPLAY`), tuned `ImageReader` buffer depth, added screen wake on key input, fixed top-edge mouse-wheel scroll dead zones, bounded wheel scroll queue & 4G drag stroke durations, and mapped Android navigation/system keys.
3. **Device-Adaptive Desktop & Mobile Toolbars (`flutter/lib/desktop/widgets/remote_toolbar.dart`, `flutter/lib/mobile/pages/remote_page.dart`, `flutter/lib/common/widgets/remote_input.dart`):**
   - Added inline peer-aware quick action bars (Android vs. PC peers), 1-click 4G Low-Latency Mode toggles, 1-tap Touch/Trackpad mode switching, floating PC quick shortcut strip on mobile, and smoother 3-finger scrolling.
4. **GitHub Releases OTA Overwrite Updater with Auto-Cleanup (`flutter/lib/utils/github_ota_updater.dart`, `OtaFileProvider.kt`, `MainActivity.kt`, `AndroidManifest.xml`, `ota_file_paths.xml`, `home_page.dart`, `settings_page.dart`, `desktop_tab_page.dart`, `desktop_setting_page.dart`):**
   - Added in-app GitHub Releases update checker/downloader pointing to this fork's releases with overwrite installation and automatic deletion of downloaded `.apk` / `.exe` installer files.
5. **Cloud CI Workflow (`.github/workflows/custom-build.yml`):**
   - Added a focused GitHub Actions build workflow targeting Windows x64 and Android ARM64 releases.

## License Continuity & Disclaimer
- All original code and all modifications in this fork remain licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)** as provided in [`LICENCE`](LICENCE).
- This fork is an independent community build and is **not affiliated with, sponsored by, or endorsed by Purslane Tech Pte. Ltd. or the official RustDesk team**. All product names, logos, and trademarks are the property of their respective owners.
