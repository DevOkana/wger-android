// SPDX-License-Identifier: AGPL-3.0-or-later
package de.wger.flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Used when the Samsung SDK, which cannot be redistributed, is not in libs/
internal fun MainActivity.bindWater(messenger: BinaryMessenger) {
    MethodChannel(messenger, "de.wger.flutter/samsung-water").setMethodCallHandler { _, result ->
        result.error("Compilado sin el SDK de Samsung", null, null)
    }
}
