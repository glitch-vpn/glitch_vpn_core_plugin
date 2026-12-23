import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_server_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';
import 'package:glitch_vpn_core/vpn_traffic_block_channel.dart';

const _channel = MethodChannel('glitch_vpn_core');

const _texts = VpnNotificationTexts(
  title: 'title',
  channel: 'channel',
  connecting: 'connecting',
  connected: 'connected',
  disconnecting: 'disconnecting',
  disconnectAction: 'disconnect',
  byteUnits: VpnByteUnits(
    bytes: 'b',
    kilobytes: 'kb',
    megabytes: 'mb',
    gigabytes: 'gb',
    terabytes: 'tb',
  ),
);

/// The Android service and the core, as far as a session crosses them. An
/// engine's stop reports only when the test says so.
class _Device {
  final steps = <String>[];
  String engine = '';
  int session = 0;
  int startResult = 0;
  String? tunnelRefusal;
  Object? engineEnded;
  int disconnectsTold = 0;
  bool? openedForADisconnect;
  bool proxyMayReplace = true;
  Completer<void>? preparing;
  Completer<void>? starting;

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final named = args['session'] ?? 'the held one';
    switch (call.method) {
      case 'prepareTunnel' || 'startProxySession':
        steps.add(call.method);
        engineEnded = args['engineEnded'];
        openedForADisconnect = args['disconnectAsked'] == true;
        await preparing?.future;
        if (tunnelRefusal != null) {
          throw PlatformException(code: tunnelRefusal!);
        }
        session++;
        final isTunnel = call.method == 'prepareTunnel';
        return {'fd': isTunnel ? 100 + session : null, 'session': session};
      case 'disconnectAsked':
        disconnectsTold++;
      case 'proxyMayReplace':
        return proxyMayReplace;
      case 'stopTunnel':
        steps.add('finalize $named');
      case 'showNotificationPhase' when args['phase'] != 'connected':
        steps.add('${args['phase']} $named');
    }
    return null;
  }

  int stop(String id) {
    steps.add('stop $id');
    unawaited(GlitchVpnCore.debugOnCoreEvent(503, null));
    return 0;
  }

  Future<int> start(
    String id, {
    required String config,
    required int tunFd,
    required String dns,
    required int logLevel,
    Map<String, String> opts = const {},
    Map<String, dynamic>? dnsConfig,
  }) async {
    steps.add('start $id on $tunFd');
    await starting?.future;
    if (startResult == 0) engine = id;
    return startResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final core = GlitchVpnCore.instance;
  final status = VpnStatusChannel.instance;
  late _Device device;
  late List<VpnStatus> statuses;
  late StreamSubscription<VpnStatusUpdate> watching;

  setUp(() {
    device = _Device();
    statuses = [];
    status.emit(VpnStatus.disconnected);
    watching = status.stream.listen((update) => statuses.add(update.status));
    GlitchVpnCore.debugAndroid = true;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: true,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
    GlitchVpnCore.debugRegisterStatus = (_) {};
    GlitchVpnCore.debugReclaimStatus = () {};
    GlitchVpnCore.debugActiveEngine = () => device.engine;
    GlitchVpnCore.debugAskRunningEngine = (_) async => device.engine;
    GlitchVpnCore.debugEngineStop = (id) => device.stop(id);
    GlitchVpnCore.debugEngineStart = device.start;
    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) {};
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
        '{"engines":["xray","mihomo"]}';
    messenger.setMockMethodCallHandler(_channel, (call) {
      // ensureAdmin runs on a Windows test host only.
      if (call.method == 'checkAdmin') return Future.value(true);
      return device.onCall(call);
    });
  });

  tearDown(() async {
    await watching.cancel();
    messenger.setMockMethodCallHandler(_channel, null);
    GlitchVpnCore.debugEngineStart = null;
    GlitchVpnCore.debugEngineStop = null;
    GlitchVpnCore.debugSetTun2SocksConfig = null;
    GlitchVpnCore.debugRegisterStatus = null;
    GlitchVpnCore.debugReclaimStatus = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugAskRunningEngine = null;
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugWindowsInitialization = null;
    GlitchVpnCore.debugResetInitialization();
    GlitchVpnCore.debugAndroid = false;
    status.emit(VpnStatus.disconnected);
  });

  Future<void> event(int code, [String? message]) =>
      GlitchVpnCore.debugOnCoreEvent(code, message);

  Future<void> connect(
    VpnEngine engine, {
    bool replace = false,
    int? proxyPort,
    String geoAssetsDir = '',
  }) => core.connect(
    engine: engine,
    config: 'sample',
    notification: _texts,
    proxyPort: proxyPort,
    geoAssetsDir: geoAssetsDir,
    replace: replace,
  );

  Future<void> engineUp() async {
    await event(500);
    await event(501);
  }

  Future<void> engineStopped() {
    device.engine = '';
    return event(504);
  }

  Future<void> sessionUp(VpnEngine engine, {int? proxyPort}) async {
    await connect(engine, proxyPort: proxyPort);
    await engineUp();
    device.steps.clear();
    statuses.clear();
  }

  // Lets a call run on to its next wait on the core or the service.
  Future<void> turns() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  Matcher refused(String code) => throwsA(
    isA<PlatformException>().having((error) => error.code, 'code', code),
  );

  for (final (from, to) in [
    (VpnEngine.xray, VpnEngine.xray),
    (VpnEngine.xray, VpnEngine.mihomo),
    (VpnEngine.mihomo, VpnEngine.xray),
  ]) {
    test('a tunnel takes the place of another, $from to $to', () async {
      await sessionUp(from);

      final replacing = connect(to, replace: true);
      await turns();
      expect(device.steps, ['replacing 1', 'stop ${from.name}']);
      await engineStopped();
      await replacing;
      await engineUp();

      expect(device.steps, [
        'replacing 1',
        'stop ${from.name}',
        'prepareTunnel',
        'start ${to.name} on 102',
      ]);
      expect(device.engineEnded, isTrue);
      expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
    });
  }

  for (final (name, from, to, opened) in [
    ('a proxy of a tunnel', null, 1080, 'startProxySession'),
    ('a tunnel of a proxy', 1080, null, 'prepareTunnel'),
  ]) {
    test('takes the place, $name', () async {
      await sessionUp(VpnEngine.xray, proxyPort: from);

      final replacing = connect(VpnEngine.xray, replace: true, proxyPort: to);
      await turns();
      await engineStopped();
      await replacing;
      await engineUp();

      expect(device.steps, [
        'replacing 1',
        'stop xray',
        opened,
        'start xray on ${to == null ? 102 : -1}',
      ]);
      expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
    });
  }

  test('with no session it is a plain connect', () async {
    await connect(VpnEngine.xray, replace: true);
    expect(device.steps, ['prepareTunnel', 'start xray on 101']);
  });

  test('a connect that does not ask for it leaves the session alone', () async {
    await sessionUp(VpnEngine.xray);
    await expectLater(connect(VpnEngine.xray), refused('BUSY'));
    expect(device.steps, isEmpty);
    expect(statuses, isEmpty);
  });

  test("the old session's data goes as the replace begins", () async {
    await sessionUp(VpnEngine.xray);
    await event(300, '{"rx":5}');
    await event(
      302,
      '{"engine":"xray","servers":[{"index":0,"host":"vpn.example"}]}',
    );

    final replacing = connect(VpnEngine.xray, replace: true);
    await turns();
    await event(300, '{"rx":9}');
    expect(VpnStatsChannel.instance.value.downloadBytes, 0);
    expect(VpnServerChannel.instance.value, isNull);
    await engineStopped();
    await replacing;
  });

  group('the end of an older session', () {
    test('does nothing before the new engine starts', () async {
      await sessionUp(VpnEngine.xray);
      device.preparing = Completer();

      final replacing = connect(VpnEngine.mihomo, replace: true);
      await turns();
      await event(501);
      await event(502, '[Xray] Failed to start: late');
      await engineStopped();
      await turns();
      expect(device.steps.last, 'prepareTunnel');
      await event(502, '[Xray] Failed to start: late');
      await event(504);
      device.preparing!.complete();
      await replacing;
      await engineUp();

      expect(device.steps.where((step) => step.startsWith('finalize')), []);
      expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
    });

    test('is waited for while the core still counts its start', () async {
      await sessionUp(VpnEngine.xray);

      final replacing = connect(VpnEngine.xray, replace: true);
      await turns();
      await event(504);
      await turns();
      expect(device.steps.last, 'stop xray');
      await event(502, '[Xray] Failed to start: late');
      device.engine = '';
      await replacing;
      await engineUp();

      expect(device.steps.last, 'start xray on 102');
      expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
    });

    test('that leaves its TUN open gives the next one another', () async {
      await sessionUp(VpnEngine.xray);
      for (final (report, ended) in [
        ('[Xray] Disconnected: TUN still open', false),
        ('[Xray] Disconnected', true),
      ]) {
        final replacing = connect(VpnEngine.xray, replace: true);
        await turns();
        device.engine = '';
        await event(504, report);
        await replacing;
        await engineUp();
        expect(device.engineEnded, ended, reason: report);
      }
    });

    testWidgets('that outlasts the wait does not end the new one', (
      tester,
    ) async {
      await sessionUp(VpnEngine.xray);

      var replaced = false;
      unawaited(
        connect(
          VpnEngine.xray,
          replace: true,
        ).whenComplete(() => replaced = true),
      );
      for (var i = 0; i < 40 && !replaced; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(replaced, isTrue);
      expect(device.steps.last, 'start xray on 102');
      expect(device.engineEnded, isFalse);
      await event(500);
      await event(504);
      await event(501);
      expect(status.value.status, VpnStatus.connected);

      await core.disconnect();
      await event(504);
      expect(statuses, [
        VpnStatus.connecting,
        VpnStatus.connected,
        VpnStatus.disconnecting,
        VpnStatus.disconnected,
      ]);
      expect(device.steps.last, 'stop xray');
    });
  });

  group('an error of an engine that outlasts the wait', () {
    late Future<void> replacing;

    // Both kinds of running session: up, and with its engine still starting.
    Future<void> replacePastTheWait(
      WidgetTester tester, {
      required bool connected,
    }) async {
      await connect(VpnEngine.xray);
      await event(500);
      if (connected) await event(501);
      device.steps.clear();
      statuses.clear();
      device.starting = Completer();
      replacing = connect(VpnEngine.xray, replace: true);
      for (
        var i = 0;
        i < 40 && device.steps.lastOrNull != 'start xray on 102';
        i++
      ) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(device.steps.last, 'start xray on 102');
    }

    Future<void> lateError(WidgetTester tester) async {
      final handled = event(502, '[Xray] Failed to start: late');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await handled;
    }

    for (final connected in [true, false]) {
      final running = connected ? 'connected' : 'connecting';
      testWidgets('is not of the start asked over a $running one', (
        tester,
      ) async {
        await replacePastTheWait(tester, connected: connected);
        device.engine = '';
        await event(502, '[Xray] Failed to start: late');
        await event(504);
        device.starting!.complete();
        await replacing;
        await engineUp();

        expect(device.steps.last, 'start xray on 102');
        expect(status.value.status, VpnStatus.connected);
        expect(statuses, isNot(contains(VpnStatus.error)));
      });
    }

    testWidgets('is not of the start asked after its stop alone reported', (
      tester,
    ) async {
      await sessionUp(VpnEngine.xray);
      device.starting = Completer();
      replacing = connect(VpnEngine.xray, replace: true);
      await tester.pump();
      await event(504);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(device.steps.last, 'start xray on 102');
      device.engine = '';
      await event(502, '[Xray] Failed to start: late');
      device.starting!.complete();
      await replacing;
      await engineUp();

      expect(device.steps.last, 'start xray on 102');
      expect(statuses, isNot(contains(VpnStatus.error)));
    });

    testWidgets('does not end the new session once that is up', (tester) async {
      await replacePastTheWait(tester, connected: true);
      device.starting!.complete();
      await replacing;
      await engineUp();
      await lateError(tester);

      expect(device.steps.last, 'start xray on 102');
      expect(status.value.status, VpnStatus.connected);
    });

    testWidgets('leaves the new engine time to come up', (tester) async {
      await replacePastTheWait(tester, connected: false);
      device.starting!.complete();
      await replacing;
      await event(500);
      final late = event(502, '[Xray] Failed to start: late');
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(status.value.status, VpnStatus.connecting);
      await event(501);
      await tester.pump(const Duration(seconds: 1));
      await late;

      expect(device.steps.last, 'start xray on 102');
      expect(status.value.status, VpnStatus.connected);
    });

    testWidgets("does not hide the new engine's own", (tester) async {
      await replacePastTheWait(tester, connected: true);
      device.starting!.complete();
      await replacing;
      await event(500);
      final late = event(502, '[Xray] Failed to start: late');
      await tester.pump(const Duration(milliseconds: 100));
      final own = event(502, '[Xray] Failed to start: no geo file');
      device.engine = '';
      await tester.pump(const Duration(milliseconds: 100));
      await late;
      await own;

      expect(device.steps.last, 'start xray on 102');
      expect(statuses, [VpnStatus.connecting, VpnStatus.error]);
      expect(status.value.reason, '[Xray] Failed to start: no geo file');
    });

    testWidgets('says nothing over a connect past a stuck stop', (
      tester,
    ) async {
      await sessionUp(VpnEngine.xray);
      await core.disconnect();
      device.starting = Completer();
      final connecting = connect(VpnEngine.xray);
      for (
        var i = 0;
        i < 40 && device.steps.lastOrNull != 'start xray on 102';
        i++
      ) {
        await tester.pump(const Duration(seconds: 1));
      }
      device.engine = '';
      await event(502, '[Xray] Failed to stop: late');
      device.starting!.complete();
      await connecting;
      await engineUp();

      expect(device.steps.last, 'start xray on 102');
      expect(status.value.status, VpnStatus.connected);
      expect(statuses, isNot(contains(VpnStatus.error)));
    });
  });

  group('the hold between sessions', () {
    const held = 'ask {"holdSeconds":30,"localNetworks":true}';
    const letGo = 'ask {"holdSeconds":0}';
    late int answer;

    setUp(() {
      answer = 0;
      GlitchVpnCore.debugResetInitialization();
      GlitchVpnCore.debugAndroid = false;
      GlitchVpnCore.debugWindowsInitialization = (
        isDebug: false,
        setUseServiceIPC: (_) {},
        initialize: () async {},
      );
      GlitchVpnCore.debugSetTrafficBlock = (request) async {
        device.steps.add('ask $request');
        return answer;
      };
    });

    tearDown(() {
      GlitchVpnCore.debugSetTrafficBlock = null;
      VpnTrafficBlockChannel.instance.debugClear();
    });

    Future<void> replaced({int? proxyPort}) async {
      final replacing = connect(
        VpnEngine.xray,
        replace: true,
        proxyPort: proxyPort,
      );
      await turns();
      await engineStopped();
      await replacing;
      await engineUp();
      expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
    }

    test('stands from before the one stop until the start ends it', () async {
      await sessionUp(VpnEngine.xray);
      await replaced();
      expect(device.steps, [held, 'stop xray', 'start xray on -1']);
    });

    test(
      'keeps the local networks, whatever the traffic block would',
      () async {
        await event(601, '{"on":false,"localNetworks":false}');
        await sessionUp(VpnEngine.xray);
        await replaced();
        expect(device.steps.first, held);
      },
    );

    for (final code in [1, 2, 3, 4, 5]) {
      test('that is refused with $code does not stop the replace', () async {
        answer = code;
        await sessionUp(VpnEngine.xray);
        await replaced();
        expect(device.steps, [held, 'stop xray', 'start xray on -1']);
      });
    }

    test('that cannot be asked does not stop the replace', () async {
      GlitchVpnCore.debugSetTrafficBlock = (_) async => throw StateError('x');
      await sessionUp(VpnEngine.xray);
      await replaced();
      expect(device.steps, ['stop xray', 'start xray on -1']);
    });

    test('is let go when the replace gives up before the start', () async {
      await sessionUp(VpnEngine.xray);
      GlitchVpnCore.debugSetTun2SocksConfig =
          ({required mtu, required udpTimeoutSeconds}) => throw StateError('x');
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        throwsStateError,
      );
      await turns();
      await engineStopped();
      await replacing;
      expect(device.steps.take(3), [held, 'stop xray', letGo]);
      expect(device.steps.where((step) => step.startsWith('st')), [
        'stop xray',
      ]);
    });

    test('is not let go when it was never held', () async {
      answer = 4;
      await sessionUp(VpnEngine.xray);
      GlitchVpnCore.debugSetTun2SocksConfig =
          ({required mtu, required udpTimeoutSeconds}) => throw StateError('x');
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        throwsStateError,
      );
      await turns();
      await engineStopped();
      await replacing;
      expect(device.steps, isNot(contains(letGo)));
    });

    test('is let go by a disconnect, which stops nothing again', () async {
      await sessionUp(VpnEngine.xray);
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        refused('REPLACE_CANCELLED'),
      );
      await turns();
      final disconnecting = core.disconnect();
      await turns();
      expect(device.steps, [held, 'stop xray']);
      await engineStopped();
      await replacing;
      await disconnecting;
      expect(device.steps.take(3), [held, 'stop xray', letGo]);
      expect(device.steps.where((step) => step == 'stop xray'), hasLength(1));
      expect(status.value.status, VpnStatus.disconnected);
    });

    test('is let go by a disconnect after the old engine stopped', () async {
      await sessionUp(VpnEngine.xray);
      late Future<void> disconnecting;
      GlitchVpnCore.debugSetTun2SocksConfig =
          ({required mtu, required udpTimeoutSeconds}) {
            disconnecting = core.disconnect();
          };
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        refused('REPLACE_CANCELLED'),
      );
      await turns();
      await engineStopped();
      await replacing;
      await disconnecting;
      expect(device.steps.take(3), [held, 'stop xray', letGo]);
      expect(device.steps.where((step) => step.startsWith('st')), [
        'stop xray',
      ]);
      expect(statuses, [VpnStatus.connecting, VpnStatus.disconnected]);
    });

    test('is left to a start the core refuses', () async {
      await sessionUp(VpnEngine.xray);
      device.startResult = 1;
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        refused('XRAY_START_FAILED'),
      );
      await turns();
      await engineStopped();
      await replacing;
      expect(device.steps, [held, 'stop xray', 'start xray on -1']);
    });

    testWidgets('sees one stop when that stop is never reported', (
      tester,
    ) async {
      await sessionUp(VpnEngine.xray);
      final replacing = connect(VpnEngine.xray, replace: true);
      for (
        var i = 0;
        i < 40 && device.steps.lastOrNull != 'start xray on -1';
        i++
      ) {
        await tester.pump(const Duration(seconds: 1));
      }
      await replacing;
      expect(device.steps, [held, 'stop xray', 'start xray on -1']);
    });

    test('is asked when a proxy takes the place of a tunnel', () async {
      await sessionUp(VpnEngine.xray);
      await replaced(proxyPort: 1080);
      expect(device.steps, [held, 'stop xray', 'start xray on -1']);
    });

    test("is not asked over a proxy session of the app's process", () async {
      await sessionUp(VpnEngine.xray, proxyPort: 1080);
      await replaced();
      expect(device.steps, ['stop xray', 'start xray on -1']);
    });

    test('is not asked on Android', () async {
      GlitchVpnCore.debugResetInitialization();
      GlitchVpnCore.debugAndroid = true;
      GlitchVpnCore.debugWindowsInitialization = (
        isDebug: true,
        setUseServiceIPC: (_) {},
        initialize: () async {},
      );
      await sessionUp(VpnEngine.xray);
      await replaced();
      expect(device.steps.where((step) => step.startsWith('ask')), isEmpty);
    });
  });

  test(
    'a plain connect that fails on the way leaves no interface up',
    () async {
      GlitchVpnCore.debugSetTun2SocksConfig =
          ({required mtu, required udpTimeoutSeconds}) => throw StateError('x');
      await expectLater(connect(VpnEngine.xray), throwsStateError);
      expect(device.steps, isEmpty);
      expect(status.value.status, VpnStatus.error);
    },
  );

  group('a replace refused before it begins leaves the session running:', () {
    Future<void> refusedOver(
      String code,
      Future<void> Function() replace,
    ) async {
      await sessionUp(VpnEngine.xray);
      await expectLater(replace(), refused(code));
      expect(device.steps, isEmpty);
      expect(statuses, isEmpty);
      expect(status.value.status, VpnStatus.connected);

      await event(504);
      expect(statuses, [VpnStatus.disconnected]);
    }

    Future<void> replace({
      VpnEngine engine = VpnEngine.xray,
      String balancerStrategy = '',
      String domainStrategy = '',
      VpnRouting? routing,
      String geoAssetsDir = '',
      int? proxyPort,
    }) => core.connect(
      engine: engine,
      config: 'sample',
      notification: _texts,
      balancerStrategy: balancerStrategy,
      domainStrategy: domainStrategy,
      routing: routing,
      geoAssetsDir: geoAssetsDir,
      proxyPort: proxyPort,
      replace: true,
    );

    for (final (code, refusedReplace) in [
      ('RELATIVE_GEO_PATH', () => replace(geoAssetsDir: 'geo')),
      ('INVALID_PROXY_PORT', () => replace(proxyPort: 70000)),
      ('UNSUPPORTED_STRATEGY', () => replace(balancerStrategy: 'url-test')),
      (
        'UNSUPPORTED_DOMAIN_STRATEGY',
        () => replace(engine: VpnEngine.mihomo, domainStrategy: 'ipifnonmatch'),
      ),
      (
        'ROUTE_TARGETS_NOT_IN_BUILD',
        () => replace(
          routing: const VpnRouting(
            targets: VpnRouteTargets(
              servers: [VpnRouteServer(id: 'a', link: 'sample')],
            ),
          ),
        ),
      ),
    ]) {
      test(code, () => refusedOver(code, refusedReplace));
    }

    test('an engine this build lacks', () async {
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
          '{"engines":["xray"]}';
      await refusedOver(
        'ENGINE_NOT_IN_BUILD',
        () => replace(engine: VpnEngine.mihomo),
      );
    });

    test('a proxy that always-on forbids', () async {
      device.proxyMayReplace = false;
      await refusedOver(
        'ALWAYS_ON_REQUIRES_VPN',
        () => replace(proxyPort: 1080),
      );
    });

    test('a proxy, with its credentials', () async {
      await sessionUp(VpnEngine.xray, proxyPort: 1080);
      final credentials = core.proxyCredentials;
      await expectLater(
        replace(geoAssetsDir: 'geo'),
        refused('RELATIVE_GEO_PATH'),
      );
      expect(credentials, isNotNull);
      expect(core.proxyCredentials, credentials);
      expect(device.steps, isEmpty);
    });
  });

  test('a session that ends during the checks is not replaced', () async {
    await sessionUp(VpnEngine.xray);
    final checking = Completer<String>();
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugCapabilitiesJsonProvider = () => checking.future;
    final replacing = connect(VpnEngine.xray, replace: true);
    await turns();
    await engineStopped();
    checking.complete('{"engines":["xray","mihomo"]}');
    await replacing;
    expect(device.steps, ['prepareTunnel', 'start xray on 102']);
  });

  group('a replace that fails lets the interface go and says so once:', () {
    Future<void> replaceFails(Matcher failure) async {
      final replacing = connect(VpnEngine.mihomo, replace: true);
      final failed = expectLater(replacing, failure);
      await turns();
      await engineStopped();
      await failed;
    }

    tearDown(() {
      expect(statuses, [VpnStatus.connecting, VpnStatus.error]);
    });

    test('a refused interface', () async {
      await sessionUp(VpnEngine.xray);
      device.tunnelRefusal = 'DENIED';
      await replaceFails(refused('DENIED'));
      expect(device.steps.skip(2), ['prepareTunnel', 'finalize 1']);
      expect(status.value.reason, 'prepareTunnel error: DENIED');
    });

    test('an engine the core refuses', () async {
      await sessionUp(VpnEngine.xray);
      device.startResult = 1;
      await replaceFails(refused('MIHOMO_START_FAILED'));
      expect(device.steps.skip(2), [
        'prepareTunnel',
        'start mihomo on 102',
        'finalize 2',
      ]);
    });

    test('an engine that does not start', () async {
      await sessionUp(VpnEngine.xray);
      final replacing = connect(VpnEngine.mihomo, replace: true);
      await turns();
      await engineStopped();
      await replacing;
      await event(500);
      await event(502, '[mihomo] Failed to start: no geo file');
      expect(device.steps.last, 'start mihomo on 102');
      expect(status.value.reason, '[mihomo] Failed to start: no geo file');
    });

    test('anything unforeseen', () async {
      await sessionUp(VpnEngine.xray);
      GlitchVpnCore.debugSetTun2SocksConfig =
          ({required mtu, required udpTimeoutSeconds}) => throw StateError('x');
      final replacing = expectLater(
        connect(VpnEngine.xray, replace: true),
        throwsStateError,
      );
      await turns();
      await engineStopped();
      await replacing;
      expect(device.steps, ['replacing 1', 'stop xray', 'finalize 1']);
    });
  });

  group('the service is told of a disconnect', () {
    test('before it waits for its turn', () async {
      await sessionUp(VpnEngine.xray);
      final replacing = expectLater(
        connect(VpnEngine.mihomo, replace: true),
        refused('REPLACE_CANCELLED'),
      );
      await turns();
      final disconnecting = core.disconnect();
      await turns();
      expect(device.disconnectsTold, 1);
      expect(device.steps, isNot(contains(startsWith('disconnecting'))));
      await engineStopped();
      await replacing;
      await disconnecting;
    });

    for (final (kind, proxyPort) in [('tunnel', null), ('proxy', 1080)]) {
      test('by the $kind that opens before its turn', () async {
        final connecting = connect(VpnEngine.xray, proxyPort: proxyPort);
        final disconnecting = core.disconnect();
        await connecting;
        expect(device.openedForADisconnect, isTrue);
        await disconnecting;
        await engineStopped();

        await connect(VpnEngine.xray, proxyPort: proxyPort);
        expect(device.openedForADisconnect, isFalse);
      });
    }

    test('only when there is something to end', () async {
      await core.disconnect();
      expect(device.disconnectsTold, 0);
    });
  });

  group('a disconnect during a replace', () {
    test('ends both while the old engine stops', () async {
      await sessionUp(VpnEngine.xray);

      final replacing = expectLater(
        connect(VpnEngine.mihomo, replace: true),
        refused('REPLACE_CANCELLED'),
      );
      await turns();
      final disconnecting = core.disconnect();
      await engineStopped();
      await replacing;
      await disconnecting;

      expect(device.steps, ['replacing 1', 'stop xray', 'finalize 1']);
      expect(statuses, [VpnStatus.connecting, VpnStatus.disconnected]);
    });

    for (final (opened, proxyPort) in [
      ('prepareTunnel', null),
      ('startProxySession', 1080),
    ]) {
      test('starts no engine after $opened', () async {
        await sessionUp(VpnEngine.xray);
        device.preparing = Completer();

        final replacing = expectLater(
          connect(VpnEngine.mihomo, replace: true, proxyPort: proxyPort),
          refused('REPLACE_CANCELLED'),
        );
        await turns();
        await engineStopped();
        await turns();
        expect(device.steps.last, opened);
        final disconnecting = core.disconnect();
        device.preparing!.complete();
        await replacing;
        await disconnecting;

        expect(device.steps.skip(2), [opened, 'finalize 2']);
        expect(statuses, [VpnStatus.connecting, VpnStatus.disconnected]);
      });
    }

    test('ends the new session once its engine was asked to start', () async {
      await sessionUp(VpnEngine.xray);
      device.starting = Completer();

      final replacing = connect(VpnEngine.mihomo, replace: true);
      await turns();
      await engineStopped();
      await turns();
      expect(device.steps.last, 'start mihomo on 102');
      final disconnecting = core.disconnect();
      device.starting!.complete();
      await replacing;
      await disconnecting;
      await engineStopped();

      expect(device.steps.skip(2), [
        'prepareTunnel',
        'start mihomo on 102',
        'disconnecting 2',
        'stop mihomo',
      ]);
      expect(statuses, [
        VpnStatus.connecting,
        VpnStatus.disconnecting,
        VpnStatus.disconnected,
      ]);
    });
  });

  test('two replaces in a row run one after the other', () async {
    await sessionUp(VpnEngine.xray);

    final first = connect(VpnEngine.mihomo, replace: true);
    final second = connect(VpnEngine.xray, replace: true);
    await turns();
    await engineStopped();
    await first;
    await turns();
    // The first one's engine comes up while it is already being stopped.
    await engineUp();
    await engineStopped();
    await second;
    await engineUp();

    expect(device.steps, [
      'replacing 1',
      'stop xray',
      'prepareTunnel',
      'start mihomo on 102',
      'replacing 2',
      'stop mihomo',
      'prepareTunnel',
      'start xray on 103',
    ]);
    expect(statuses, [VpnStatus.connecting, VpnStatus.connected]);
  });

  test('initialize() during a replace says nothing of the session', () async {
    await sessionUp(VpnEngine.xray);

    final replacing = connect(VpnEngine.xray, replace: true);
    await turns();
    await GlitchVpnCore.initialize();
    expect(statuses, [VpnStatus.connecting]);
    await engineStopped();
    await GlitchVpnCore.initialize();
    expect(statuses, [VpnStatus.connecting]);
    await replacing;
  });
}
