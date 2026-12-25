import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

const _supported =
    '{"engines":["xray","mihomo"],"features":["trafficBlock","fetchPass"]}';
const _oldCore = '{"engines":["xray","mihomo"],"features":["trafficBlock"]}';
const _host = 'files.example.com';
const _answer = '{"port":50123,"user":"login1","pass":"secret1"}';

void main() {
  late List<String> requests;

  void answerCapabilities(String json) {
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async => json;
  }

  void answerPass(String json) {
    GlitchVpnCore.debugOpenFetchPassJsonProvider = (request) async {
      requests.add(request);
      return json;
    };
  }

  Future<PlatformException> refusal() async {
    try {
      await GlitchVpnCore.openFetchPass(_host, 443, servers: const []);
    } on PlatformException catch (e) {
      return e;
    }
    fail('the pass opened');
  }

  setUp(() {
    requests = [];
    answerCapabilities(_supported);
    answerPass(_answer);
  });

  tearDown(() {
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugOpenFetchPassJsonProvider = null;
  });

  group('FetchPass.tryParse', () {
    test('reads the port and the login', () {
      final pass = FetchPass.tryParse(_answer)!;
      expect(pass.port, 50123);
      expect(pass.user, 'login1');
      expect(pass.password, 'secret1');
      expect(pass.address, 'socks5://login1:secret1@127.0.0.1:50123');
    });

    test('returns null for an answer it cannot use', () {
      for (final garbage in [
        'not json',
        '[]',
        '"text"',
        '{}',
        '{"error":"unsupported"}',
        '{"port":0,"user":"u","pass":"p"}',
        '{"port":65536,"user":"u","pass":"p"}',
        '{"port":"1","user":"u","pass":"p"}',
        '{"port":1,"user":"","pass":"p"}',
        '{"port":1,"user":"u"}',
        '{"port":1,"user":"u","pass":""}',
        '{"port":1.0,"user":"u","pass":"p"}',
        '{"port":1.5,"user":"u","pass":"p"}',
        '{"port":-1,"user":"u","pass":"p"}',
        '{"port":1,"user":7,"pass":"p"}',
        '{"port":1,"user":"u","pass":["p"]}',
      ]) {
        expect(FetchPass.tryParse(garbage), isNull, reason: garbage);
      }
    });

    test('leaves the login out of toString', () {
      expect(
        FetchPass.tryParse(_answer).toString(),
        'FetchPass(127.0.0.1:50123)',
      );
    });
  });

  group('GlitchVpnCore.fetchPassSupported', () {
    test('follows the feature of the core', () async {
      expect(await GlitchVpnCore.fetchPassSupported(), isTrue);
      answerCapabilities(_oldCore);
      expect(await GlitchVpnCore.fetchPassSupported(), isFalse);
      answerCapabilities('not json');
      expect(await GlitchVpnCore.fetchPassSupported(), isFalse);
    });
  });

  group('GlitchVpnCore.openFetchPass', () {
    test('names the host, the port and the chosen DNS to the core', () async {
      final pass = await GlitchVpnCore.openFetchPass(
        _host,
        443,
        servers: const ['9.9.9.9'],
      );

      expect(pass.port, 50123);
      expect(requests.map(jsonDecode), [
        {
          'host': _host,
          'port': 443,
          'servers': ['9.9.9.9'],
        },
      ]);
    });

    // A request without the field leaves the service with the machine's own DNS.
    test('says that nobody chose a DNS server', () async {
      await GlitchVpnCore.openFetchPass(_host, 443, servers: const []);

      expect(requests.map(jsonDecode), [
        {'host': _host, 'port': 443, 'servers': <String>[]},
      ]);
    });

    test('does not call a core without the feature', () async {
      answerCapabilities(_oldCore);

      expect((await refusal()).code, 'FETCH_PASS_UNSUPPORTED');
      expect(requests, isEmpty);
    });

    test('throws a code of its own for each answer of the core', () async {
      for (final (answer, code) in [
        ('unsupported', 'FETCH_PASS_UNSUPPORTED'),
        ('pathUnavailable', 'FETCH_PASS_NO_SERVICE'),
        ('the request needs a host and a port', 'FETCH_PASS_BAD_REQUEST'),
        ('listen: no port left', 'FETCH_PASS_FAILED'),
      ]) {
        answerPass(jsonEncode({'error': answer}));

        expect((await refusal()).code, code);
      }
    });

    test('names neither the login nor the host in a failure', () async {
      for (final unusable in [
        'garbage secret1',
        '{"port":0,"user":"login1","pass":"secret1"}',
        '{"port":50123,"pass":"secret1"}',
        '{"error":"$_host refused login1:secret1"}',
        '{"error":{"host":"$_host"}}',
      ]) {
        answerPass(unusable);

        final thrown = await refusal();

        expect(thrown.code, 'FETCH_PASS_FAILED');
        expect(thrown.message, 'The core did not open the fetch pass');
        expect(thrown.details, isNull);
      }
    });
  });

  group('FetchPassReply.fromCode', () {
    test('reads the replies of the core to a CONNECT', () {
      expect(
        {
          for (final code in [0, 1, 0x80, 0x81, 0x83, 0x85, 0x87, 0x88])
            code: FetchPassReply.fromCode(code),
        },
        {
          0x00: FetchPassReply.carried,
          0x01: FetchPassReply.wrongTarget,
          0x80: FetchPassReply.offline,
          0x81: FetchPassReply.noService,
          0x83: FetchPassReply.refused,
          0x85: FetchPassReply.addressRejected,
          0x87: FetchPassReply.ended,
          0x88: FetchPassReply.unreachable,
        },
      );
    });

    test('reads any other reply as unknown', () {
      for (final code in [0x02, 0x82, 0x84, 0x86, 0xff, -1]) {
        expect(FetchPassReply.fromCode(code), FetchPassReply.unknown);
      }
    });
  });
}
