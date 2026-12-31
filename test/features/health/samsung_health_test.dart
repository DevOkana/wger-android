// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wger/database/powersync/database.dart';
import 'package:wger/features/health/providers/samsung_health.dart';
import 'package:wger/features/measurements/models/measurement_category.dart';
import 'package:wger/features/measurements/models/measurement_entry.dart';
import 'package:wger/features/measurements/providers/measurement_repository.dart';

import '../../helpers/in_memory_drift.dart';

void main() {
  const cat = 'eeb74a3d-cc8f-48fa-89dc-9c720a842721';
  final day = DateTime(2026, 12, 24);

  MeasurementEntry? change(num value, List<MeasurementEntry> rows, {DateTime? on}) => samsungChange(
    category: cat,
    day: on ?? day,
    value: value,
    metric: samsungMetrics['water']!,
    key: 'water',
    rows: rows,
  );

  test('Same day replaces the total without summing it', () {
    final first = change(250, [])!.copyWith(id: 'one');
    expect(first.source, 'user');
    expect(change(250, [first]), isNull);
    final edit = change(500, [first])!;
    expect(edit.id, 'one');
    expect(edit.value, 500);
    expect(edit.externalId, first.externalId);
    expect(change(250, [edit], on: DateTime(2026, 12, 25))!.externalId, isNot(first.externalId));
  });

  test('Manual and conflicting readings are preserved', () {
    final one = change(250, [])!;
    expect(() => change(500, [one.copyWith(extraData: null)]), throwsStateError);
    expect(() => change(500, [one, one]), throwsStateError);
  });

  test('Invalid measurements never create a row', () {
    for (final value in [-1, 0, double.nan, double.infinity, 1000000]) {
      expect(() => change(value, []), throwsFormatException);
    }
  });

  test('Every metric fits the server columns and has its own category', () {
    for (final metric in samsungMetrics.values) {
      expect(metric.name.length, lessThanOrEqualTo(MeasurementCategory.maxNameChars));
      expect(metric.unit.length, lessThanOrEqualTo(MeasurementCategory.maxUnitChars));
    }
    expect(samsungMetrics.values.map((m) => m.name).toSet().length, samsungMetrics.length);
  });

  test('The Kotlin side answers with exactly the known metrics', () {
    final kotlin = File(
      'android/app/src/samsung/kotlin/de/wger/flutter/SamsungHealth.kt',
    ).readAsStringSync();
    for (final key in samsungMetrics.keys) {
      expect(kotlin, contains('"$key" to '), reason: key);
    }
  });

  test('The developer mode is explained when Samsung refuses the app', () {
    expect(samsungErrorMessage('samsung-2003'), contains('Developer Mode for Data Read'));
    expect(samsungErrorMessage('samsung-9003'), contains('samsung-9003'));
  });

  group('importSamsungMetric', () {
    late DriftPowersyncDatabase db;
    late MeasurementRepository repo;

    setUp(() async {
      db = await openTestDatabase();
      repo = MeasurementRepository(db);
    });
    tearDown(() => db.close());

    test('creates the category once, with the first value', () async {
      await importSamsungMetric(repo, 'protein', {});
      expect(await repo.getCategoriesOnce(), isEmpty);

      expect((await importSamsungMetric(repo, 'protein', {day: 80.123})).written, 1);
      expect((await importSamsungMetric(repo, 'protein', {day: 80.123})).written, 0);
      expect((await importSamsungMetric(repo, 'protein', {day: 95})).written, 1);

      final category = (await repo.getCategoriesOnce()).single;
      expect((category.name, category.unit), ('Proteínas', 'g'));
      final rows = await repo.watchEntries(category.id!, limit: 10).first;
      expect(rows.single.value, 95);
    });

    test('uses the category the user already has and keeps manual days', () async {
      await repo.addLocalDriftCategory(MeasurementCategory(id: cat, name: 'agua', unit: 'ml'));
      await repo.addLocalDrift(
        MeasurementEntry(categoryId: cat, date: day, value: 300, notes: ''),
      );

      final result = await importSamsungMetric(repo, 'water', {
        day: 1500,
        DateTime(2026, 12, 25): 2000,
      });

      expect((result.written, result.kept), (1, 1));
      expect((await repo.getCategoriesOnce()).single.id, cat);
      final rows = await repo.watchEntries(cat, limit: 10).first;
      expect(rows.map((r) => r.value).toSet(), {300, 2000});
    });

    test('converts blood glucose to mg/dL', () async {
      await importSamsungMetric(repo, 'bloodGlucose', {day: 5.5});
      final category = (await repo.getCategoriesOnce()).single;
      final rows = await repo.watchEntries(category.id!, limit: 10).first;
      expect(rows.single.value, closeTo(99.1, 0.01));
    });
  });
}
