import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/glitch_vpn_core_ffi.dart';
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

const _home = '/no_backup/glitch_vpn_core';
const _assets = 'xray.location.asset';
final _geoFolder = Platform.isWindows ? r'C:\geo' : '/geo';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  // The core's environment, one for every isolate of the process.
  late Map<String, String> environment;
  late List<String?> folders;
  late Completer<void> starting;
  Completer<void>? startReturns;

  setUp(() {
    environment = {};
    GlitchVpnCoreFfi.debugSetEnvVar = (key, value) => environment[key] = value;
    folders = [];
    starting = Completer<void>();
    startReturns = null;
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    GlitchVpnCore.debugAndroid = true;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: true,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
    GlitchVpnCore.debugRegisterStatus = (_) {};
    GlitchVpnCore.debugActiveEngine = () => '';
    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) {};
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
        '{"engines":["xray","mihomo"]}';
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
          // As the core does: the folder goes into the environment, and xray
          // reads it from there later.
          if (opts['geoAssetsDir'] case final folder?) {
            environment[_assets] = folder;
          }
          starting.complete();
          await startReturns?.future;
          folders.add(environment[_assets]);
          return 0;
        };
    messenger.setMockMethodCallHandler(_channel, (call) async {
      return switch (call.method) {
        'checkAdmin' => true,
        'engineHomeDir' => _home,
        'prepareTunnel' => {'fd': 101, 'session': 1},
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    GlitchVpnCoreFfi.debugSetEnvVar = null;
    GlitchVpnCore.debugEngineStart = null;
    GlitchVpnCore.debugSetTun2SocksConfig = null;
    GlitchVpnCore.debugRegisterStatus = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugWindowsInitialization = null;
    GlitchVpnCore.debugResetInitialization();
    GlitchVpnCore.debugAndroid = false;
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
  });

  Future<void> connect(VpnEngine engine, {String geoAssetsDir = ''}) =>
      GlitchVpnCore.instance.connect(
        engine: engine,
        config: 'sample',
        notification: _texts,
        geoAssetsDir: geoAssetsDir,
      );

  // A tile's isolate opens the session, and the app's own comes up before the
  // engine has read its lists.
  test('another isolate initializing leaves a start its folder', () async {
    startReturns = Completer<void>();
    final connecting = connect(VpnEngine.xray, geoAssetsDir: _geoFolder);
    await starting.future;

    GlitchVpnCore.debugResetInitialization();
    await GlitchVpnCore.initialize();

    startReturns!.complete();
    await connecting;
    expect(folders, [_geoFolder]);
  });

  for (final engine in VpnEngine.values) {
    test('a start names the private folder, ${engine.name}', () async {
      await connect(engine);
      expect(folders, [_home]);
    });

    test('a folder given to the start wins, ${engine.name}', () async {
      await connect(engine, geoAssetsDir: _geoFolder);
      expect(folders, [_geoFolder]);
    });
  }
}
