import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';

const _channel = MethodChannel('glitch_vpn_core');
const _texts = VpnNotificationTexts(
  title: 'Proxy',
  channel: 'Connection status',
  connecting: 'Connecting',
  connected: 'Connected',
  disconnecting: 'Disconnecting',
  disconnectAction: 'Disconnect',
  byteUnits: VpnByteUnits(
    bytes: 'B',
    kilobytes: 'KB',
    megabytes: 'MB',
    gigabytes: 'GB',
    terabytes: 'TB',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final core = GlitchVpnCore.instance;
  late List<String> calls;
  late int engineResult;
  String? refusal;
  Object? kind;

  setUp(() {
    calls = [];
    engineResult = 0;
    refusal = null;
    kind = null;
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    GlitchVpnCore.debugAndroid = true;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: true,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
    GlitchVpnCore.debugRegisterStatus = (_) {};
    GlitchVpnCore.debugActiveEngine = () => '';
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
        '{"engines":["xray","mihomo"]}';
    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) {};
    GlitchVpnCore.debugEngineStart =
        (
          engine, {
          required config,
          required tunFd,
          required dns,
          required logLevel,
          opts = const {},
          dnsConfig,
        }) async {
          calls.add(engine);
          expect(tunFd, -1);
          expect(opts['proxyPort'], '10808');
          expect(opts['proxyUser'], 'test-user');
          expect(opts['proxyPass'], 'test-pass');
          return engineResult;
        };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'engineHomeDir') return null;
      calls.add(call.method);
      if (call.method == 'startProxySession') {
        expect(call.arguments, {'notification': _texts.toMap()});
        if (refusal != null) throw PlatformException(code: refusal!);
        kind = 'proxy';
      }
      if (call.method == 'stopTunnel') kind = null;
      if (call.method == 'sessionKind') return kind;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    GlitchVpnCore.debugEngineStart = null;
    GlitchVpnCore.debugSetTun2SocksConfig = null;
    GlitchVpnCore.debugRegisterStatus = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugWindowsInitialization = null;
    GlitchVpnCore.debugResetInitialization();
    GlitchVpnCore.debugAndroid = false;
  });

  Future<void> connect(VpnEngine engine) => core.connect(
    engine: engine,
    config: 'sample',
    notification: _texts,
    proxyPort: 10808,
    proxyUser: 'test-user',
    proxyPass: 'test-pass',
  );

  Matcher throwsCode(String code) => throwsA(
    isA<PlatformException>().having((error) => error.code, 'code', code),
  );

  for (final engine in VpnEngine.values) {
    test('starts the service before the ${engine.name} proxy engine', () async {
      await connect(engine);
      expect(calls, ['startProxySession', engine.name]);
      expect(await GlitchVpnCore.sessionKind(), VpnSessionKind.proxy);
    });
  }

  test('a refused foreground start leaves the engine stopped', () async {
    refusal = 'FOREGROUND_SERVICE_START_NOT_ALLOWED';
    await expectLater(connect(VpnEngine.xray), throwsCode(refusal!));
    expect(calls, ['startProxySession']);
    expect(VpnStatusChannel.instance.value.status, VpnStatus.error);
    expect(core.proxyCredentials, isNull);
  });

  test(
    'a proxy port of zero cannot reach the tunnel path in the core',
    () async {
      await expectLater(
        core.connect(
          engine: VpnEngine.xray,
          config: 'sample',
          notification: _texts,
          proxyPort: 0,
        ),
        throwsCode('INVALID_PROXY_PORT'),
      );
      expect(calls, isEmpty);
    },
  );

  test('a synchronous engine refusal stops the acknowledged service', () async {
    engineResult = 1;
    await expectLater(
      connect(VpnEngine.mihomo),
      throwsCode('MIHOMO_START_FAILED'),
    );
    expect(calls, ['startProxySession', 'mihomo', 'stopTunnel']);
    expect(await GlitchVpnCore.sessionKind(), isNull);
  });

  for (final end in [502, 504]) {
    test('an end the core reports, $end, is left to the service', () async {
      await connect(VpnEngine.xray);
      expect(core.proxyCredentials, isNotNull);
      await GlitchVpnCore.debugOnCoreEvent(end, 'test error');
      expect(calls, isNot(contains('stopTunnel')));
      expect(core.proxyCredentials, isNull);
    });
  }

  for (final reported in [false, true]) {
    test('the login goes with the session whoever heard it fail, '
        'a refusal shown: $reported', () async {
      await connect(VpnEngine.xray);
      expect(core.proxyCredentials, isNotNull);
      if (reported) {
        VpnStatusChannel.instance.emit(VpnStatus.error, reason: 'test error');
      }
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      expect(core.proxyCredentials, isNull);
    });
  }

  test(
    'the end of an earlier session keeps the login of a start under way',
    () async {
      final accepting = GlitchVpnCore.debugEngineStart!;
      GlitchVpnCore.debugEngineStart =
          (
            engine, {
            required config,
            required tunFd,
            required dns,
            required logLevel,
            opts = const {},
            dnsConfig,
          }) async {
            await GlitchVpnCore.debugOnNativeCall(
              const MethodCall('sessionEnded'),
            );
            return accepting(
              engine,
              config: config,
              tunFd: tunFd,
              dns: dns,
              logLevel: logLevel,
              opts: opts,
            );
          };
      await connect(VpnEngine.xray);
      expect(core.proxyCredentials, isNotNull);
    },
  );

  test('the session kind is read from the service on reattach', () async {
    kind = 'tunnel';
    expect(await GlitchVpnCore.sessionKind(), VpnSessionKind.tunnel);
    kind = 'proxy';
    expect(await GlitchVpnCore.sessionKind(), VpnSessionKind.proxy);
    kind = false;
    expect(await GlitchVpnCore.sessionKind(), isNull);
  });

  test('off Android the blocked stream emits false once', () async {
    GlitchVpnCore.debugAndroid = false;
    final stream = GlitchVpnCore.onNetworkBlocked;
    expect(await stream.toList(), [false]);
    expect(await stream.toList(), [false]);
  });

  test(
    'the Android blocked stream listens until its last listener leaves',
    () async {
      const blockedChannel = MethodChannel('glitch_vpn_core/network_blocked');
      messenger.setMockMethodCallHandler(blockedChannel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(blockedChannel, null),
      );
      final stream = GlitchVpnCore.onNetworkBlocked;
      final first = stream.listen((_) {});
      final second = stream.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['listen']);
      await first.cancel();
      expect(calls, ['listen']);
      await second.cancel();
      expect(calls, ['listen', 'cancel']);
    },
  );
}
