import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/screens/settings/settings_search.dart';

void main() {
  test('finds settings by words of name or description', () {
    final results = SettingsSearch.find('subtitle');
    expect(results, isNotEmpty);
    expect(
      results.every((e) => '${e.title} ${e.subtitle ?? ''} ${e.screen.label}'.toLowerCase().contains('subtitle')),
      isTrue,
    );
  });

  test('every word must appear; nothing for nonsense', () {
    expect(SettingsSearch.find('zzqxw'), isEmpty);
    expect(SettingsSearch.find('   '), isEmpty);
  });
}
