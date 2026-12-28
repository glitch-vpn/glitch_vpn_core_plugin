import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/glitch_vpn_core_ffi.dart';
import 'package:glitch_vpn_core/vpn_logs_channel.dart';
import 'package:glitch_vpn_core/vpn_traffic_block_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlitchVpnCore.debugTrafficBlockPlatform = () => true;
    GlitchVpnCore.debugSetTrafficBlock = (_) async => 0;
  });

  tearDown(() {
    GlitchVpnCore.debugTrafficBlockPlatform = null;
    GlitchVpnCore.debugSetTrafficBlock = null;
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    VpnTrafficBlockChannel.instance.debugClear();
  });

  group('the request JSON', () {
    Future<Map<String, Object?>> sent({
      required bool on,
      bool localNetworks = true,
      int? keepWithinSeconds,
      int? keepTrial,
    }) async {
      String? json;
      GlitchVpnCore.debugSetTrafficBlock = (request) async {
        json = request;
        return 0;
      };
      await GlitchVpnCore.setTrafficBlock(
        on: on,
        localNetworks: localNetworks,
        keepWithinSeconds: keepWithinSeconds,
        keepTrial: keepTrial,
      );
      return (jsonDecode(json!) as Map).cast<String, Object?>();
    }

    test('on and localNetworks, which defaults to true', () async {
      expect(await sent(on: true), {'on': true, 'localNetworks': true});
      expect(await sent(on: false, localNetworks: false), {
        'on': false,
        'localNetworks': false,
      });
    });

    test('keepWithinSeconds goes out when it is set', () async {
      expect(
        await sent(on: true, localNetworks: false, keepWithinSeconds: 15),
        {'on': true, 'localNetworks': false, 'keepWithinSeconds': 15},
      );
    });

    test('keepTrial is a keep, and only with on true', () async {
      expect(await sent(on: true, keepTrial: 7), {
        'on': true,
        'localNetworks': true,
        'keep': true,
        'trial': 7,
      });
      expect(
        await sent(
          on: true,
          localNetworks: false,
          keepWithinSeconds: 15,
          keepTrial: 9,
        ),
        {
          'on': true,
          'localNetworks': false,
          'keepWithinSeconds': 15,
          'keep': true,
          'trial': 9,
        },
      );
      expect(await sent(on: false, keepWithinSeconds: 15, keepTrial: 9), {
        'on': false,
        'localNetworks': true,
      });
    });

    test('a turn-off with any keep value goes out as a plain off', () async {
      for (final keepWithinSeconds in [0, 15, 61]) {
        expect(
          await sent(
            on: false,
            keepWithinSeconds: keepWithinSeconds,
            keepTrial: 9,
          ),
          {'on': false, 'localNetworks': true},
          reason: '$keepWithinSeconds',
        );
      }
      expect(
        await sent(on: false, localNetworks: false, keepWithinSeconds: 0),
        {'on': false, 'localNetworks': false},
      );
    });
  });

  group('the result', () {
    test('every core code is its own result', () async {
      const named = <int, TrafficBlockResult>{
        0: TrafficBlockResult.applied,
        1: TrafficBlockResult.failed,
        2: TrafficBlockResult.badRequest,
        3: TrafficBlockResult.unsupported,
        4: TrafficBlockResult.noService,
        5: TrafficBlockResult.needsRestart,
        6: TrafficBlockResult.notAutomatic,
      };
      expect(
        TrafficBlockResult.values.map((result) => result.code).toList(),
        named.keys.toList(),
      );
      for (final code in named.keys) {
        GlitchVpnCore.debugSetTrafficBlock = (_) async => code;
        expect(await GlitchVpnCore.setTrafficBlock(on: true), named[code]);
      }
    });

    test('a code the core does not document is failed', () async {
      GlitchVpnCore.debugSetTrafficBlock = (_) async => 9;
      expect(
        await GlitchVpnCore.setTrafficBlock(on: true),
        TrafficBlockResult.failed,
      );
    });

    test(
      'off Windows answers unsupported and does not call the core',
      () async {
        var called = false;
        GlitchVpnCore.debugTrafficBlockPlatform = () => false;
        GlitchVpnCore.debugSetTrafficBlock = (_) async {
          called = true;
          return 0;
        };
        expect(
          await GlitchVpnCore.setTrafficBlock(on: true, keepTrial: 4),
          TrafficBlockResult.unsupported,
        );
        expect(called, isFalse);
      },
    );

    test('a core without SetTrafficBlock answers unsupported', () async {
      GlitchVpnCore.debugSetTrafficBlock = (_) {
        throw ArgumentError("Failed to lookup symbol 'SetTrafficBlock'");
      };
      expect(
        await GlitchVpnCore.setTrafficBlock(on: true),
        TrafficBlockResult.unsupported,
      );
    });
  });

  group('TrafficBlockEvent.tryParse', () {
    test(
      'linkRelay is a service that carries relays, and only when it says so',
      () {
        for (final (json, carries) in [
          ('{"on":true,"linkRelay":true}', true),
          ('{"on":false,"linkRelay":true}', true),
          ('{"on":true,"linkRelay":"true"}', false),
          ('{"on":true}', false),
        ]) {
          expect(TrafficBlockEvent.tryParse(json)!.linkRelay, carries);
        }
      },
    );

    test('every field', () {
      final event = TrafficBlockEvent.tryParse(
        '{"on":true,"localNetworks":false,"error":"bfe down",'
        '"awaitingKeep":15,"notKept":true,"trial":3}',
      );
      expect(event, isNotNull);
      expect(event!.on, isTrue);
      expect(event.localNetworks, isFalse);
      expect(event.error, 'bfe down');
      expect(event.awaitingKeep, 15);
      expect(event.notKept, isTrue);
      expect(event.trial, 3);
    });

    test('a trial that is not a non-negative integer is absent', () {
      final event = TrafficBlockEvent.tryParse(
        '{"on":true,"localNetworks":true,"error":"see \\"trial\\": 2",'
        '"awaitingKeep":15,"trial":-1}',
      )!;
      expect(event.error, 'see "trial": 2');
      expect(event.awaitingKeep, 15);
      expect(event.trial, isNull);
      for (final trial in ['1.5', '"9"', 'true', '18446744073709551615']) {
        expect(
          TrafficBlockEvent.tryParse(
            '{"on":true,"localNetworks":true,"trial":$trial}',
          )!.trial,
          isNull,
          reason: trial,
        );
      }
    });

    test('a missing field takes the empty value', () {
      final event = TrafficBlockEvent.tryParse('{"on":true}')!;
      expect(event.on, isTrue);
      expect(event.localNetworks, isFalse);
      expect(event.error, isNull);
      expect(event.awaitingKeep, isNull);
      expect(event.trial, isNull);
      expect(event.notKept, isFalse);
    });

    test('a 601 with no boolean on is dropped', () {
      for (final json in [
        '{"localNetworks":true}',
        '{"on":null}',
        '{"on":"true"}',
        '{"on":1}',
        '{"on":0}',
      ]) {
        expect(TrafficBlockEvent.tryParse(json), isNull, reason: json);
      }
    });

    test('an unknown field is ignored', () {
      final event = TrafficBlockEvent.tryParse(
        '{"on":true,"localNetworks":true,"later":1}',
      )!;
      expect(event.on, isTrue);
      expect(event.localNetworks, isTrue);
      expect(event.awaitingKeep, isNull);
    });

    test('a zero count and a zero trial are absent, and garbage is null', () {
      final event = TrafficBlockEvent.tryParse(
        '{"on":true,"localNetworks":true,"awaitingKeep":0,"trial":0,"error":""}',
      )!;
      expect(event.awaitingKeep, isNull);
      expect(event.trial, isNull);
      expect(event.error, isNull);
      expect(TrafficBlockEvent.tryParse('not json'), isNull);
      expect(TrafficBlockEvent.tryParse('[1]'), isNull);
      expect(TrafficBlockEvent.tryParse('null'), isNull);
    });
  });

  group('event 601', () {
    test('is its own code', () {
      expect(
        GlitchVpnCoreFfiEventCode.fromCode(601),
        GlitchVpnCoreFfiEventCode.trafficBlockEvent,
      );
      expect(GlitchVpnCoreFfiEventCode.trafficBlockEvent.code, 601);
    });

    test('reaches the channel and is not a log', () async {
      final logs = <VpnLog>[];
      final sub = VpnLogsChannel.instance.stream.listen(logs.add);
      await GlitchVpnCore.debugOnCoreEvent(
        601,
        '{"on":true,"localNetworks":true,"awaitingKeep":15,"trial":4}',
      );
      final event = VpnTrafficBlockChannel.instance.value;
      expect(VpnTrafficBlockChannel.instance.listenable.value, event);
      expect(event?.on, isTrue);
      expect(event?.awaitingKeep, 15);
      expect(event?.trial, 4);
      expect(logs, isEmpty);
      await sub.cancel();
    });

    test('a malformed payload is dropped', () async {
      await GlitchVpnCore.debugOnCoreEvent(
        601,
        '{"on":true,"localNetworks":false}',
      );
      await GlitchVpnCore.debugOnCoreEvent(601, 'not json');
      await GlitchVpnCore.debugOnCoreEvent(601, '{"localNetworks":true}');
      expect(VpnTrafficBlockChannel.instance.value?.localNetworks, isFalse);
      expect(VpnTrafficBlockChannel.instance.value?.on, isTrue);
      expect(
        VpnTrafficBlockChannel.instance.listenable.value?.localNetworks,
        isFalse,
      );
    });

    test('a disconnect leaves the last 601', () async {
      await GlitchVpnCore.debugOnCoreEvent(
        601,
        '{"on":true,"localNetworks":true}',
      );
      await GlitchVpnCore.debugOnCoreEvent(504, '[xray] ended');
      expect(VpnTrafficBlockChannel.instance.value?.on, isTrue);
    });

    test('onTrafficBlockChanged delivers each 601, repeats included', () async {
      final events = <TrafficBlockEvent>[];
      final sub = GlitchVpnCore.instance.onTrafficBlockChanged.listen(
        events.add,
      );
      const first = '{"on":true,"localNetworks":true,"trial":4}';
      const second = '{"on":false,"localNetworks":false}';
      await GlitchVpnCore.debugOnCoreEvent(601, first);
      await GlitchVpnCore.debugOnCoreEvent(601, first);
      await GlitchVpnCore.debugOnCoreEvent(601, second);
      expect(events, hasLength(3));
      expect(events[0].on, isTrue);
      expect(events[0].trial, 4);
      expect(events[1].on, isTrue);
      expect(events[1].trial, 4);
      expect(events[2].on, isFalse);
      expect(events[2].localNetworks, isFalse);
      await sub.cancel();
    });

    test('a null 601 payload is dropped', () async {
      final events = <TrafficBlockEvent>[];
      final sub = GlitchVpnCore.instance.onTrafficBlockChanged.listen(
        events.add,
      );
      await GlitchVpnCore.debugOnCoreEvent(
        601,
        '{"on":true,"localNetworks":true,"trial":4}',
      );
      await GlitchVpnCore.debugOnCoreEvent(601, null);
      expect(events, hasLength(1));
      expect(events.single.trial, 4);
      expect(VpnTrafficBlockChannel.instance.value?.trial, 4);
      await sub.cancel();
    });

    test('502, 506 and 508 keep the last 601', () async {
      await GlitchVpnCore.debugOnCoreEvent(
        601,
        '{"on":true,"localNetworks":false,"trial":2}',
      );
      await GlitchVpnCore.debugOnCoreEvent(502, '[xray] failed');
      await GlitchVpnCore.debugOnCoreEvent(506, 'other core');
      await GlitchVpnCore.debugOnCoreEvent(508, '[service] Reattached');
      final event = VpnTrafficBlockChannel.instance.value;
      expect(event?.on, isTrue);
      expect(event?.localNetworks, isFalse);
      expect(event?.trial, 2);
    });
  });

  group('trafficBlockSupported', () {
    test('reads the trafficBlock feature', () async {
      GlitchVpnCore.debugResetCapabilitiesCache();
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
          '{"engines":["xray"],"features":["trafficBlock"]}';
      expect(await GlitchVpnCore.trafficBlockSupported(), isTrue);

      GlitchVpnCore.debugResetCapabilitiesCache();
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
          '{"engines":["xray"],"features":["hotspotSharing"]}';
      expect(await GlitchVpnCore.trafficBlockSupported(), isFalse);
    });
  });
}
