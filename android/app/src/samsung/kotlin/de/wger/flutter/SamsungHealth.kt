// SPDX-License-Identifier: AGPL-3.0-or-later
package de.wger.flutter

import android.os.Build
import android.util.Log
import androidx.lifecycle.lifecycleScope
import com.samsung.android.sdk.health.data.HealthDataService
import com.samsung.android.sdk.health.data.HealthDataStore
import com.samsung.android.sdk.health.data.data.Field
import com.samsung.android.sdk.health.data.data.HealthDataPoint
import com.samsung.android.sdk.health.data.error.HealthDataException
import com.samsung.android.sdk.health.data.error.ResolvablePlatformException
import com.samsung.android.sdk.health.data.permission.AccessType
import com.samsung.android.sdk.health.data.permission.Permission
import com.samsung.android.sdk.health.data.request.AggregateRequest
import com.samsung.android.sdk.health.data.request.DataType
import com.samsung.android.sdk.health.data.request.DataTypes
import com.samsung.android.sdk.health.data.request.LocalDateFilter
import com.samsung.android.sdk.health.data.request.LocalTimeFilter
import com.samsung.android.sdk.health.data.request.ReadDataRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

private const val TAG = "SamsungHealth"

/** Every type read here, i.e. what Samsung Health asks the user for. */
private val types: Map<String, DataType> = mapOf(
    "water" to DataTypes.WATER_INTAKE,
    "nutrition" to DataTypes.NUTRITION,
    "activity" to DataTypes.ACTIVITY_SUMMARY,
    "floors" to DataTypes.FLOORS_CLIMBED,
    "exercise" to DataTypes.EXERCISE,
    "body" to DataTypes.BODY_COMPOSITION,
    "glucose" to DataTypes.BLOOD_GLUCOSE,
    "bodyTemperature" to DataTypes.BODY_TEMPERATURE,
    "skinTemperature" to DataTypes.SKIN_TEMPERATURE,
    "energyScore" to DataTypes.ENERGY_SCORE,
    "sleep" to DataTypes.SLEEP,
)

private val nutrients: Map<String, Field<Float>> = mapOf(
    "protein" to DataType.NutritionType.PROTEIN,
    "carbohydrate" to DataType.NutritionType.CARBOHYDRATE,
    "sugar" to DataType.NutritionType.SUGAR,
    "fiber" to DataType.NutritionType.DIETARY_FIBER,
    "fat" to DataType.NutritionType.TOTAL_FAT,
    "saturatedFat" to DataType.NutritionType.SATURATED_FAT,
    "monounsaturatedFat" to DataType.NutritionType.MONOSATURATED_FAT,
    "polyunsaturatedFat" to DataType.NutritionType.POLYSATURATED_FAT,
    "transFat" to DataType.NutritionType.TRANS_FAT,
    "cholesterol" to DataType.NutritionType.CHOLESTEROL,
    "sodium" to DataType.NutritionType.SODIUM,
    "potassium" to DataType.NutritionType.POTASSIUM,
    "calcium" to DataType.NutritionType.CALCIUM,
    "iron" to DataType.NutritionType.IRON,
    "vitaminA" to DataType.NutritionType.VITAMIN_A,
    "vitaminC" to DataType.NutritionType.VITAMIN_C,
)

private val bodyFields: Map<String, Field<out Number>> = mapOf(
    "skeletalMuscleMass" to DataType.BodyCompositionType.SKELETAL_MUSCLE_MASS,
    "bodyFatMass" to DataType.BodyCompositionType.BODY_FAT_MASS,
    "fatFreeMass" to DataType.BodyCompositionType.FAT_FREE_MASS,
    "bodyWater" to DataType.BodyCompositionType.TOTAL_BODY_WATER,
    "basalMetabolicRate" to DataType.BodyCompositionType.BASAL_METABOLIC_RATE,
    "bodyMassIndex" to DataType.BodyCompositionType.BODY_MASS_INDEX,
)

/**
 * Method `read` {request, days}: metric key -> local day -> value, in the unit
 * lib/features/health/providers/samsung_health.dart documents. Types that are
 * not granted or fail are listed instead, so one never costs the others.
 */
