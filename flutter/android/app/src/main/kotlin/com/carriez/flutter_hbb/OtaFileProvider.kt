package com.carriez.flutter_hbb

import androidx.core.content.FileProvider

/**
 * Dedicated FileProvider subclass for in-app OTA APK installation to prevent
 * manifest merger conflicts with plugins declaring androidx.core.content.FileProvider.
 */
class OtaFileProvider : FileProvider()
