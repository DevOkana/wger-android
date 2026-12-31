// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wger/features/health/providers/health_importer.dart';
import 'package:wger/features/measurements/models/measurement_category.dart';
import 'package:wger/features/measurements/models/measurement_entry.dart';
import 'package:wger/features/measurements/providers/measurement_repository.dart';

const _channel = MethodChannel('de.wger.flutter/samsung-health');
const _enabledKey = 'samsungHealthEnabled';
const _origin = 'com.sec.android.app.shealth';
final _logger = Logger('SamsungHealth');

final samsungHealthStatus = ValueNotifier<String>('');
bool get supportsSamsungHealth => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// One daily value Samsung Health has and Health Connect does not import: the
/// category it is stored under and the factor from Samsung's unit to [unit].
class SamsungMetric {
  const SamsungMetric(this.name, this.unit, [this.factor = 1]);

  final String name;
  final String unit;
  final double factor;
}

/// By the keys the Kotlin side answers with. Weight, body fat, height, blood
/// pressure, heart rate, oxygen, sleep phases, steps, distance and active
/// energy are left out: they already arrive through Health Connect.
const samsungMetrics = {
  'water': SamsungMetric('Agua', 'ml'),
  'nutritionCalories': SamsungMetric('Calorías ingeridas', 'kcal'),
  'protein': SamsungMetric('Proteínas', 'g'),
  'carbohydrate': SamsungMetric('Carbohidratos', 'g'),
  'sugar': SamsungMetric('Azúcares', 'g'),
  'fiber': SamsungMetric('Fibra', 'g'),
  'fat': SamsungMetric('Grasas', 'g'),
  'saturatedFat': SamsungMetric('Grasas saturadas', 'g'),
  'monounsaturatedFat': SamsungMetric('Grasas monoinsaturadas', 'g'),
  'polyunsaturatedFat': SamsungMetric('Grasas poliinsaturadas', 'g'),
  'transFat': SamsungMetric('Grasas trans', 'g'),
  'cholesterol': SamsungMetric('Colesterol ingerido', 'mg'),
  'sodium': SamsungMetric('Sodio', 'mg'),
  'potassium': SamsungMetric('Potasio', 'mg'),
  'calcium': SamsungMetric('Calcio', 'mg'),
  'iron': SamsungMetric('Hierro', 'mg'),
  'vitaminA': SamsungMetric('Vitamina A', 'µg'),
  'vitaminC': SamsungMetric('Vitamina C', 'mg'),
  'totalCalories': SamsungMetric('Calorías totales quemadas', 'kcal'),
  'activeTime': SamsungMetric('Tiempo activo', 'min'),
  'floors': SamsungMetric('Plantas subidas', 'plantas'),
  'exerciseTime': SamsungMetric('Tiempo de ejercicio', 'min'),
  'exerciseCalories': SamsungMetric('Calorías en ejercicio', 'kcal'),
  'skeletalMuscleMass': SamsungMetric('Masa muscular esquelética', 'kg'),
  'bodyFatMass': SamsungMetric('Masa grasa', 'kg'),
  'fatFreeMass': SamsungMetric('Masa libre de grasa', 'kg'),
  'bodyWater': SamsungMetric('Agua corporal', 'l'),
  'basalMetabolicRate': SamsungMetric('Metabolismo basal', 'kcal'),
  'bodyMassIndex': SamsungMetric('Índice de masa corporal', 'kg/m²'),
  // Samsung reports mmol/L
  'bloodGlucose': SamsungMetric('Glucosa en sangre', 'mg/dL', 18.0182),
  'bodyTemperature': SamsungMetric('Temperatura corporal', '°C'),
  'skinTemperature': SamsungMetric('Temperatura de la piel', '°C'),
  'sleepScore': SamsungMetric('Puntuación de sueño', 'puntos'),
  'energyScore': SamsungMetric('Puntuación de energía', 'puntos'),
};

/// The write that brings [day] of [category] to [value], null when it already
/// is there. Throws a [StateError] when the day holds a reading that did not
/// come from here, which is left alone.
MeasurementEntry? samsungChange({
  required String category,
  required DateTime day,
  required num value,
  required SamsungMetric metric,
  required String key,
  required List<MeasurementEntry> rows,
}) {
  final converted = value * metric.factor;
  if (!converted.isFinite) {
    throw const FormatException();
  }
  final rounded = (converted * 100).round() / 100;
  if (rounded <= 0 || rounded > measurementSchemaMaxValue) {
    throw const FormatException();
  }
  final externalId = dailyAggregateExternalId(category, day);
  final existing = rows
      .where(
        (r) =>
            r.externalId == externalId ||
            (r.date.year == day.year && r.date.month == day.month && r.date.day == day.day),
      )
      .toList();
  if (existing.isNotEmpty) {
    final old = existing.first;
    if (existing.length > 1 ||
        old.externalId != externalId ||
        old.extraData?['origin'] != _origin) {
      throw StateError('Another reading holds this day');
    }
    return old.value == rounded ? null : old.copyWith(value: rounded);
  }
  return MeasurementEntry(
    categoryId: category,
    date: day,
    value: rounded,
    notes: '',
    source: measurementSourceUser,
    externalId: externalId,
    extraData: {'unit': metric.unit, 'origin': _origin, 'record_type': key},
  );
}

