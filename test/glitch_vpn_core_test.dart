import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_conn_channel.dart';

void main() {
  group('GlitchVpnCore.applyLivenessOpts', () {
    test('sends nothing for nulls, so the core keeps its defaults', () {
      final opts = <String, String>{};
      GlitchVpnCore.applyLivenessOpts(opts);
      expect(opts, isEmpty);
    });

    test('sends each value under its own key, unclamped', () {
      final opts = <String, String>{};
      GlitchVpnCore.applyLivenessOpts(
        opts,
        intervalSec: 45,
        probeTimeoutSec: 1,
        quickIntervalSec: 500,
        silenceSec: 4,
        stallSec: 5,
      );
      expect(opts, {
        'livenessIntervalSec': '45',
        'livenessProbeTimeoutSec': '1',
        'livenessQuickIntervalSec': '500',
        'livenessSilenceSec': '4',
        'livenessStallSec': '5',
      });
    });

    test('sends only the ones given', () {
      final opts = <String, String>{};
      GlitchVpnCore.applyLivenessOpts(opts, stallSec: 6);
      expect(opts, {'livenessStallSec': '6'});
    });
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  group('VpnRouting.toOpts', () {
    test('a single tier goes out as a one-element routingTiers', () {
      final opts = const VpnRouting(
        mode: 'direct-all',
        tiers: [
          VpnRoutingTier(
            proxy: ['geosite:youtube', ' domain:x.com '],
            direct: ['geoip:ru'],
            block: [''],
          ),
        ],
        localNetworksDirect: true,
        disableIPv6: true,
        disableUDP: true,
      ).toOpts();
      expect(opts.keys, {
        'routingMode',
        'routingTiers',
        'localNetworksDirect',
        'disableIPv6',
        'disableUDP',
      });
      expect(opts['routingMode'], 'direct-all');
      expect(jsonDecode(opts['routingTiers']!), [
        {
          'direct': ['geoip:ru'],
          'proxy': ['geosite:youtube', 'domain:x.com'],
        },
      ]);
      expect(opts['localNetworksDirect'], '1');
      expect(opts['disableIPv6'], '1');
      expect(opts['disableUDP'], '1');
    });

    test('a matcher holding a comma stays one matcher', () {
      final opts = const VpnRouting(
        tiers: [
          VpnRoutingTier(block: [r'regexp:^ad[0-9]{2,5}\.example$']),
        ],
      ).toOpts();
      expect(jsonDecode(opts['routingTiers']!), [
        {
          'block': [r'regexp:^ad[0-9]{2,5}\.example$'],
        },
      ]);
    });

    test('two tiers emit routingTiers JSON', () {
      final opts = const VpnRouting(
        tiers: [
          VpnRoutingTier(proxy: [' domain:vk.ru ']),
          VpnRoutingTier(direct: ['domain:ru'], block: ['geosite:ads']),
        ],
      ).toOpts();
      expect(jsonDecode(opts['routingTiers']!), [
        {
          'proxy': ['domain:vk.ru'],
        },
        {
          'block': ['geosite:ads'],
          'direct': ['domain:ru'],
        },
      ]);
    });

    test('empty tiers are dropped', () {
      final opts = const VpnRouting(
        tiers: [
          VpnRoutingTier(direct: ['geoip:ru']),
          VpnRoutingTier(block: [' ', '']),
        ],
      ).toOpts();
      expect(opts.keys, {'routingTiers'});
      expect(jsonDecode(opts['routingTiers']!), [
        {
          'direct': ['geoip:ru'],
        },
      ]);

      // All empty → no rule keys, flags still emitted.
      final empty = const VpnRouting(
        tiers: [VpnRoutingTier()],
        localNetworksDirect: true,
      ).toOpts();
      expect(empty, {'localNetworksDirect': '1'});

      expect(const VpnRouting().toOpts(), isEmpty);
    });
  });

  test('VpnDns.toJson maps mode and omits empty collections', () {
    expect(const VpnDns().toJson(), {'mode': 'fake-ip'});
    expect(
      const VpnDns(
        mode: VpnDnsMode.normal,
        servers: ['1.1.1.1'],
        fakeIpFilter: ['*.lan'],
        hosts: {
          'dns.google': ['8.8.8.8', '8.8.4.4'],
          'domain:corp.local': ['10.0.0.53'],
        },
        directServers: ['77.88.8.8'],
      ).toJson(),
      {
        'mode': 'normal',
        'servers': ['1.1.1.1'],
        'fakeIpFilter': ['*.lan'],
        'hosts': {
          'dns.google': ['8.8.8.8', '8.8.4.4'],
          'domain:corp.local': ['10.0.0.53'],
        },
        'directServers': ['77.88.8.8'],
      },
    );
  });

  test('balancer strategies and fingerprints are gated per engine', () {
    expect(balancerStrategiesFor(VpnEngine.xray), contains('leastping'));
    expect(balancerStrategiesFor(VpnEngine.mihomo), contains('url-test'));
    expect(fingerprintsFor(VpnEngine.xray), contains('chrome'));
  });

  test('domain strategies are xray-only', () {
    expect(domainStrategiesFor(VpnEngine.xray), [
      'asis',
      'ipifnonmatch',
      'ipondemand',
    ]);
    expect(domainStrategiesFor(VpnEngine.mihomo), isEmpty);
  });

  test('geoAssetsDir absolute-path check follows the target platform', () {
    // Matches Go's filepath.IsAbs, which the core applies: a POSIX root is not
    // absolute on Windows and a drive letter is not absolute elsewhere. Both
    // tables run on every host, so neither branch depends on where the suite
    // happens to be executed.
    const winOk = [r'C:\geo', 'C:/geo', r'\\host\share\geo'];
    const winBad = ['geo', r'..\geo', 'geo/dat', r'C:geo', '/opt/geo', ''];
    const posixOk = ['/opt/geo', '/opt/geo/'];
    const posixBad = ['geo', '../geo', r'C:\geo', ''];
    for (final p in winOk) {
      expect(
        GlitchVpnCore.debugIsAbsolutePath(p, windows: true),
        isTrue,
        reason: p,
      );
    }
    for (final p in winBad) {
      expect(
        GlitchVpnCore.debugIsAbsolutePath(p, windows: true),
        isFalse,
        reason: p,
      );
    }
    for (final p in posixOk) {
      expect(
        GlitchVpnCore.debugIsAbsolutePath(p, windows: false),
        isTrue,
        reason: p,
      );
    }
    for (final p in posixBad) {
      expect(
        GlitchVpnCore.debugIsAbsolutePath(p, windows: false),
        isFalse,
        reason: p,
      );
    }
  });

  test('engineIds parses payloads and tolerates garbage', () async {
    addTearDown(() {
      GlitchVpnCore.debugCapabilitiesJsonProvider = null;
      GlitchVpnCore.debugResetCapabilitiesCache();
    });
    Future<Set<String>> read(String json) async {
      GlitchVpnCore.debugResetCapabilitiesCache();
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async => json;
      return GlitchVpnCore.engineIds();
    }

    expect(await read('{"engines":["xray","mihomo"]}'), {'xray', 'mihomo'});
    expect(await read('{"engines":[]}'), isEmpty);
    expect(await read('not json'), isEmpty);
    expect(await read('[1,2,3]'), isEmpty);
    expect(await read('{"engines":[1,"xray"]}'), {'xray'});
  });

  test('engineIds never caches an empty result', () async {
    var calls = 0;
    addTearDown(() {
      GlitchVpnCore.debugCapabilitiesJsonProvider = null;
      GlitchVpnCore.debugResetCapabilitiesCache();
    });
    GlitchVpnCore.debugResetCapabilitiesCache();

    GlitchVpnCore.debugCapabilitiesJsonProvider = () async {
      calls++;
      throw StateError('transient native failure');
    };
    expect(await GlitchVpnCore.engineIds(), isEmpty);
    expect(calls, 1);

    // The failure was not cached: the next call retries and gets the real set.
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async {
      calls++;
      return '{"engines":["xray","mihomo"]}';
    };
    expect(await GlitchVpnCore.engineIds(), {'xray', 'mihomo'});
    expect(calls, 2);

    // The non-empty set is cached: no further reads.
    expect(await GlitchVpnCore.engineIds(), {'xray', 'mihomo'});
    expect(calls, 2);
  });

  group('Android tunnel families', () {
    test('a v6-only config with IPv6 off keeps no address', () {
      final t = GlitchVpnCore.debugTunnelFamilies([
        'fd10::2/128',
      ], disableIPv6: true);
      expect(t.addresses, isEmpty);
      expect(t.routes, isEmpty);
      expect(t.dnsServers, isEmpty);
    });

    test('dual stack routes both families and advertises only IPv4 DNS', () {
      final t = GlitchVpnCore.debugTunnelFamilies([
        '198.18.0.1/30',
        'fdfe:dcba:9876::1/126',
      ], disableIPv6: false);
      expect(t.addresses, ['198.18.0.1/30', 'fdfe:dcba:9876::1/126']);
      expect(t.routes, ['0.0.0.0/0', '198.18.0.2/32', '::/0']);
      expect(t.dnsServers, ['198.18.0.2']);
    });

    test('an IPv6-only tunnel advertises the IPv6 resolver', () {
      final t = GlitchVpnCore.debugTunnelFamilies([
        'fdfe:dcba:9876::1/126',
      ], disableIPv6: false);
      expect(t.routes, ['::/0', 'fdfe:dcba:9876::2/128']);
      expect(t.dnsServers, ['fdfe:dcba:9876::2']);
    });

    test('the resolver is not the interface and not a public one', () {
      final t = GlitchVpnCore.debugTunnelFamilies(const [
        '198.18.0.1/30',
        'fdfe:dcba:9876::1/126',
      ], disableIPv6: false);
      final own = t.addresses.map((a) => a.split('/').first).toSet();
      expect(t.dnsServers, isNot(contains('1.1.1.1')));
      expect(t.dnsServers, isNot(contains('1.0.0.1')));
      for (final dns in t.dnsServers) {
        expect(own, isNot(contains(dns)));
        expect(dns.startsWith('10.'), isFalse);
        expect(dns.startsWith('192.168.'), isFalse);
        expect(dns.startsWith('172.16.'), isFalse);
      }
    });

    test('disableIPv6 drops the v6 address and its route', () {
      final t = GlitchVpnCore.debugTunnelFamilies([
        '198.18.0.1/30',
        'fdfe:dcba:9876::1/126',
      ], disableIPv6: true);
      expect(t.addresses, ['198.18.0.1/30']);
      expect(t.routes, ['0.0.0.0/0', '198.18.0.2/32']);
      expect(t.dnsServers, ['198.18.0.2']);
    });

    test('a v4-only tunnel routes no v6', () {
      final t = GlitchVpnCore.debugTunnelFamilies([
        '198.18.0.1/30',
      ], disableIPv6: false);
      expect(t.routes, ['0.0.0.0/0', '198.18.0.2/32']);
      expect(t.dnsServers, ['198.18.0.2']);
    });
  });

  group('VpnAlwaysOn.tryParse', () {
    test("reads the service's answer", () {
      final a = VpnAlwaysOn.tryParse({'alwaysOn': true, 'lockdown': false});
      expect(a?.enabled, isTrue);
      expect(a?.lockdown, isFalse);
    });

    test('an answer without both switches reads as null', () {
      expect(
        VpnAlwaysOn.tryParse({'alwaysOn': null, 'lockdown': null}),
        isNull,
      );
    });

    test('garbage reads as null', () {
      expect(VpnAlwaysOn.tryParse(null), isNull);
      expect(VpnAlwaysOn.tryParse('not a map'), isNull);
      expect(VpnAlwaysOn.tryParse({'alwaysOn': 'yes', 'lockdown': 1}), isNull);
    });
  });

  group('VpnNotificationTexts', () {
    // The keys are read by NotificationTexts.fromMap on Android.
    test('carries every text under the key the service reads', () {
      const texts = VpnNotificationTexts(
        title: 'T',
        channel: 'C',
        connecting: 'Ci',
        connected: 'Cd',
        disconnecting: 'Di',
        disconnectAction: 'D',
        byteUnits: VpnByteUnits(
          bytes: 'B',
          kilobytes: 'K',
          megabytes: 'M',
          gigabytes: 'G',
          terabytes: 'T',
        ),
      );
      expect(texts.toMap(), {
        'title': 'T',
        'channel': 'C',
        'connecting': 'Ci',
        'connected': 'Cd',
        'disconnecting': 'Di',
        'disconnectAction': 'D',
        'bytes': 'B',
        'kilobytes': 'K',
        'megabytes': 'M',
        'gigabytes': 'G',
        'terabytes': 'T',
      });
    });
  });

  group('CoreVersions', () {
    test('reads every engine the core reports', () {
      final v = CoreVersions.tryParse(
        '{"core":"v0.2.17","xray_core":"25.3.6","mihomo":"1.19.2"}',
      )!;
      expect(v.core, 'v0.2.17');
      expect(v.xrayCore, '25.3.6');
      expect(v.mihomo, '1.19.2');
    });

    test('an engine absent or reported unknown is null', () {
      final v = CoreVersions.tryParse('{"xray_core":"unknown","mihomo":" "}')!;
      expect(v.core, isNull);
      expect(v.xrayCore, isNull);
      expect(v.mihomo, isNull);
    });

    test('garbage is null', () {
      expect(CoreVersions.tryParse('not json'), isNull);
      expect(CoreVersions.tryParse('[1,2]'), isNull);
    });

    test('getCoreVersions never throws', () async {
      addTearDown(() => GlitchVpnCore.debugCoreVersionsJsonProvider = null);
      GlitchVpnCore.debugCoreVersionsJsonProvider = () async =>
          throw ArgumentError('library did not load');
      final failed = await GlitchVpnCore.getCoreVersions();
      expect(failed.xrayCore, isNull);
      expect(failed.mihomo, isNull);

      GlitchVpnCore.debugCoreVersionsJsonProvider = () async => 'not json';
      expect((await GlitchVpnCore.getCoreVersions()).mihomo, isNull);

      GlitchVpnCore.debugCoreVersionsJsonProvider = () async =>
          '{"mihomo":"1.19.2"}';
      expect((await GlitchVpnCore.getCoreVersions()).mihomo, '1.19.2');
    });
  });

  group('measurePings', () {
    tearDown(() => GlitchVpnCore.debugMeasurePingsJsonProvider = null);

    Map<String, Object?> result(int index, {int delayMs = 42}) => {
      'index': index,
      'engine': 'xray',
      'alive': delayMs >= 0,
      'delayMs': delayMs,
      if (delayMs < 0) 'error': 'timeout',
    };

    Future<void> emit(String runId, Map<String, Object?> value) =>
        GlitchVpnCore.debugOnCoreEvent(
          305,
          jsonEncode({...value, 'runId': runId}),
        );

    test(
      'yields events in arrival order and fills in from the answer',
      () async {
        final started = Completer<String>();
        final answer = Completer<String>();
        final eventsDelivered = Completer<void>();
        GlitchVpnCore.debugMeasurePingsJsonProvider = (request) {
          started.complete(jsonDecode(request)['runId'] as String);
          return answer.future;
        };

        final stream = GlitchVpnCore.measurePings(['a', 'b', 'c', 'd']);
        expect(started.isCompleted, isFalse);
        expect(stream.isBroadcast, isFalse);
        final results = <PingResult>[];
        final done = stream.listen((ping) {
          results.add(ping);
          if (results.length == 2) eventsDelivered.complete();
        }).asFuture<void>();
        final runId = await started.future;
        expect(GlitchVpnCore.debugHasPingRun(runId), isTrue);
        await GlitchVpnCore.debugOnCoreEvent(305, 'not json');
        await GlitchVpnCore.debugOnCoreEvent(305, '[]');
        await emit(runId, {...result(0), 'delayMs': 'bad'});
        await emit('another run', result(0));
        await emit(runId, result(2));
        await emit(runId, result(1, delayMs: -1)..remove('delayMs'));
        await emit(runId, result(2));
        await eventsDelivered.future;
        expect(results.map((ping) => ping.index), [2, 1]);

        answer.complete(jsonEncode([result(0), result(1), result(3)]));
        await done;
        expect(GlitchVpnCore.debugHasPingRun(runId), isFalse);
        await emit(runId, result(0));
        expect(results.map((ping) => ping.index), [2, 1, 0, 3]);
        expect(results[0].delayMs, 42);
        expect(results[1].error, 'timeout');
      },
    );

    test('sends only the options given and a fresh run ID', () async {
      final requests = <Map<String, Object?>>[];
      GlitchVpnCore.debugMeasurePingsJsonProvider = (request) async {
        requests.add(jsonDecode(request) as Map<String, Object?>);
        return jsonEncode([result(0)]);
      };
      await GlitchVpnCore.measurePings(
        ['a'],
        engine: VpnEngine.mihomo,
        probeUrl: 'https://example.com/probe',
        timeoutMs: 123,
        concurrency: 0,
        checkCut: true,
      ).drain<void>();
      await GlitchVpnCore.measurePings(['a']).drain<void>();
      expect(requests[0], {
        'links': ['a'],
        'runId': isA<String>().having(
          (id) => id.isNotEmpty,
          'isNotEmpty',
          true,
        ),
        'engine': 'mihomo',
        'probeUrl': 'https://example.com/probe',
        'timeoutMs': 123,
        'concurrency': 0,
        'checkCut': true,
      });
      expect(requests[1], {
        'links': ['a'],
        'runId': isNot(requests[0]['runId']),
      });
    });

    test('reports a refusal with the core reason and then closes', () async {
      GlitchVpnCore.debugMeasurePingsJsonProvider = (_) async =>
          '{"error":"invalid character looking for beginning of value"}';
      await expectLater(
        GlitchVpnCore.measurePings(['a']),
        emitsInOrder([
          emitsError(
            isA<PlatformException>()
                .having((e) => e.code, 'code', 'PING_FAILED')
                .having(
                  (e) => e.message,
                  'message',
                  contains('invalid character'),
                ),
          ),
          emitsDone,
        ]),
      );
    });

    test('fails when the run finishes with missing indices', () async {
      for (final indices in [
        <int>[],
        [0],
        [0, 0],
      ]) {
        GlitchVpnCore.debugMeasurePingsJsonProvider = (_) async =>
            jsonEncode(indices.map((index) => result(index)).toList());
        await expectLater(
          GlitchVpnCore.measurePings(['a', 'b']),
          emitsInOrder([
            if (indices.isNotEmpty)
              isA<PingResult>().having((ping) => ping.index, 'index', 0),
            emitsError(
              isA<PlatformException>()
                  .having((error) => error.code, 'code', 'PING_FAILED')
                  .having(
                    (error) => error.message,
                    'message',
                    'incomplete ping results',
                  ),
            ),
            emitsDone,
          ]),
          reason: 'reply indices: $indices',
        );
      }
    });

    test('reports unreadable answers as errors', () async {
      for (final garbage in [
        'not json',
        '{}',
        '42',
        '[null]',
        '[{"index":0}]',
      ]) {
        GlitchVpnCore.debugMeasurePingsJsonProvider = (_) async => garbage;
        await expectLater(
          GlitchVpnCore.measurePings(['a']).toList(),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'PING_FAILED',
            ),
          ),
          reason: garbage,
        );
      }
    });

    test('reports a reply that the export cannot decode as an error', () async {
      GlitchVpnCore.debugMeasurePingsJsonProvider = (_) async =>
          throw const FormatException('invalid UTF-8');
      await expectLater(
        GlitchVpnCore.measurePings(['a']),
        emitsInOrder([
          emitsError(
            isA<PlatformException>()
                .having((error) => error.code, 'code', 'PING_FAILED')
                .having(
                  (error) => error.message,
                  'message',
                  'unreadable ping results',
                ),
          ),
          emitsDone,
        ]),
      );
    });

    testWidgets(
      'unregisters on cancel and stops retrying after a short reply',
      (tester) async {
        final started = Completer<String>();
        final answer = Completer<String>();
        final cancels = <Object?>[];
        GlitchVpnCore.debugMeasurePingsJsonProvider = (request) async {
          final decoded = jsonDecode(request) as Map<String, Object?>;
          if (decoded.containsKey('cancel')) {
            cancels.add(decoded);
            return '[]';
          }
          started.complete(decoded['runId'] as String);
          return answer.future;
        };
        final first = Completer<void>();
        final results = <int>[];
        final subscription = GlitchVpnCore.measurePings(['a', 'b']).listen((
          ping,
        ) {
          results.add(ping.index);
          first.complete();
        });
        final runId = await started.future;
        await emit(runId, result(0));
        await first.future;

        await subscription.cancel();
        expect(cancels, [
          {'cancel': runId},
        ]);
        expect(GlitchVpnCore.debugHasPingRun(runId), isFalse);
        await emit(runId, result(1));
        await tester.pump();
        expect(results, [0]);

        answer.complete('[]');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 101));
        expect(cancels, [
          {'cancel': runId},
        ]);
        expect(results, [0]);
      },
    );

    test('retries cancellation if the run has yet to answer', () async {
      final answer = Completer<String>();
      var cancelCount = 0;
      GlitchVpnCore.debugMeasurePingsJsonProvider = (request) async {
        if (jsonDecode(request)['cancel'] != null) {
          if (++cancelCount == 2) answer.complete('[]');
          return '[]';
        }
        return answer.future;
      };
      final subscription = GlitchVpnCore.measurePings(['a']).listen(null);
      await subscription.cancel();
      expect(cancelCount, 1);
      await answer.future;
      expect(cancelCount, 2);
    });

    test('closes an empty run without calling the export', () async {
      GlitchVpnCore.debugMeasurePingsJsonProvider = (_) async {
        fail('empty runs do not call the export');
      };
      final stream = GlitchVpnCore.measurePings([]);
      expect(stream.isBroadcast, isFalse);
      await expectLater(stream, emitsDone);
      expect(() => stream.listen(null), throwsStateError);
    });
  });

  group('checkLinks', () {
    tearDown(() => GlitchVpnCore.debugCheckLinksJsonProvider = null);

    const codes = <String, LinkCheckCode>{
      'not_in_build': LinkCheckCode.notInBuild,
      'protocol': LinkCheckCode.protocol,
      'malformed': LinkCheckCode.malformed,
      'unsupported': LinkCheckCode.unsupported,
      'unsafe': LinkCheckCode.unsafe,
      'invalid': LinkCheckCode.invalid,
      'engine': LinkCheckCode.engine,
    };

    String answer({
      required bool carried,
      required bool laterHop,
      required String code,
      String detail = '',
    }) => jsonEncode({
      'results': [
        {
          'xray': {
            'carried': carried,
            'laterHop': laterHop,
            'code': code,
            'detail': detail,
          },
          'mihomo': {
            'carried': true,
            'laterHop': false,
            'code': '',
            'detail': '',
          },
        },
      ],
    });

    test('an empty list does not ask the core', () async {
      GlitchVpnCore.debugCheckLinksJsonProvider = (_) async =>
          throw StateError('called');
      expect(await GlitchVpnCore.checkLinks(const []), isEmpty);
    });

    test('sends the links and the fingerprint in use', () async {
      final requests = <Map<String, Object?>>[];
      GlitchVpnCore.debugCheckLinksJsonProvider = (request) async {
        requests.add(jsonDecode(request) as Map<String, Object?>);
        return answer(carried: true, laterHop: false, code: '');
      };
      await GlitchVpnCore.checkLinks(const [
        'socks5://proxy.example:1080',
      ], fingerprint: '  chrome  ');
      await GlitchVpnCore.checkLinks(const ['a']);
      await GlitchVpnCore.checkLinks(const ['a'], fingerprint: '  ');
      expect(requests[0]['links'], ['socks5://proxy.example:1080']);
      expect(requests[0]['fingerprint'], 'chrome');
      expect(requests[1].containsKey('fingerprint'), isFalse);
      expect(requests[2].containsKey('fingerprint'), isFalse);
    });

    test('reads laterHop apart from carried, and every code', () async {
      for (final entry in codes.entries) {
        GlitchVpnCore.debugCheckLinksJsonProvider = (_) async => answer(
          carried: false,
          laterHop: true,
          code: entry.key,
          detail: 'pool refusal',
        );
        final results = await GlitchVpnCore.checkLinks(const ['a']);
        final xray = results.single.xray;
        expect(xray.carried, isFalse, reason: entry.key);
        expect(xray.laterHop, isTrue, reason: entry.key);
        expect(xray.code, entry.value, reason: entry.key);
        expect(xray.wire, entry.key, reason: entry.key);
        expect(xray.detail, 'pool refusal', reason: entry.key);
        expect(results.single.mihomo.carried, isTrue, reason: entry.key);
        expect(
          results.single.mihomo.code,
          LinkCheckCode.none,
          reason: entry.key,
        );
      }
    });

    test('an unknown code is kept, not thrown', () async {
      GlitchVpnCore.debugCheckLinksJsonProvider = (_) async =>
          answer(carried: false, laterHop: false, code: 'not_a_code');
      final verdict = (await GlitchVpnCore.checkLinks(const ['a'])).single.xray;
      expect(verdict.code, LinkCheckCode.unknown);
      expect(verdict.wire, 'not_a_code');
    });

    test('throws with the core reason when it refuses the request', () async {
      GlitchVpnCore.debugCheckLinksJsonProvider = (_) async =>
          '{"error":"Invalid link check request."}';
      await expectLater(
        GlitchVpnCore.checkLinks(const ['a']),
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'LINK_CHECK_FAILED')
              .having(
                (e) => e.message,
                'message',
                'Invalid link check request.',
              ),
        ),
      );
    });

    test('a malformed answer is a refusal, not an empty result', () async {
      final one = jsonDecode(
        answer(carried: true, laterHop: false, code: ''),
      )['results'][0];
      for (final garbage in [
        'not json',
        '[]',
        '42',
        '{}',
        '{"results":[]}',
        jsonEncode({
          'results': [one, one],
        }),
        '{"results":[1]}',
        '{"results":[{"xray":{}}]}',
        '{"results":[{"xray":{},"mihomo":{"carried":true}}]}',
      ]) {
        GlitchVpnCore.debugCheckLinksJsonProvider = (_) async => garbage;
        await expectLater(
          GlitchVpnCore.checkLinks(const ['a']),
          throwsA(
            isA<PlatformException>()
                .having((e) => e.code, 'code', 'LINK_CHECK_FAILED')
                .having(
                  (e) => e.message,
                  'message',
                  'unreadable link check results',
                ),
          ),
          reason: garbage,
        );
      }
    });
  });

  group('LinkCheckResult', () {
    test('a partial engine object is unreadable', () {
      const complete = {
        'carried': true,
        'laterHop': false,
        'code': '',
        'detail': '',
      };
      for (final xray in <Object>[
        <String, Object?>{},
        {'carried': true},
        {'carried': 'yes', 'laterHop': false, 'code': '', 'detail': ''},
        {'carried': true, 'laterHop': 1, 'code': '', 'detail': ''},
        {'carried': true, 'laterHop': false, 'code': 1, 'detail': ''},
        {'carried': true, 'laterHop': false, 'code': '', 'detail': false},
      ]) {
        final raw = jsonEncode({
          'results': [
            {'xray': xray, 'mihomo': complete},
          ],
        });
        expect(LinkCheckResult.tryParse(raw), isNull, reason: raw);
      }
      final swapped = jsonEncode({
        'results': [
          {
            'xray': complete,
            'mihomo': {'carried': true},
          },
        ],
      });
      expect(LinkCheckResult.tryParse(swapped), isNull);
    });

    test('garbage is null', () {
      expect(LinkCheckResult.tryParse('not json'), isNull);
      expect(LinkCheckResult.tryParse('[1,2]'), isNull);
      expect(LinkCheckResult.tryParse('{"error":"no"}'), isNull);
    });
  });

  test('PingResult.fromJson tolerates missing fields', () {
    final r = PingResult.fromJson(const {
      'index': 3,
      'alive': true,
      'delayMs': 42,
    });
    expect(r.index, 3);
    expect(r.engine, '');
    expect(r.alive, isTrue);
    expect(r.delayMs, 42);
    expect(r.error, isNull);
  });

  test('VpnConnEvent.tryParse returns null on malformed input', () {
    expect(VpnConnEvent.tryParse('not json'), isNull);
    final e = VpnConnEvent.tryParse(
      '{"engine":"mihomo","host":"x.com","outbound":"proxy","status":"accepted"}',
    );
    expect(e, isNotNull);
    expect(e!.host, 'x.com');
    expect(e.blocked, isFalse);
    final blocked = VpnConnEvent.tryParse(
      '{"engine":"xray","host":"ads.example","outbound":"block","status":"rejected"}',
    );
    expect(blocked!.blocked, isTrue);
  });

  group('appsInstalled on Android', () {
    const channel = MethodChannel('glitch_vpn_core');
    const names = ['com.example.app', 'com.example.other'];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() => GlitchVpnCore.debugAndroid = true);
    tearDown(() {
      GlitchVpnCore.debugAndroid = false;
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('reports a failed lookup to the caller', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'appsInstalled');
        expect(call.arguments, {'packages': names});
        throw PlatformException(code: 'APPS_INSTALLED');
      });
      await expectLater(
        GlitchVpnCore.instance.appsInstalled(names),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'APPS_INSTALLED',
          ),
        ),
      );
    });

    test('only an explicit empty list means none are installed', () async {
      List<String>? reply;
      messenger.setMockMethodCallHandler(channel, (call) async => reply);
      await expectLater(
        GlitchVpnCore.instance.appsInstalled(names),
        throwsA(isA<PlatformException>()),
      );
      reply = [];
      expect(await GlitchVpnCore.instance.appsInstalled(names), isEmpty);
      reply = [names.first];
      expect(await GlitchVpnCore.instance.appsInstalled(names), {names.first});
    });
  });

  test(
    'appsInstalled answers an empty set without asking the platform off Android',
    () async {
      const channel = MethodChannel('glitch_vpn_core');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String>['com.example.app'];
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      expect(await GlitchVpnCore.instance.appsInstalled(const []), isEmpty);
      expect(
        await GlitchVpnCore.instance.appsInstalled(const ['com.example.app']),
        isEmpty,
      );
      expect(calls, isEmpty);
    },
    skip: Platform.isAndroid ? 'the platform answers on Android' : null,
  );

  test(
    'appsLabel answers an empty map without asking the platform off Android',
    () async {
      const channel = MethodChannel('glitch_vpn_core');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String, String>{'com.example.app': 'Example'};
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      expect(await GlitchVpnCore.instance.appsLabel(const []), isEmpty);
      expect(
        await GlitchVpnCore.instance.appsLabel(const ['com.example.app']),
        isEmpty,
      );
      expect(calls, isEmpty);
    },
    skip: Platform.isAndroid ? 'the platform answers on Android' : null,
  );

  test('isAndroidPackageName accepts the package grammar and nothing else', () {
    expect(GlitchVpnCore.isAndroidPackageName('com.example.app_1'), isTrue);
    expect(GlitchVpnCore.isAndroidPackageName('app'), isFalse);
    expect(GlitchVpnCore.isAndroidPackageName('com..app'), isFalse);
    expect(GlitchVpnCore.isAndroidPackageName('com.1app'), isFalse);
    expect(GlitchVpnCore.isAndroidPackageName(''), isFalse);
    expect(GlitchVpnCore.isAndroidPackageName('com.${'a' * 300}'), isFalse);
    expect(GlitchVpnCore.isAndroidPackageName('com.${'a' * 700000}'), isFalse);
  });
}
