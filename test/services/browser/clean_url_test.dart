import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/clean_url.dart';

void main() {
  const cases = {
    // Tracking goes, the rest keeps its spelling.
    'https://example.com/a?utm_source=x&id=5&fbclid=abc': 'https://example.com/a?id=5',
    'https://example.com/a?utm_source=x': 'https://example.com/a',
    'https://example.com/a?q=a+b%2Fc&gclid=1&empty=#top': 'https://example.com/a?q=a+b%2Fc&empty=#top',
    'https://example.com/a#utm_source=x&utm_medium=y': 'https://example.com/a',
    'https://example.com/#/route?id=1': 'https://example.com/#/route?id=1',
    // Names that only some sites use for tracking.
    'https://youtu.be/abc?si=xyz&t=30': 'https://youtu.be/abc?t=30',
    'https://example.com/?si=5&t=1': 'https://example.com/?si=5&t=1',
    'https://www.amazon.de/dp/B0ABC/ref=sr_1_1?qid=1&th=1': 'https://www.amazon.de/dp/B0ABC?th=1',
    'https://www.google.com/search?q=plex&ved=1&ei=2': 'https://www.google.com/search?q=plex',
    // Redirects.
    'https://www.google.com/url?q=https://example.com/a%3Fid%3D1%26utm_source%3Dx&sa=D': 'https://example.com/a?id=1',
    'https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2F%3Ffbclid%3D1&h=2': 'https://example.com/',
    // No web address.
    'plezy://settings': 'plezy://settings',
    'some words?utm_source=x': 'some words?utm_source=x',
  };
  for (final e in cases.entries) {
    test(e.key, () => expect(cleanUrl(e.key), e.value));
  }
}
