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
  late CoreStatusPort port;
  // What the core sends once the native side has pointed it at this isolate.
  late void Function(SendPort port) onOffer;

  Future<void> event(int code, [String? message]) =>
      GlitchVpnCore.debugOnCoreEvent(code, message);

  setUp(() {
    steps = [];
    engine = '';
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
          return 0;
        };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'checkAdmin':
          return true;
        case 'prepareTunnel':
          return {'fd': 7, 'session': 3};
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
}
