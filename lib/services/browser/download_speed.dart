/// Fork: a steady download speed. Every reading is the average over the last
/// few seconds, and the median of the latest readings is shown, so single
/// bursts and gaps don't make the number jump.
class DownloadSpeed {
  /// Seconds one reading looks back.
  static const _window = 3;

  /// Readings the median is taken from.
  static const _readings = 7;

  final List<({Duration at, int bytes})> _samples = [];
  final List<double> _rates = [];

  /// Notes that [bytes] had arrived in total at [at] (about once a second).
  void add(Duration at, int bytes) {
    // Started over from the beginning: so does the measuring.
    if (_samples.isNotEmpty && bytes < _samples.last.bytes) reset();
    _samples.add((at: at, bytes: bytes));
    while (_samples.length > 2 && at - _samples[1].at >= const Duration(seconds: _window)) {
      _samples.removeAt(0);
    }
    final first = _samples.first;
    final micros = (at - first.at).inMicroseconds;
    if (micros <= 0) return;
    _rates.add((bytes - first.bytes) * 1000000 / micros);
    if (_rates.length > _readings) _rates.removeAt(0);
  }

  void reset() {
    _samples.clear();
    _rates.clear();
  }

  /// Bytes per second; null until there are two readings.
  int? get bytesPerSecond {
    if (_rates.length < 2) return null;
    final sorted = [..._rates]..sort();
    final middle = sorted.length ~/ 2;
    return (sorted.length.isOdd ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2).round();
  }
}
