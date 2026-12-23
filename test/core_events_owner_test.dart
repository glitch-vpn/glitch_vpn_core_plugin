import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/src/core_status_port.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final status = VpnStatusChannel.instance;
  late List<String> steps;
  late String engine;
  late List<Map<String, String>> starts;
  late List<int> namedStops;
  late bool held;
  late CoreStatusPort port;
  // What the core sends once the native side has pointed it at this isolate.
  late void Function(SendPort port) onOffer;

  Future<void> event(int code, [String? message]) =>
      GlitchVpnCore.debugOnCoreEvent(code, message);

  setUp(() {
    steps = [];
    engine = '';
    starts = [];
    namedStops = [];
    held = true;
    onOffer = (_) {};
    port = CoreStatusPort((offered) async {
      steps.add('offer');
      onOffer(offered);
    });
    status.emit(VpnStatus.disconnected);
    GlitchVpnCore.debugAndroid = true;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: true,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
    GlitchVpnCore.debugStatusPort = port;
    GlitchVpnCore.debugActiveEngine = () {
      steps.add('read');
      return engine;
    };
    GlitchVpnCore.debugEngineStop = (_) => 0;
    GlitchVpnCore.debugEngineStopSession = (session) {
      namedStops.add(session);
      return 0;
    };
    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) {};
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
        '{"engines":["xray","mihomo"]}';
    GlitchVpnCore.debugEngineStart =
        (
          id, {
          required config,
          required tunFd,
          required dns,
          required logLevel,
          opts = const {},
          dnsConfig,
        }) async {
          engine = id;
          starts.add(opts);
          return 0;
        };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'checkAdmin':
          return true;
        case 'prepareTunnel':
          return {'fd': 7, 'session': 3};
        case 'holdsSession':
          expect(call.arguments, 3);
          return held;
        case 'stopTunnel':
          steps.add('finalize');
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    port.close();
    GlitchVpnCore.debugStatusPort = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugEngineStop = null;
    GlitchVpnCore.debugEngineStopSession = null;
    GlitchVpnCore.debugEngineStart = null;
    GlitchVpnCore.debugSetTun2SocksConfig = null;
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugWindowsInitialization = null;
    GlitchVpnCore.debugResetInitialization();
    GlitchVpnCore.debugResetStopClock();
    GlitchVpnCore.debugAndroid = false;
    status.emit(VpnStatus.disconnected);
  });

  Future<void> connect() => GlitchVpnCore.instance.connect(
    engine: VpnEngine.xray,
    config: 'sample',
    notification: _texts,
  );

  test('the running engine is read before the core is heard', () async {
    engine = 'xray';
    onOffer = (port) => port.send([500, '[Xray] Connecting']);
    final seen = <VpnStatus>[];
    final watching = status.stream.listen((update) => seen.add(update.status));
    addTearDown(watching.cancel);
    await Future.wait([GlitchVpnCore.initialize(), GlitchVpnCore.initialize()]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(steps, ['offer', 'read']);
    expect(seen, [VpnStatus.connected, VpnStatus.connecting]);
  });

  test('a read during a disconnect does not take it back', () async {
    engine = 'xray';
    await GlitchVpnCore.initialize();
    await GlitchVpnCore.instance.disconnect();
    await GlitchVpnCore.initialize();
    expect(status.value.status, VpnStatus.disconnecting);
  });

  test('a read during a start does not say that it is up', () async {
    engine = 'xray';
    await GlitchVpnCore.initialize();
    await event(500);
    await GlitchVpnCore.initialize();
    expect(status.value.status, VpnStatus.connecting);
  });

  test('connect and disconnect do not take the events', () async {
    await GlitchVpnCore.initialize();
    await connect();
    await GlitchVpnCore.instance.disconnect();
    expect(steps.where((step) => step != 'read'), ['offer']);
  });

  test('a replay is asked for, not taken', () async {
    await connect();
    await event(501);
    steps.clear();
    // The end of a change this isolate knows nothing of.
    await event(
      510,
      jsonEncode({
        'id': 'unknown',
        'instance': 'core',
        'revision': 1,
        'phase': 'failed',
        'engine': 'xray',
        'from': 'xray',
        'reason': 'restore',
      }),
    );
    expect(steps, ['offer']);
  });

  test('a start that another isolate heard out ends as connected', () async {
    await connect();
    expect(status.value.status, VpnStatus.connecting);
    const up = MethodCall('sessionConnected');
    await GlitchVpnCore.debugOnNativeCall(up);
    expect(status.value.status, VpnStatus.connected);

    await event(504);
    await GlitchVpnCore.debugOnNativeCall(up);
    expect(status.value.status, VpnStatus.disconnected);
  });

  test('a start whose session the service let go meanwhile is stopped by '
      'name and ends', () async {
    await connect();
    expect(namedStops, isEmpty);
    expect(status.value.status, VpnStatus.connecting);

    await event(504);
    held = false;
    await connect();
    expect(namedStops, [3]);
    expect(status.value.status, VpnStatus.disconnected);
  });

  test('a start whose session is gone ends though its stop cannot be '
      'asked', () async {
    held = false;
    GlitchVpnCore.debugEngineStopSession = (_) => throw StateError('isolate');
    await connect();
    expect(status.value.status, VpnStatus.disconnected);
  });

  test('a start that failed before its answer keeps the reason', () async {
    held = false;
    final accepting = GlitchVpnCore.debugEngineStart!;
    GlitchVpnCore.debugEngineStart =
        (
          id, {
          required config,
          required tunFd,
          required dns,
          required logLevel,
          opts = const {},
          dnsConfig,
        }) async {
          await event(502, '[Xray] Failed to start: no geo file');
          return accepting(
            id,
            config: config,
            tunFd: tunFd,
            dns: dns,
            logLevel: logLevel,
            opts: opts,
          );
        };
    await connect();
    expect(status.value.status, VpnStatus.error);
    expect(status.value.reason, '[Xray] Failed to start: no geo file');
  });

  group('the end of a session', () {
    Future<void> sessionEnded() =>
        GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));

    test('is told to the service by the name a start gave', () async {
      await connect();
      expect(starts.single['platformSession'], '3');
      await event(501);
      await event(504);
      expect(steps, isNot(contains('finalize')));
      expect(status.value.status, VpnStatus.disconnected);
    });

    test('ends a failing start that was read as running', () async {
      engine = 'xray';
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      await sessionEnded();
      expect(status.value.status, VpnStatus.disconnected);
    });

    for (final last in [500, 501, 503]) {
      test('ends a session known from its events alone, after $last', () async {
        await GlitchVpnCore.initialize();
        await event(500);
        if (last != 500) await event(last);
        await sessionEnded();
        expect(status.value.status, VpnStatus.disconnected);
      });
    }

    test('ends a disconnect that another isolate heard out, which then asks '
        'for no second stop', () async {
      engine = 'xray';
      await GlitchVpnCore.initialize();
      await GlitchVpnCore.instance.disconnect();
      expect(status.value.status, VpnStatus.disconnecting);

      await sessionEnded();
      expect(status.value.status, VpnStatus.disconnected);
      GlitchVpnCore.debugNow = () =>
          DateTime.now().add(GlitchVpnCore.stopReportLimit * 2);
      await GlitchVpnCore.instance.disconnect();
      expect(steps, isNot(contains('finalize')));
    });

    test('leaves the start this isolate is making alone', () async {
      final accepting = GlitchVpnCore.debugEngineStart!;
      GlitchVpnCore.debugEngineStart =
          (
            id, {
            required config,
            required tunFd,
            required dns,
            required logLevel,
            opts = const {},
            dnsConfig,
          }) async {
            await sessionEnded();
            return accepting(
              id,
              config: config,
              tunFd: tunFd,
              dns: dns,
              logLevel: logLevel,
              opts: opts,
            );
          };
      await connect();
      expect(status.value.status, VpnStatus.connecting);
    });

    test('takes the reason that comes after it', () async {
      await connect();
      await sessionEnded();
      expect(status.value.status, VpnStatus.disconnected);
      await event(502, '[Xray] Failed to start: no geo file');
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, '[Xray] Failed to start: no geo file');
      expect(steps, isNot(contains('finalize')));
    });

    test('lets the core say first why it ended', () async {
      await connect();
      port.close();
      port = CoreStatusPort(
        (offered) => offered.send([502, '[Xray] Failed to start: no geo file']),
      );
      port.open(GlitchVpnCore.debugOnCoreEvent);
      await sessionEnded();
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, '[Xray] Failed to start: no geo file');
    });
  });
}
