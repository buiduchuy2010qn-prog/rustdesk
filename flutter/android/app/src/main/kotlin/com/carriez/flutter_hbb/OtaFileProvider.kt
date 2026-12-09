// SPDX-License-Identifier: AGPL-3.0-or-later
// Modified Fork Component for RustDesk (https://github.com/buiduchuy2010qn-prog/rustdesk)
// Upstream Project: RustDesk (https://github.com/rustdesk/rustdesk)
// Original Copyright © Purslane Tech Pte. Ltd. and RustDesk Contributors
// Fork Modifications Copyright © 2026 buiduchuy2010qn-prog (modified 2026-12-09)
// Licensed under the GNU Affero General Public License v3.0 (see LICENCE).

package com.carriez.flutter_hbb

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider subclass for in-app OTA APK installation to prevent
 * manifest merger conflicts with plugins declaring androidx.core.content.FileProvider.
 */
class OtaFileProvider : FileProvider()