Future<MeasurementCategory?> _findCategory(MeasurementRepository repo, SamsungMetric metric) async {
  for (final c in await repo.getCategoriesOnce()) {
    if (c.metricType == MetricType.custom &&
        c.parentId == null &&
        c.name.trim().toLowerCase() == metric.name.toLowerCase() &&
        c.unit.trim().toLowerCase() == metric.unit.toLowerCase()) {
      return c;
    }
  }
  return null;
}

/// Stores the days of one metric, creating its category with the first value.
/// Returns how many days were written and how many were left to the user.
Future<({int written, int kept})> importSamsungMetric(
  MeasurementRepository repo,
  String key,
  Map<DateTime, num> days,
) async {
  final metric = samsungMetrics[key]!;
  if (days.isEmpty) {
    return (written: 0, kept: 0);
  }
  var category = await _findCategory(repo, metric);
  if (category == null) {
    await repo.addLocalDriftCategory(MeasurementCategory(name: metric.name, unit: metric.unit));
    category = (await _findCategory(repo, metric))!;
  }
  final rows = await repo.watchEntries(category.id!, limit: 10000).first;
  var written = 0;
  var kept = 0;
  for (final MapEntry(key: day, :value) in days.entries) {
    try {
      final change = samsungChange(
        category: category.id!,
        day: day,
        value: value,
        metric: metric,
        key: key,
        rows: rows,
      );
      if (change == null) {
        continue;
      }
      await (change.id == null ? repo.addLocalDrift(change) : repo.updateLocalDrift(change));
      written++;
    } on StateError {
      kept++;
    } on FormatException {
      _logger.warning('Ignoring an impossible value for $key');
    }
  }
  return (written: written, kept: kept);
}

/// What the user can do about an error of the Kotlin side.
String samsungErrorMessage(String code) => switch (code) {
  'no-permission' =>
    'Sin permisos. Vuelve a activarlo y marca los datos en la pantalla de Samsung Health.',
  // The caller is not registered with Samsung, so only the developer mode lets it in
  'samsung-1002' || 'samsung-2003' || 'samsung-2004' =>
    'Samsung Health no autoriza esta app. En Samsung Health: Ajustes › Acerca de Samsung Health, '
        'toca 10 veces la versión y activa «Developer Mode for Data Read».',
  'samsung-2000' => 'Falta el permiso de Samsung Health. Desactívalo y vuelve a activarlo.',
  'samsung-2005' => 'Samsung Health no permite leer cuentas infantiles.',
  'samsung-3000' => 'Instala Samsung Health.',
  'samsung-3001' => 'Actualiza Samsung Health.',
  'samsung-3002' => 'Samsung Health está desactivado en los ajustes de Android.',
  'samsung-3003' => 'Abre Samsung Health y completa su configuración inicial.',
  'no-sdk' => 'Esta versión se compiló sin el SDK de Samsung.',
  _ => 'No se pudo leer Samsung Health ($code).',
};

Future<bool> samsungHealthEnabled() async =>
    await SharedPreferencesAsync().getBool(_enabledKey) ?? false;

/// For a change of account: the choice belongs to the one that made it
Future<void> clearSamsungHealth() async {
  await SharedPreferencesAsync().remove(_enabledKey);
  samsungHealthStatus.value = '';
}

/// Whether the import is switched on, null where Samsung Health does not exist
final samsungHealthEnabledProvider = FutureProvider.autoDispose<bool?>(
  (ref) async => supportsSamsungHealth ? await samsungHealthEnabled() : null,
);

bool _busy = false;

/// Reads the last week, or the last month when [enable] switches it on, which
/// is also the only time Samsung's permission dialog may show.
Future<void> syncSamsungHealth(MeasurementRepository repo, {bool? enable}) async {
  if (!supportsSamsungHealth || _busy) {
    return;
  }
  _busy = true;
  try {
    if (enable == false) {
      await clearSamsungHealth();
      return;
    }
    if (enable != true && !await samsungHealthEnabled()) {
      return;
    }
    samsungHealthStatus.value = 'Consultando Samsung Health…';
    final answer = await _channel.invokeMapMethod<String, dynamic>('read', {
      'request': enable == true,
      'days': enable == true ? 30 : 7,
    });
    if (enable == true) {
      await SharedPreferencesAsync().setBool(_enabledKey, true);
    }
    final values = (answer!['values'] as Map).cast<String, Map>();
    var metrics = 0;
    var written = 0;
    var kept = 0;
    for (final key in samsungMetrics.keys) {
      final days = {
        for (final MapEntry(key: day, :value) in (values[key] ?? const {}).entries)
          DateTime.parse(day as String): value as num,
      };
      final result = await importSamsungMetric(repo, key, days);
      metrics += days.isEmpty ? 0 : 1;
      written += result.written;
      kept += result.kept;
    }
    final denied = (answer['denied'] as List).length;
    final failed = (answer['failed'] as List).join(', ');
    samsungHealthStatus.value = [
      if (metrics == 0)
        'Sin datos recientes.'
      else
        '$metrics datos leídos, $written días guardados.',
      if (kept > 0) '$kept días con registros tuyos, sin tocar.',
      if (denied > 0) '$denied permisos sin conceder.',
      if (failed.isNotEmpty) 'No se pudo leer: $failed.',
    ].join(' ');
  } on PlatformException catch (e) {
    _logger.warning('Samsung Health: ${e.code} ${e.message}');
    samsungHealthStatus.value = samsungErrorMessage(e.code);
  } catch (e, s) {
    _logger.warning('Importing from Samsung Health failed', e, s);
    samsungHealthStatus.value = 'No se pudieron guardar los datos de Samsung Health.';
  } finally {
    _busy = false;
  }
}
