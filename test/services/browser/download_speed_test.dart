import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/download_speed.dart';

void main() {
  test('nothing until there are two readings', () {
    final speed = DownloadSpeed()..add(Duration.zero, 0);
    expect(speed.bytesPerSecond, isNull);
    speed.add(const Duration(seconds: 1), 1000);
    expect(speed.bytesPerSecond, isNull);
    speed.add(const Duration(seconds: 2), 2000);
    expect(speed.bytesPerSecond, 1000);
  });

  test('a burst does not move it, a stop brings it to zero', () {
    final speed = DownloadSpeed();
    var bytes = 0;
    var second = 0;
    void tick(int more) => speed.add(Duration(seconds: second++), bytes += more);
    for (var i = 0; i < 10; i++) {
      tick(1000);
    }
    tick(50000);
    expect(speed.bytesPerSecond, 1000);
    for (var i = 0; i < 10; i++) {
      tick(0);
    }
    expect(speed.bytesPerSecond, 0);
  });

  test('starts over when the download does', () {
    final speed = DownloadSpeed();
    for (var i = 0; i < 4; i++) {
      speed.add(Duration(seconds: i), i * 1000);
    }
    speed.add(const Duration(seconds: 4), 0);
    expect(speed.bytesPerSecond, isNull);
  });
}
