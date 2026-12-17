import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_ip_channel.dart';
import 'package:glitch_vpn_core/vpn_server_channel.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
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

const _swapCapable = '{"engines":["xray","mihomo"],"features":["sessionSwap"]}';

class _Device {
  final steps = <String>[];
  final starts = <Map<String, Object?>>[];
  String engine = '';
  int session = 0;
  final startResults = <int>[];
  Object? preparedDns;
  Object? preparedMtu;
  bool stands = true;

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'prepareTunnel':
        steps.add('prepareTunnel');
        preparedDns = args['dns'];
        preparedMtu = args['mtu'];
        session++;
        return {'fd': 100 + session, 'session': session};
      case 'stopTunnel':
        steps.add('finalize');
      case 'dismissIdleNotification':
        steps.add('dismissIdleNotification');
      case 'tunnelStillStands':
        return stands;
    }
    return null;
  }

  int stop(String id) {
    steps.add('stop $id');
    engine = '';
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
    steps.add('start $id fd=$tunFd swap=${opts['swap']} dns=$dns');
    starts.add({'id': id, 'fd': tunFd, 'swap': opts['swap'], 'dns': dns});
    final res = startResults.isEmpty ? 0 : startResults.removeAt(0);
    if (res == 0) engine = id;
    return res;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final core = GlitchVpnCore.instance;
  final status = VpnStatusChannel.instance;
  late _Device device;

  setUp(() {
    device = _Device();
    status.emit(VpnStatus.disconnected);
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
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async => _swapCapable;
    messenger.setMockMethodCallHandler(_channel, (call) {
      if (call.method == 'checkAdmin') return Future.value(true);
      return device.onCall(call);
    });
  });

  tearDown(() async {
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
    VpnSessionChangeChannel.instance.reset();
  });

  Future<void> event(int code, [String? message]) =>
      GlitchVpnCore.debugOnCoreEvent(code, message);

  Future<void> connect({
    VpnEngine engine = VpnEngine.xray,
    bool replace = false,
    List<String>? splitTunnelingApps,
    int? proxyPort,
  }) => core.connect(
    engine: engine,
    config: 'sample',
    notification: _texts,
    replace: replace,
    splitTunnelingApps: splitTunnelingApps,
    proxyPort: proxyPort,
  );

  String change(
    String phase, {
    String? reason,
    String? text,
    String engine = 'xray',
  }) {
    final extra = [
      if (reason != null) '"reason":"$reason"',
      if (text != null) '"text":"${text.replaceAll('"', r'\"')}"',
    ].join(',');
    return '{"phase":"$phase","engine":"$engine","from":"xray"'
        '${extra.isEmpty ? '' : ',$extra'}}';
  }

  Future<void> sessionUp() async {
    await connect();
    await event(500);
    await event(501);
    device.steps.clear();
    device.starts.clear();
  }

  Future<void> untilSwapAsked() async {
    for (var i = 0; i < 50 && device.starts.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(device.starts, isNotEmpty);
  }

  Future<void> untilStopped() async {
    for (
      var i = 0;
      i < 50 && !device.steps.any((step) => step.startsWith('stop'));
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(device.steps.any((step) => step.startsWith('stop')), isTrue);
  }

  Matcher refused(String code) => throwsA(
    isA<PlatformException>().having((error) => error.code, 'code', code),
  );

  test(
    'the interface is told the tunnel resolver, the core the caller\'s',
    () async {
      await connect();
      expect(device.preparedDns, ['198.18.0.2', 'fdfe:dcba:9876::2']);
      expect(device.preparedMtu, 1500);
      expect(device.starts.single['dns'], '1.1.1.1');
      expect(device.starts.single['swap'], isNull);
    },
  );

  test('a set packet size is the one both sides are given', () async {
    core.configure(tunMtu: 1280);
    await connect();
    expect(device.preparedMtu, 1280);
    core.configure(tunMtu: GlitchVpnCoreConfig.defaultTunMtu);
  });

  test(
    'a change under the standing tunnel keeps the session and its order',
    () async {
      await sessionUp();
      await event(300, '{"rx":5,"tx":1,"durationMs":4000}');
      await event(
        302,
        '{"engine":"xray","servers":[{"index":0,"host":"old.example"}]}',
      );
      await event(303, '{"ipv4":"203.0.113.5","ipv4Error":""}');

      final phases = <String>[];
      final sub = VpnSessionChangeChannel.instance.stream.listen(
        (change) => phases.add(change.phase),
      );
      final replacing = connect(engine: VpnEngine.mihomo, replace: true);
      await untilSwapAsked();
      expect(device.steps, ['start mihomo fd=0 swap=1 dns=1.1.1.1']);
      expect(status.value.status, VpnStatus.connected);
      expect(status.value.switching, isNull);

      await event(510, change('switching', engine: 'mihomo'));
      expect(status.value.status, VpnStatus.connected);
      expect(status.value.switching, 'mihomo');
      await event(304, '{"paths":1}');
      expect(status.value.status, VpnStatus.connected);
      expect(VpnStatsChannel.instance.value.downloadBytes, 5);
      await event(300, '{"rx":9,"tx":2,"durationMs":5000}');
      expect(VpnStatsChannel.instance.value.downloadBytes, 9);

      await event(
        302,
        '{"engine":"mihomo","servers":[{"index":0,"host":"new.example"}]}',
      );
      expect(
        VpnServerChannel.instance.value?.servers.single.host,
        'new.example',
      );

      await event(510, change('switched', engine: 'mihomo'));
      expect(VpnIpChannel.instance.value, isNull);
      expect(status.value.switching, isNull);
      expect(status.value.status, VpnStatus.connected);
      await event(303, '{"ipv4":"203.0.113.9","ipv4Error":""}');
      expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.9');
      await replacing;

      expect(phases, ['switching', 'switched']);
      expect(device.steps.where((step) => step.startsWith('stop')), isEmpty);
      expect(device.steps.where((step) => step == 'prepareTunnel'), isEmpty);
      await sub.cancel();
    },
  );

  test('a start that fails leaves the old session and its reason', () async {
    await sessionUp();
    await event(
      302,
      '{"engine":"xray","servers":[{"index":0,"host":"old.example"}]}',
    );
    await event(303, '{"ipv4":"203.0.113.5","ipv4Error":""}');
    await event(300, '{"rx":5,"tx":1,"durationMs":4000}');

    final replacing = connect(replace: true);
    final failed = expectLater(
      replacing,
      throwsA(
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'SWAP_FAILED')
            .having(
              (error) => error.message,
              'message',
              '[Xray] Failed to start: bad',
            ),
      ),
    );
    await untilSwapAsked();
    await event(510, change('switching'));
    await event(
      510,
      change('failed', reason: 'start', text: '[Xray] Failed to start: bad'),
    );
    await failed;

    expect(status.value.status, VpnStatus.connected);
    expect(status.value.switching, isNull);
    expect(VpnServerChannel.instance.value?.servers.single.host, 'old.example');
    expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.5');
    expect(VpnStatsChannel.instance.value.downloadBytes, 5);
    expect(VpnStatsChannel.instance.value.durationMs, 4000);
    expect(device.steps.where((step) => step.startsWith('stop')), isEmpty);
    expect(VpnSessionChangeChannel.instance.value?.reason, 'start');
  });

  test('the later change wins and the earlier call hears it', () async {
    await sessionUp();
    final first = connect(replace: true);
    final firstEnded = expectLater(first, refused('SWAP_SUPERSEDED'));
    await untilSwapAsked();
    await event(510, change('switching', engine: 'xray'));

    final second = connect(engine: VpnEngine.mihomo, replace: true);
    for (var i = 0; i < 50 && device.starts.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(device.starts, hasLength(2));
    expect(device.starts.every((start) => start['swap'] == '1'), isTrue);

    await event(510, change('failed', reason: 'superseded'));
    await event(510, change('switching', engine: 'mihomo'));
    await event(510, change('switched', engine: 'mihomo'));
    await firstEnded;
    await second;
    expect(status.value.status, VpnStatus.connected);
    expect(status.value.switching, isNull);
    expect(device.steps.where((step) => step.startsWith('stop')), isEmpty);
  });

  test(
    'a disconnect during a change ends it and no later change lands',
    () async {
      await sessionUp();
      final replacing = connect(replace: true);
      final ended = expectLater(replacing, refused('REPLACE_CANCELLED'));
      await untilSwapAsked();
      await event(510, change('switching'));
      final stopping = core.disconnect();
      await untilStopped();
      await Future<void>.delayed(Duration.zero);
      await event(504);
      await ended;
      await stopping;
      expect(status.value.status, VpnStatus.disconnected);
      await event(510, change('switched'));
      expect(status.value.status, VpnStatus.disconnected);
      expect(VpnSessionChangeChannel.instance.value, isNull);
    },
  );

  test('an answer that the tunnel cannot stand is today\'s replace', () async {
    await sessionUp();
    device.startResults.addAll([3, 0]);
    final replacing = connect(replace: true);
    await untilStopped();
    await event(504);
    await replacing;
    expect(device.steps, [
      'start xray fd=0 swap=1 dns=1.1.1.1',
      'stop xray',
      'prepareTunnel',
      'start xray fd=102 swap=null dns=1.1.1.1',
    ]);
  });

  test(
    'an older core is not asked, and a different app list is not either',
    () async {
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
          '{"engines":["xray","mihomo"]}';
      GlitchVpnCore.debugResetCapabilitiesCache();
      await sessionUp();
      final replacing = connect(replace: true);
      await untilStopped();
      await event(504);
      await replacing;
      expect(device.starts.single['swap'], isNull);
      expect(device.steps.first, 'stop xray');

      GlitchVpnCore.debugCapabilitiesJsonProvider = () async => _swapCapable;
      GlitchVpnCore.debugResetCapabilitiesCache();
      device.steps.clear();
      device.starts.clear();
      final again = connect(replace: true, splitTunnelingApps: ['other.app']);
      await untilStopped();
      await event(504);
      await again;
      expect(device.starts.single['swap'], isNull);
      expect(device.steps, contains('prepareTunnel'));
    },
  );

  test(
    'an app installed again is not a change under the standing tunnel',
    () async {
      await sessionUp();
      device.stands = false;
      final replacing = connect(replace: true);
      await untilStopped();
      await event(504);
      await replacing;
      expect(device.starts.single['swap'], isNull);
      expect(device.steps, contains('prepareTunnel'));
    },
  );

  test('a core that does not answer leaves the running engine', () async {
    await sessionUp();
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    device.startResults.add(2);
    await expectLater(connect(replace: true), refused('SWAP_UNANSWERED'));
    expect(status.value.status, VpnStatus.connected);
    expect(device.engine, 'xray');
    expect(device.steps.where((step) => step.startsWith('stop')), isEmpty);
  });

  test('no session is up: the notification is taken down', () async {
    await core.disconnect();
    expect(device.steps, contains('dismissIdleNotification'));
  });
}
