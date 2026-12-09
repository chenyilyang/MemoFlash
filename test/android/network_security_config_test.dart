import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Regression guard for Task 13: Android WebView images served from
/// the loopback media server (http://127.0.0.1 on an ephemeral port)
/// must not be blocked by Android's cleartext policy, while every
/// other domain stays blocked. flutter test runs with cwd = project root, so
/// these paths resolve against the repo checkout.
void main() {
  const configPath =
      'android/app/src/main/res/xml/network_security_config.xml';
  const manifestPath = 'android/app/src/main/AndroidManifest.xml';

  String read(String path) => File(path).readAsStringSync();

  String section(String xml, String tag) {
    final match = RegExp('<$tag[\\s\\S]*?</$tag>').firstMatch(xml);
    expect(match, isNotNull, reason: '$tag section missing');
    return match!.group(0)!;
  }

  test('loopback cleartext is permitted and nothing else is', () {
    final config = read(configPath);
    final base = section(config, 'base-config');
    expect(base, contains('cleartextTrafficPermitted="false"'),
        reason: 'base-config must keep cleartext blocked');
    final domains = section(config, 'domain-config');
    expect(domains, contains('cleartextTrafficPermitted="true"'));
    expect(domains, contains('127.0.0.1'));
    expect(domains, contains('localhost'));

    final manifest = read(manifestPath);
    expect(
        manifest,
        contains(
            'android:networkSecurityConfig="@xml/network_security_config"'));
    expect(manifest, isNot(contains('usesCleartextTraffic')),
        reason: 'no global cleartext opt-out');
  });
}