internal fun MainActivity.bindSamsungHealth(messenger: BinaryMessenger) {
    MethodChannel(messenger, "de.wger.flutter/samsung-health").setMethodCallHandler { call, result ->
        if (call.method != "read") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        if (Build.VERSION.SDK_INT < 29) {
            result.error("android-version", null, null)
            return@setMethodCallHandler
        }
        val request = call.argument<Boolean>("request") == true
        val days = call.argument<Int>("days") ?: 7
        lifecycleScope.launch {
            try {
                val store = HealthDataService.getStore(applicationContext)
                val wanted = types.values.map { Permission.of(it, AccessType.READ) }.toSet()
                var granted = store.getGrantedPermissions(wanted)
                if (request && !granted.containsAll(wanted)) {
                    store.requestPermissions(wanted, this@bindSamsungHealth)
                    granted = store.getGrantedPermissions(wanted)
                }
                if (granted.isEmpty()) {
                    result.error("no-permission", null, null)
                    return@launch
                }
                val values = mutableMapOf<String, MutableMap<String, Double>>()
                val failed = mutableListOf<String>()
                val denied = mutableListOf<String>()
                for ((name, type) in types) {
                    if (Permission.of(type, AccessType.READ) !in granted) {
                        denied += name
                        continue
                    }
                    try {
                        withTimeout(30_000) { SamsungReader(store, days).read(name) }
                            .forEach { (key, perDay) -> values[key] = perDay }
                    } catch (e: Exception) {
                        // A timeout is a CancellationException too, a cancelled scope is not ours to report
                        if (e is CancellationException && e !is TimeoutCancellationException) throw e
                        Log.w(TAG, "Reading $name failed", e)
                        failed += name
                    }
                }
                result.success(mapOf("values" to values, "denied" to denied, "failed" to failed))
            } catch (e: CancellationException) {
                throw e
            } catch (e: ResolvablePlatformException) {
                // Not installed, outdated, disabled or never opened: Samsung's own screen fixes it
                Log.w(TAG, "Samsung Health needs attention", e)
                if (request && e.hasResolution) e.resolve(this@bindSamsungHealth)
                result.error("samsung-${e.errorCode}", e.errorMessage, null)
            } catch (e: HealthDataException) {
                Log.w(TAG, "Samsung Health refused", e)
                result.error("samsung-${e.errorCode}", e.errorMessage, null)
            } catch (e: Exception) {
                Log.w(TAG, "Samsung Health failed", e)
                result.error("unknown", e.toString(), null)
            }
        }
    }
}

private class SamsungReader(private val store: HealthDataStore, days: Int) {
    private val today = LocalDate.now()
    private val first = today.minusDays(days - 1L)
    private val allDays = (0L until days).map { first.plusDays(it) }
    private val range = LocalTimeFilter.of(first.atStartOfDay(), today.plusDays(1).atStartOfDay())

