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
  final notificationPhases = <Map<Object?, Object?>>[];
  String engine = '';
  int session = 0;
  final startResults = <int>[];
  Object? preparedDns;
  Object? preparedMtu;
  Map<Object?, Object?>? checkedInterface;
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
      case 'showNotificationPhase':
        notificationPhases.add(args);
      case 'tunnelStillStands':
        checkedInterface = args;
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
      if (call.method == 'checkAdmin' || call.method == 'serviceAvailable') {
        return Future.value(true);
      }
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
    GlitchVpnCore.debugResetStopClock();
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

  Future<void> sessionUp({List<String>? splitTunnelingApps}) async {
    await connect(splitTunnelingApps: splitTunnelingApps);
    await event(500);
    await event(501);
    device.steps.clear();
    device.starts.clear();
    device.notificationPhases.clear();
  }

  Future<void> untilSwapAsked([int count = 1]) async {
    for (var i = 0; i < 50 && device.starts.length < count; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(device.starts, hasLength(count));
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

  Future<void> windowsSessionUp() async {
    GlitchVpnCore.debugAndroid = false;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: false,
      setUseServiceIPC: (usesService) => expect(usesService, isTrue),
      initialize: () async {},
    );
    await GlitchVpnCore.initialize();
    await sessionUp();
    GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
      milliseconds: 100,
    );
  }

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
      expect(device.notificationPhases, [
        {'phase': 'switching', 'session': 1},
        {'phase': 'switchEnded', 'session': 1},
      ]);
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

    expect(device.notificationPhases.map((args) => args['phase']), [
      'switching',
      'switchEnded',
    ]);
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
    await untilSwapAsked(2);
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
    'an inherited change cannot end a new request for the same engine',
    () async {
      await sessionUp();
      await event(510, change('switching'));

      final replacement = connect(replace: true);
      final result = expectLater(replacement, completes);
      await untilSwapAsked();

      await event(510, change('failed', reason: 'superseded'));
      await event(510, change('switching'));
      await event(510, change('switched'));
      await result;
    },
  );

  test(
    'a timed-out change cannot end a new request for the same engine',
    () async {
      await sessionUp();
      GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 50);
      device.startResults.add(2);
      final first = connect(replace: true);
      final firstEnded = expectLater(first, refused('SWAP_UNANSWERED'));
      await untilSwapAsked();
      await event(510, change('switching'));
      await firstEnded;

      final second = connect(replace: true);
      final secondEnded = expectLater(second, completes);
      await untilSwapAsked(2);
      await event(510, change('failed', reason: 'superseded'));
      await event(510, change('switching'));
      await event(510, change('switched'));
      await secondEnded;
    },
  );

  test(
    'a same-engine retry is refused while an unanswered swap is still waiting',
    () async {
      await sessionUp();
      GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
      device.startResults.add(2);
      final running = Completer<String?>();
      GlitchVpnCore.debugAskRunningEngine = (_) => running.future;
      final firstEnded = expectLater(
        connect(replace: true),
        refused('SWAP_UNANSWERED'),
      );
      await untilSwapAsked();
      await expectLater(
        connect(replace: true).timeout(const Duration(seconds: 1)),
        refused('SWAP_UNANSWERED'),
      );
      running.complete(device.engine);
      await firstEnded;

      await event(510, change('switching'));
      final retry = connect(replace: true);
      final ended = expectLater(retry, completes);
      await untilSwapAsked(2);
      await event(510, change('failed', reason: 'superseded'));
      await event(510, change('switching'));
      await event(510, change('switched'));
      await ended;
    },
  );

  test('a dropped swap does not disable later same-engine swaps', () async {
    await windowsSessionUp();
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    device.startResults.add(2);
    await expectLater(connect(replace: true), refused('SWAP_UNANSWERED'));
    expect(status.value.status, VpnStatus.connected);

    final retry = connect(
      replace: true,
    ).then<Object>((_) => 'switched', onError: (Object error) => error);
    for (var i = 0; i < 20 && device.starts.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    if (device.starts.length == 2) {
      await event(510, change('switching'));
      await event(510, change('switched'));
    }
    expect(await retry.timeout(const Duration(seconds: 1)), 'switched');
  });

  for (final answer in [0, 1]) {
    test('swap result $answer without an opening has a deadline', () async {
      await windowsSessionUp();
      device.startResults.add(answer);
      var replayRequested = false;
      GlitchVpnCore.debugReclaimStatus = () => replayRequested = true;
      await event(303, '{"ipv4":"203.0.113.5","ipv4Error":""}');
      await expectLater(
        connect(replace: true).timeout(const Duration(seconds: 1)),
        refused(answer == 1 ? 'SWAP_FAILED' : 'SWAP_UNANSWERED'),
      );
      expect(status.value.status, VpnStatus.connected);
      expect(status.value.switching, isNull);
      expect(replayRequested, answer == 0);
      expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.5');
      if (replayRequested) {
        await event(501, '[Xray] Connected (already running)');
        expect(VpnIpChannel.instance.value, isNull);
      }
    });
  }

  test('an orphaned end cannot retire a later same-engine retry', () async {
    await windowsSessionUp();
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    device.startResults.add(2);
    await expectLater(connect(replace: true), refused('SWAP_UNANSWERED'));

    final retry = expectLater(connect(replace: true), completes);
    await untilSwapAsked(2);
    await event(510, change('failed', reason: 'superseded'));
    await event(510, change('switching'));
    await event(510, change('switched'));
    await retry;
  });

  test('a new opening can follow a lost closing frame', () async {
    await windowsSessionUp();
    final first = expectLater(
      connect(replace: true).timeout(const Duration(seconds: 1)),
      refused('SWAP_UNANSWERED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));

    final second = expectLater(
      connect(replace: true).timeout(const Duration(seconds: 1)),
      completes,
    );
    await untilSwapAsked(2);
    await event(510, change('switching'));
    await event(510, change('switched'));
    await Future.wait([first, second]);
    expect(status.value.switching, isNull);
  });

  test('a completed replay and lost closing frame clear switching', () async {
    await windowsSessionUp();
    var reclaimed = false;
    GlitchVpnCore.debugReclaimStatus = () => reclaimed = true;
    final ended = expectLater(
      connect(replace: true).timeout(const Duration(seconds: 1)),
      refused('SWAP_UNANSWERED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));
    await event(303, '{"ipv4":"203.0.113.5","ipv4Error":""}');
    await event(508);
    expect(reclaimed, isTrue);
    await event(501, '[Xray] Connected (already running)');
    expect(status.value.switching, isNull);
    expect(VpnIpChannel.instance.value, isNull);

    await ended;
    expect(status.value.status, VpnStatus.connected);
    expect(status.value.switching, isNull);
  });

  test('a replayed opening keeps the current waiter', () async {
    await windowsSessionUp();
    final first = expectLater(
      connect(replace: true),
      refused('SWAP_SUPERSEDED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));
    await event(501, '[Xray] Connected (already running)');
    final second = expectLater(connect(replace: true), completes);
    await untilSwapAsked(2);

    await event(510, change('switching'));
    await event(510, change('failed', reason: 'superseded'));
    await event(510, change('switching'));
    await event(510, change('switched'));
    await Future.wait([first, second]);
  });

  test(
    'an ambiguous opening after replay cannot prove the older result',
    () async {
      await windowsSessionUp();
      final first = expectLater(
        connect(replace: true),
        refused('SWAP_UNANSWERED'),
      );
      await untilSwapAsked();
      await event(510, change('switching'));
      await event(501, '[Xray] Connected (already running)');
      final second = expectLater(
        connect(replace: true),
        refused('SWAP_UNANSWERED'),
      );
      await untilSwapAsked(2);

      await event(510, change('switching'));
      await event(510, change('switched'));
      await Future.wait([first, second]);
    },
  );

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
      expect(device.notificationPhases.map((args) => args['phase']), [
        'switching',
        'disconnecting',
        'switchEnded',
      ]);
    },
  );

  test('a missing end clears the Android switching notification', () async {
    await sessionUp();
    GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
      milliseconds: 100,
    );
    final ended = expectLater(
      connect(replace: true).timeout(const Duration(seconds: 1)),
      refused('SWAP_UNANSWERED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));

    await ended;
    expect(device.notificationPhases.map((args) => args['phase']), [
      'switching',
      'switchEnded',
    ]);
  });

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
    await event(501);
    expect(device.notificationPhases, [
      {'phase': 'replacing', 'session': 1},
      {'phase': 'connected', 'session': 2},
    ]);
  });

  test('a rejected stop still cancels the pending swap', () async {
    await sessionUp();
    final replacing = connect(replace: true);
    final ended = expectLater(
      replacing.timeout(const Duration(seconds: 1)),
      refused('REPLACE_CANCELLED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));
    GlitchVpnCore.debugEngineStop = (_) => 1;

    await core.disconnect();

    await ended;
    expect(status.value.status, VpnStatus.disconnected);
    expect(device.steps, contains('finalize'));
  });

  test('a stuck stop finalizes the pending swap', () async {
    await sessionUp();
    final replacing = connect(replace: true);
    final ended = expectLater(
      replacing.timeout(const Duration(seconds: 1)),
      refused('REPLACE_CANCELLED'),
    );
    await untilSwapAsked();
    await event(510, change('switching'));
    var now = DateTime(2026);
    GlitchVpnCore.debugNow = () => now;
    GlitchVpnCore.debugEngineStop = (_) => 0;

    await core.disconnect();
    expect(status.value.status, VpnStatus.disconnecting);
    now = now.add(GlitchVpnCore.stopReportLimit + const Duration(seconds: 1));
    await core.disconnect();

    await ended;
    expect(status.value.status, VpnStatus.disconnected);
  });

  for (final code in [502, 506]) {
    test('terminal engine event $code fails the pending swap', () async {
      await sessionUp();
      final replacing = connect(replace: true);
      final ended = expectLater(
        replacing.timeout(const Duration(seconds: 1)),
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', 'SWAP_FAILED')
              .having((error) => error.message, 'message', 'engine stopped'),
        ),
      );
      await untilSwapAsked();
      await event(510, change('switching'));

      await event(code, 'engine stopped');

      await ended;
      expect(status.value.status, VpnStatus.error);
      await event(510, change('switched'));
      expect(VpnSessionChangeChannel.instance.value, isNull);
    });
  }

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
      device.stands = false;
      final again = connect(replace: true, splitTunnelingApps: ['other.app']);
      await untilStopped();
      await event(504);
      await again;
      expect(device.starts.single['swap'], isNull);
      expect(device.steps, contains('prepareTunnel'));
    },
  );

  test('Android reattach checks the held interface before replacing', () async {
    await sessionUp(splitTunnelingApps: ['first.app', 'other.app']);
    GlitchVpnCore.debugResetInitialization();
    status.emit(VpnStatus.disconnected);
    await GlitchVpnCore.initialize();
    expect(status.value.status, VpnStatus.connected);

    final replacing = connect(
      replace: true,
      splitTunnelingApps: ['other.app', 'first.app'],
    );
    for (var i = 0; i < 50 && device.steps.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (device.steps.first == 'stop xray') {
      await event(504);
    } else {
      await event(510, change('switching'));
      await event(510, change('switched'));
    }
    await replacing;

    expect(device.steps, ['start xray fd=0 swap=1 dns=1.1.1.1']);
    expect(device.checkedInterface, {
      'addresses': ['198.18.0.1/30', 'fdfe:dcba:9876::1/126'],
      'routes': ['0.0.0.0/0', '198.18.0.2/32', '::/0', 'fdfe:dcba:9876::2/128'],
      'dns': device.preparedDns,
      'mtu': device.preparedMtu,
      'splitType': GlitchVpnCoreConfig().splitTunnelingType.name,
      'splitApps': ['other.app', 'first.app'],
    });
  });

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

  test('a silent Windows service may keep carrying the session', () async {
    await windowsSessionUp();
    await event(303, '{"ipv4":"203.0.113.5","ipv4Error":""}');
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    GlitchVpnCore.debugAskRunningEngine = (_) async => null;
    device.startResults.add(2);

    await expectLater(connect(replace: true), refused('SWAP_UNANSWERED'));

    expect(status.value.status, VpnStatus.connected);
    expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.5');
    expect(device.steps, ['start xray fd=0 swap=1 dns=1.1.1.1']);
  });

  test('no session is up: the notification is taken down', () async {
    await core.disconnect();
    expect(device.steps, contains('dismissIdleNotification'));
  });
}
