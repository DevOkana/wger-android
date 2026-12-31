// SPDX-License-Identifier: AGPL-3.0-or-later
package de.wger.flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Used when the Samsung SDK, which cannot be redistributed, is not in libs/
internal fun MainActivity.bindSamsungHealth(messenger: BinaryMessenger) {
    MethodChannel(messenger, "de.wger.flutter/samsung-health").setMethodCallHandler { _, result ->
        result.error("no-sdk", null, null)
    }
}