    suspend fun read(name: String): Map<String, MutableMap<String, Double>> = when (name) {
        "water" -> mapOf("water" to daily { day ->
            single(DataType.WaterIntakeType.TOTAL.requestBuilder.setLocalTimeFilter(day).build())
        })
        "floors" -> mapOf("floors" to daily { day ->
            single(DataType.FloorsClimbedType.TOTAL.requestBuilder.setLocalTimeFilter(day).build())
        })
        "activity" -> mapOf(
            "totalCalories" to daily { day ->
                single(DataType.ActivitySummaryType.TOTAL_CALORIES_BURNED.requestBuilder.setLocalTimeFilter(day).build())
            },
            "activeTime" to daily { day ->
                single(DataType.ActivitySummaryType.TOTAL_ACTIVE_TIME.requestBuilder.setLocalTimeFilter(day).build())
            },
        )
        "exercise" -> mapOf(
            "exerciseCalories" to daily { day ->
                single(DataType.ExerciseType.TOTAL_CALORIES.requestBuilder.setLocalTimeFilter(day).build())
            },
            "exerciseTime" to daily { day ->
                val date = day.startTime!!.toLocalDate()
                single(
                    DataType.ExerciseType.TOTAL_DURATION.requestBuilder
                        .setLocalDateFilter(LocalDateFilter.of(date, date.plusDays(1))).build(),
                )
            },
        )
        "nutrition" -> {
            val points = points(DataTypes.NUTRITION.readDataRequestBuilder)
            mapOf("nutritionCalories" to daily { day ->
                single(DataType.NutritionType.TOTAL_CALORIES.requestBuilder.setLocalTimeFilter(day).build())
            }) + nutrients.mapValues { (_, field) -> points.perDay(field) { it.sum() } }
        }
        "body" -> {
            val points = points(DataTypes.BODY_COMPOSITION.readDataRequestBuilder)
            bodyFields.mapValues { (_, field) -> points.perDay(field) { it.last() } }
        }
        "glucose" -> points(DataTypes.BLOOD_GLUCOSE.readDataRequestBuilder).let {
            mapOf("bloodGlucose" to it.perDay(DataType.BloodGlucoseType.GLUCOSE_LEVEL) { v -> v.average() })
        }
        "bodyTemperature" -> points(DataTypes.BODY_TEMPERATURE.readDataRequestBuilder).let {
            mapOf("bodyTemperature" to it.perDay(DataType.BodyTemperatureType.BODY_TEMPERATURE) { v -> v.max() })
        }
        "skinTemperature" -> points(DataTypes.SKIN_TEMPERATURE.readDataRequestBuilder).let {
            mapOf("skinTemperature" to it.perDay(DataType.SkinTemperatureType.SKIN_TEMPERATURE) { v -> v.average() })
        }
        "sleep" -> points(DataTypes.SLEEP.readDataRequestBuilder).let {
            // Belongs to the day the user woke up; a nap has its own, lower score
            mapOf("sleepScore" to it.perDay(DataType.SleepType.SLEEP_SCORE) { v -> v.max() })
        }
        "energyScore" -> {
            val perDay = mutableMapOf<String, Double>()
            var token: String? = null
            do {
                val builder = DataTypes.ENERGY_SCORE.readDataRequestBuilder
                    .setLocalDateFilter(LocalDateFilter.of(first, today.plusDays(1)))
                token?.let { builder.setPageToken(it) }
                val page = store.readData(builder.build())
                for (point in page.dataList) {
                    val score = point.getValue(DataType.EnergyScoreType.ENERGY_SCORE) ?: continue
                    perDay[point.localDay(point.startTime)] = score.toDouble()
                }
                token = page.pageToken
            } while (token != null)
            mapOf("energyScore" to perDay)
        }
        else -> error("Unknown type $name")
    }

    private suspend fun daily(total: suspend (LocalTimeFilter) -> Double?): MutableMap<String, Double> {
        val perDay = mutableMapOf<String, Double>()
        for (day in allDays) {
            val value = total(LocalTimeFilter.of(day.atStartOfDay(), day.plusDays(1).atStartOfDay()))
            if (value != null && value.isFinite() && value > 0) perDay[day.toString()] = value
        }
        return perDay
    }

    /** The one total of an ungrouped aggregate; durations in minutes. */
    private suspend fun <T : Any> single(request: AggregateRequest<T>): Double? {
        val response = store.aggregateData(request)
        check(response.pageToken == null && response.dataList.size <= 1)
        return when (val value: Any? = response.dataList.singleOrNull()?.value) {
            null -> null
            is Duration -> value.toMillis() / 60_000.0
            is Number -> value.toDouble()
            else -> error("Unexpected ${value.javaClass}")
        }
    }

    private suspend fun points(newBuilder: ReadDataRequest.DualTimeBuilder<HealthDataPoint>): List<HealthDataPoint> {
        val all = mutableListOf<HealthDataPoint>()
        var token: String? = null
        do {
            val builder = newBuilder.setLocalTimeFilter(range)
            token?.let { builder.setPageToken(it) }
            val page = store.readData(builder.build())
            all += page.dataList
            token = page.pageToken
        } while (token != null)
        return all.sortedBy { it.startTime }
    }

    /** The day where the reading was taken, whatever zone the phone is in now. */
    private fun HealthDataPoint.localDay(time: Instant): String =
        time.atZone(zoneOffset ?: ZoneId.systemDefault()).toLocalDate().toString()

    private fun List<HealthDataPoint>.perDay(
        field: Field<out Number>,
        reduce: (List<Double>) -> Double,
    ): MutableMap<String, Double> = this
        .mapNotNull { point ->
            val value = point.getValue(field)?.toDouble()
            if (value == null || !value.isFinite() || value <= 0) return@mapNotNull null
            point.localDay(point.endTime ?: point.startTime) to value
        }
        .groupBy({ it.first }, { it.second })
        .mapValuesTo(mutableMapOf()) { (_, values) -> reduce(values) }
}
