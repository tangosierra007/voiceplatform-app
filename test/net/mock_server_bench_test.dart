// The mock server as a rehearsal of a lab session uses it: it
// hands out the SIP bench's account, read afresh each time, because the bench
// makes new passwords at every start.
import 'dart:io' show HttpOverrides;

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/net/api.dart';

import '../../tool/mock_server/server.dart';

void main() {
  test('the SIP account comes from the bench, afresh each time', () async {
    HttpOverrides.global = null;
    var asked = 0;
    final server = await MockServer.start(
      port: 0,
      sipAccount: () => {
        'authUsername': 'app1',
        'password': 'made-up-${++asked}',
        'domain': 'bench.voiceplatform.test',
        'outboundProxy': 'sip:localhost:5061;transport=tls',
        'displayName': 'Mia Chen',
        'expiresSeconds': 3600,
      },
    );
    addTearDown(server.close);
    final api = AppApi(
      buildDio(
        ApiConfig(
          baseUrl: '${server.baseUri}',
          platform: 'ios',
          appVersion: '1.0.0',
        ),
        accessToken: () => 'mock-access-token',
      ),
    );
    final first = await api.device.postDevicesMeSipCredentials();
    expect(first.authUsername, 'app1');
    expect(first.password, 'made-up-1');
    expect(first.outboundProxy, 'sip:localhost:5061;transport=tls');
    expect(first.instanceId, startsWith('urn:uuid:'));
    final second = await api.device.postDevicesMeSipCredentials();
    expect(second.password, 'made-up-2');
    expect(second.instanceId, first.instanceId);
  });
}
