// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wger/features/health/providers/health_importer.dart';
import 'package:wger/features/measurements/models/measurement_category.dart';
import 'package:wger/features/measurements/models/measurement_entry.dart';
import 'package:wger/features/measurements/providers/measurement_repository.dart';

const _channel = MethodChannel('de.wger.flutter/samsung-water');
final waterStatus = ValueNotifier<String>('Requiere la categoría Agua (ml).');
bool get supportsSamsungWater => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

MeasurementEntry? waterChange(String category, DateTime day, num ml, List<MeasurementEntry> rows) {
  if (!ml.isFinite || ml <= 0 || ml > 999999.99) {
    throw const FormatException();
  }
  final key = dailyAggregateExternalId(category, day);
  final existing = rows
      .where(
        (r) =>
            r.categoryId == category &&
            (r.externalId == key ||
                (r.date.year == day.year && r.date.month == day.month && r.date.day == day.day)),
      )
      .toList();
  final value = (ml * 100).round() / 100;
  if (value <= 0) {
    throw const FormatException();
  }
  if (existing.isNotEmpty) {
    final old = existing.single;
    if (old.externalId != key || old.extraData?['origin'] != 'com.sec.android.app.shealth') {
      throw StateError('Conflicto de origen');
    }
    return old.value == value ? null : old.copyWith(value: value);
  }
  return MeasurementEntry(
    categoryId: category,
    date: day,
    value: value,
    notes: '',
    source: measurementSourceUser,
    externalId: key,
    extraData: const {
      'unit': 'ml',
      'origin': 'com.sec.android.app.shealth',
      'record_type': 'WATER_INTAKE',
    },
  );
}

Future<String> _category(MeasurementRepository repo) async {
  final cats = await repo.getCategoriesOnce();
  return cats
      .singleWhere(
        (c) =>
            c.metricType == MetricType.custom &&
            c.name.trim().toLowerCase() == 'agua' &&
            c.unit.toLowerCase() == 'ml',
      )
      .id!;
}

Future<bool> waterEnabled(MeasurementRepository repo) async {
  try {
    final id = await _category(repo);
    return await SharedPreferencesAsync().getBool('samsung-water-$id') ?? false;
  } catch (_) {
    return false;
  }
}

/// Whether the import is switched on, null where Samsung Health does not exist
final samsungWaterEnabledProvider = FutureProvider.autoDispose<bool?>(
  (ref) async =>
      supportsSamsungWater ? await waterEnabled(ref.watch(measurementRepositoryProvider)) : null,
);

bool _busy = false;
Future<void> syncSamsungWater(MeasurementRepository repo, {bool? enable}) async {
  if (!supportsSamsungWater || _busy) {
    return;
  }
  _busy = true;
  try {
    final category = await _category(repo);
    final prefs = SharedPreferencesAsync();
    final key = 'samsung-water-$category';
    if (enable == false) {
      await prefs.remove(key);
      waterStatus.value = 'Desactivado';
      return;
    }
    if (enable != true && !((await prefs.getBool(key)) ?? false)) {
      return;
    }
    waterStatus.value = 'Consultando Samsung Health…';
    final totals = await _channel.invokeMapMethod<String, num>('read', {'request': enable == true});
    if (totals == null) {
      throw const FormatException();
    }
    if (category != await _category(repo)) {
      return;
    }
    if (enable == true) {
      await prefs.setBool(key, true);
    }
    final rows = await repo.watchEntries(category, limit: 10000).first;
    if (rows.length == 10000) {
      throw StateError('Límite de historial');
    }
    var conflicts = 0;
    final changes = <MeasurementEntry>[];
    for (final item in totals.entries) {
      final day = DateTime.parse(item.key);
      if (day.isAfter(DateTime.now()) || day.isUtc || day.hour != 0) {
        throw const FormatException();
      }
      try {
        final change = waterChange(category, day, item.value, rows);
        if (change != null) {
          changes.add(change);
        }
      } on StateError {
        conflicts++;
      }
    }
    for (final row in changes) {
      if (row.id == null) {
        await repo.addLocalDrift(row);
      } else {
        await repo.updateLocalDrift(row);
      }
    }
    waterStatus.value = totals.isEmpty
        ? 'Sin lecturas recientes'
        : 'Días leídos: ${totals.length} · Actualizados: ${changes.length} · Conflictos: $conflicts';
  } on PlatformException catch (e) {
    waterStatus.value = 'Samsung Health: ${e.code}';
  } on StateError {
    waterStatus.value = 'Comprueba Agua (ml) y posibles registros manuales.';
  } catch (_) {
    waterStatus.value = 'No se pudo importar agua.';
  } finally {
    _busy = false;
  }
}
