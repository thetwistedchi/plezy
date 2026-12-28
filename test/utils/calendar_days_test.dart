import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/utils/calendar_days.dart';

void main() {
  test('counts dates, whatever the time of day', () {
    expect(calendarDaysBetween(DateTime(2026, 1, 1, 23, 59), DateTime(2026, 1, 2)), 1);
    expect(calendarDaysBetween(DateTime(2026, 1, 1), DateTime(2026, 1, 1, 23, 59)), 0);
    expect(calendarDaysBetween(DateTime(2026, 1, 2), DateTime(2026, 1, 1, 23)), -1);
  });

  test('no day is lost or gained where the clocks change', () {
    // March and October/November hold the changes in Europe and the US; the
    // expectation is the same in every time zone.
    for (final month in [3, 10, 11]) {
      final start = DateTime(2026, month);
      for (var i = 0; i < 40; i++) {
        final day = DateTime(2026, month, 1 + i);
        expect(calendarDaysBetween(start, day), i);
        expect(calendarDaysBetween(day, DateTime(2026, month, 2 + i)), 1);
      }
    }
  });
}
