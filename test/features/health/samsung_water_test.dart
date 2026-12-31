// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_test/flutter_test.dart';
import 'package:wger/features/health/providers/samsung_water.dart';

void main() {
  const cat = 'eeb74a3d-cc8f-48fa-89dc-9c720a842721';
  final day = DateTime(2026, 12, 24);
  test('Same day replaces the total without summing it', () {
    final first = waterChange(cat, day, 250, [])!.copyWith(id: 'one');
    expect(first.source, 'user');
    expect(waterChange(cat, day, 250, [first]), isNull);
    final edit = waterChange(cat, day, 500, [first])!;
    expect(edit.id, 'one');
    expect(edit.value, 500);
    expect(edit.externalId, first.externalId);
    expect(
      waterChange(cat, DateTime(2026, 12, 25), 250, [edit])!.externalId,
      isNot(first.externalId),
    );
  });
  test('Manual and conflicting readings are preserved', () {
    final one = waterChange(cat, day, 250, [])!;
    expect(() => waterChange(cat, day, 500, [one.copyWith(extraData: null)]), throwsStateError);
    expect(() => waterChange(cat, day, 500, [one, one]), throwsStateError);
  });
  test('Invalid measurements never create a row', () {
    for (final value in [-1, 0, double.nan, double.infinity, 1000000]) {
      expect(() => waterChange(cat, day, value, []), throwsFormatException);
    }
  });
}
