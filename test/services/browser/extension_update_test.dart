import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/extension_update.dart';

void main() {
  test('asks the store about a newer version, or for the package', () {
    final check = extensionStoreUri('abc', engine: '159.0.1.2', version: '1.3.17', check: true);
    expect(check.host, 'clients2.google.com');
    expect(check.queryParameters['response'], 'updatecheck');
    expect(check.queryParameters['prodversion'], '159.0.1.2');
    expect(check.queryParameters['x'], 'id=abc&v=1.3.17&uc');
    final get = extensionStoreUri('abc', engine: '159.0');
    expect(get.queryParameters['response'], 'redirect');
    expect(get.queryParameters['x'], 'id=abc&uc');
  });

  test('reads the store\'s answer', () {
    const head = '<?xml version="1.0" encoding="UTF-8"?><gupdate protocol="2.0" server="prod"><daystart/>';
    expect(
      offeredVersion(
        '$head<app appid="abc" status="ok"><updatecheck codebase="https://x/y.crx" fp="" status="ok" version="1.3.18"/></app></gupdate>',
      ),
      '1.3.18',
    );
    expect(
      offeredVersion('$head<app appid="abc" status="ok"><updatecheck status="noupdate"/></app></gupdate>'),
      isNull,
    );
    expect(offeredVersion('<html>error</html>'), isNull);
  });

  test('compares versions by number', () {
    expect(isNewerVersion('1.10', '1.9.5'), true);
    expect(isNewerVersion('1.9.5', '1.10'), false);
    expect(isNewerVersion('1.3.17', '1.3.17'), false);
    expect(isNewerVersion('2', '1.99.99'), true);
    expect(isNewerVersion('1.3.0', '1.3'), false);
  });

  test('new permissions in an update need a yes, covered and silent ones do not', () {
    final installed = {
      'permissions': ['storage', 'proxy'],
      'host_permissions': ['https://*/*', 'http://*/'],
    };
    List<String> added(Map<String, Object> more) => addedPermissions(installed, {...installed, ...more});
    expect(added({}), <String>[]);
    expect(
      added({
        'permissions': ['storage', 'proxy', 'alarms', 'idle'],
      }),
      <String>[],
    );
    expect(
      added({
        'permissions': ['storage', 'proxy', 'history'],
      }),
      ['history'],
    );
    expect(
      added({
        'host_permissions': ['https://proton.me/*', '<all_urls>', '*://*.a.com/*'],
      }),
      <String>[],
    );
    expect(
      added({
        'host_permissions': ['file:///*'],
      }),
      ['file:///*'],
    );
    expect(
      addedPermissions(
        {
          'host_permissions': ['https://a.com/*'],
        },
        {
          'host_permissions': ['https://a.com/*'],
          'content_scripts': [
            {
              'matches': ['https://b.com/*'],
            },
          ],
        },
      ),
      ['https://b.com/*'],
    );
  });
}
