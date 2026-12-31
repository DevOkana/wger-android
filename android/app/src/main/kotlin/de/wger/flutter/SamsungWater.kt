// SPDX-License-Identifier: AGPL-3.0-or-later
package de.wger.flutter

import android.os.Build
import androidx.lifecycle.lifecycleScope
import com.samsung.android.sdk.health.data.HealthDataService
import com.samsung.android.sdk.health.data.permission.AccessType
import com.samsung.android.sdk.health.data.permission.Permission
import com.samsung.android.sdk.health.data.request.DataType
import com.samsung.android.sdk.health.data.request.DataTypes
import com.samsung.android.sdk.health.data.request.LocalTimeFilter
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.LocalDate
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

internal fun MainActivity.bindWater(messenger: BinaryMessenger) {
    MethodChannel(messenger, "de.wger.flutter/samsung-water").setMethodCallHandler { call, result ->
        if (call.method != "read") {
            result.notImplemented()
        } else if (Build.VERSION.SDK_INT < 29) {
            result.error("Android 10+", null, null)
        } else {
            lifecycleScope.launch {
                try {
                    val store = HealthDataService.getStore(applicationContext)
                    val read = setOf(Permission.of(DataTypes.WATER_INTAKE, AccessType.READ))
                    if (!store.getGrantedPermissions(read).containsAll(read)) {
                        if (call.argument<Boolean>("request") != true ||
                            !store.requestPermissions(read, this@bindWater).containsAll(read)) {
                            result.error("Permiso de agua pendiente", null, null)
                            return@launch
                        }
                    }
                    val today = LocalDate.now()
                    val totals = linkedMapOf<String, Double>()
                    withTimeout(20000) {
                        for (ago in 0L..6L) {
                            val day = today.minusDays(ago)
                            val filter = LocalTimeFilter.of(day.atStartOfDay(), day.plusDays(1).atStartOfDay())
                            val request = DataType.WaterIntakeType.TOTAL.requestBuilder
                                .setLocalTimeFilter(filter).build()
                            val response = store.aggregateData(request)
                            check(response.pageToken == null && response.dataList.size <= 1)
                            val amount = response.dataList.singleOrNull()?.value ?: continue
                            check(amount.isFinite() && amount >= 0)
                            if (amount > 0) totals[day.toString()] = amount.toDouble()
                        }
                    }
                    result.success(totals)
                } catch (_: Exception) {
                    result.error("Lectura no disponible", null, null)
                }
            }
        }
    }
}
