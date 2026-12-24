import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PluginUtilities;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_geo_lists_channel.dart';
import 'package:glitch_vpn_core/vpn_ip_channel.dart';
import 'package:glitch_vpn_core/vpn_server_channel.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';

const _channel = MethodChannel('glitch_vpn_core');
const _androidTerminalSwapStatus = '{"androidTerminalSwap":true}';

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

const _swapCapable =
    '{"engines":["xray","mihomo"],"features":["sessionSwapId","androidSessionGuard"]}';

@pragma('vm:entry-point')
Future<void> _systemConnect(VpnSystemStart start) => GlitchVpnCore.instance
    .connect(engine: VpnEngine.xray, config: 'sample', notification: _texts);

class _Device {
  final steps = <String>[];
  final starts = <Map<String, Object?>>[];
  final notificationPhases = <Map<Object?, Object?>>[];
  final droppedGuards = <Object?>[];
  String engine = '';
  int session = 0;
  int revision = 0;
  final startResults = <int>[];
  Object? preparedDns;
  Object? preparedMtu;
  Map<Object?, Object?>? checkedInterface;
  bool stands = true;
  int interfaceChecks = 0;
  Completer<bool>? interfaceReply;
  Future<void> Function()? duringPreparation;

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'systemStart':
        return {
          'handle': PluginUtilities.getCallbackHandle(
            _systemConnect,
          )!.toRawHandle(),
          'reason': 'alwaysOn',
        };
      case 'prepareTunnel':
        steps.add('prepareTunnel');
        if (duringPreparation != null) await duringPreparation!();
        preparedDns = args['dns'];
        preparedMtu = args['mtu'];
        session++;
        return {'fd': 100 + session, 'session': session};
      case 'stopTunnel':
        steps.add('finalize');
      case 'showNotificationPhase':
        notificationPhases.add(args);
      case 'armSessionGuard':
        interfaceChecks++;
        checkedInterface = args;
        return interfaceReply?.future ?? stands;
      case 'dropSessionGuard':
        droppedGuards.add(args['swapId']);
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
    starts.add({
      'id': id,
      'fd': tunFd,
      'swap': opts['swap'],
      'swapId': opts['swapId'],
      'dns': dns,
    });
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
    GlitchVpnCore.debugSystemStartEngineRunning = null;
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
    String? id,
    int? revision,
    String instance = 'core',
    List<String>? leftOut,
  }) => jsonEncode({
    'id': id ?? device.starts.last['swapId'],
    'instance': instance,
    'revision': revision ?? ++device.revision,
    'phase': phase,
    'engine': engine,
    'from': 'xray',
    'reason': ?reason,
    'text': ?text,
    'leftOut': ?leftOut,
  });

  Future<void> snapshot({
    String engine = 'xray',
    String? open,
    String? last,
    int? revision,
    String instance = 'core',
    List<String>? leftOut,
  }) => event(
    511,
    jsonEncode({
      'instance': instance,
      'revision': revision ?? device.revision,
      'engine': engine,
      if (open != null) 'open': jsonDecode(open),
      if (last != null) 'last': jsonDecode(last),
      'leftOut': ?leftOut,
    }),
  );

  String firstId() => device.starts.first['swapId']! as String;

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
      expect(device.preparedDns, ['198.18.0.2']);
      expect(device.preparedMtu, 1420);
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

      final steps = <VpnSessionChange>[];
      final sub = VpnSessionChangeChannel.instance.stream.listen(steps.add);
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

      expect(steps, [
        isA<VpnSessionChangeSwitching>(),
        isA<VpnSessionChangeSwitched>(),
      ]);
      expect(device.interfaceChecks, 1);
      expect(device.notificationPhases, [
        {'phase': 'switching', 'session': 1},
        {
          'phase': 'switched',
          'session': 1,
          'swapRevision': 2,
          'clearCountry': true,
        },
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
    expect(
      (VpnSessionChangeChannel.instance.value as VpnSessionChangeFailed).reason,
      VpnSessionChangeReason.start,
    );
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

    await event(510, change('failed', id: firstId(), reason: 'superseded'));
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
      await snapshot(open: change('switching', id: 'inherited'));

      final replacement = connect(replace: true);
      final result = expectLater(replacement, completes);
      await untilSwapAsked();

      await event(510, change('failed', id: 'inherited', reason: 'superseded'));
      await event(510, change('switching'));
      await event(510, change('switched'));
      await result;
    },
  );

  test('the lists a session goes without follow the session', () async {
    final lists = VpnGeoListsChannel.instance;
    await sessionUp();
    expect(lists.value, isNull);
    await snapshot(leftOut: ['geosite:ads']);
    expect(core.unreadGeoLists, {'geosite:ads'});

    final changed = connect(replace: true);
    await untilSwapAsked();
    await event(510, change('switching'));
    expect(lists.value, {'geosite:ads'});
    await event(510, change('switched', leftOut: []));
    await changed;
    expect(lists.value, isEmpty);

    final refusedChange = expectLater(
      connect(replace: true),
      refused('SWAP_FAILED'),
    );
    await untilSwapAsked(2);
    await event(510, change('switching'));
    await event(
      510,
      change('failed', reason: 'start', text: 'no', leftOut: ['geoip:cn']),
    );
    await refusedChange;
    expect(lists.value, {'geoip:cn'});

    // A core that does not say leaves the word of the session before it.
    await snapshot();
    expect(lists.value, {'geoip:cn'});

    await event(502, 'over');
    expect(lists.value, isNull);
  });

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
      await event(510, change('failed', id: firstId(), reason: 'superseded'));
      await event(510, change('switching'));
      await event(510, change('switched'));
      await secondEnded;
    },
  );

  test('same-engine requests settle by id without an opening', () async {
    await windowsSessionUp();
    device.startResults.add(2);
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 150);
    final first = expectLater(
      connect(replace: true),
      refused('SWAP_SUPERSEDED'),
    );
    await untilSwapAsked();
    final second = expectLater(connect(replace: true), completes);
    await untilSwapAsked(2);
    expect(firstId(), isNot(device.starts.last['swapId']));
    final older = change('failed', id: firstId(), reason: 'superseded');
    await event(510, change('switched'));
    await event(303, '{"ipv4":"203.0.113.8"}');
    await event(510, older);
    await Future.wait([first, second]);
    expect(
      VpnSessionChangeChannel.instance.value,
      isA<VpnSessionChangeSwitched>(),
    );
    expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.8');
  });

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
        refused('SWAP_UNANSWERED'),
      );
      expect(status.value.status, VpnStatus.connected);
      expect(status.value.switching, isNull);
      expect(replayRequested, isTrue);
      expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.5');
    });
  }

  test('an orphaned end cannot retire a later same-engine retry', () async {
    await windowsSessionUp();
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    device.startResults.add(2);
    await expectLater(connect(replace: true), refused('SWAP_UNANSWERED'));

    final retry = expectLater(connect(replace: true), completes);
    await untilSwapAsked(2);
    await event(510, change('failed', id: firstId(), reason: 'superseded'));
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

  for (final result in [0, 2]) {
    test(
      'snapshot recovers lost outcome after result $result without separate engine reads',
      () async {
        await windowsSessionUp();
        device.startResults.add(result);
        var reads = 0;
        GlitchVpnCore.debugAskRunningEngine = (_) async {
          reads++;
          return '';
        };
        var reclaimed = false;
        GlitchVpnCore.debugReclaimStatus = () => reclaimed = true;
        final ended = expectLater(
          connect(engine: VpnEngine.mihomo, replace: true),
          completes,
        );
        await untilSwapAsked();
        await event(510, change('switching', engine: 'mihomo'));
        await event(303, '{"ipv4":"203.0.113.5"}');
        if (result == 0) await event(508);
        expect(reclaimed, isTrue);
        expect(reads, 0);
        await event(501, '[mihomo] Connected (already running)');
        await event(303, '{"ipv4":"203.0.113.9"}');
        final closing = change('switched', engine: 'mihomo');
        await snapshot(engine: 'mihomo', last: closing);
        await ended;
        expect(status.value.status, VpnStatus.connected);
        expect(status.value.switching, isNull);
        expect(VpnSessionChangeChannel.instance.value?.replayed, isTrue);
        await event(510, closing);
        await snapshot(engine: 'xray', revision: 0);
        expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.9');
      },
    );
  }

  test(
    'only an authoritative empty snapshot ends an unanswered service session',
    () async {
      await windowsSessionUp();
      device.startResults.add(2);
      final result = expectLater(
        connect(replace: true),
        refused('SERVICE_NOT_RUNNING'),
      );
      await untilSwapAsked();
      await event(
        511,
        '{"instance":"core","revision":0,"engine":"","last":{}}',
      );
      expect(status.value.status, VpnStatus.connected);
      await snapshot(engine: '');
      await result;
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'service stopped');
    },
  );

  test(
    'only a confirmed legacy replay reconciles a stop by engine query',
    () async {
      await windowsSessionUp();
      GlitchVpnCore.debugEngineStop = (_) => 0;
      var reads = 0;
      GlitchVpnCore.debugAskRunningEngine = (_) async {
        reads++;
        return '';
      };

      await core.disconnect();
      await event(508);
      await event(511, '{"legacy":false}');
      await event(511, '{"legacy":true,"instance":"core"}');
      expect(status.value.status, VpnStatus.disconnecting);
      expect(reads, 0);

      await event(511, '{"legacy":true}');
      expect(status.value.status, VpnStatus.disconnected);
      expect(reads, 1);
    },
  );

  test(
    'a legacy marker cannot override a service with session replay',
    () async {
      await windowsSessionUp();
      await snapshot();
      GlitchVpnCore.debugEngineStop = (_) => 0;
      GlitchVpnCore.debugAskRunningEngine = (_) async {
        fail('a service with snapshots must not use legacy reconciliation');
      };

      await core.disconnect();
      await event(508);
      await event(511, '{"legacy":true}');
      expect(status.value.status, VpnStatus.disconnecting);

      await snapshot(engine: '');
      expect(status.value.status, VpnStatus.disconnected);
    },
  );

  test('a silent accepted change can finish on its deadline replay', () async {
    await windowsSessionUp();
    GlitchVpnCore.debugReclaimStatus = () {
      unawaited(snapshot(last: change('switched')));
    };
    await connect(replace: true).timeout(const Duration(seconds: 1));
    expect(status.value.status, VpnStatus.connected);
    expect(
      VpnSessionChangeChannel.instance.value,
      isA<VpnSessionChangeSwitched>(),
    );
  });

  test('a reattach recovers the last unanswered change', () async {
    await windowsSessionUp();
    device.startResults.add(2);
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    await event(302, '{"engine":"xray","total":1}');
    await expectLater(
      connect(engine: VpnEngine.mihomo, replace: true),
      refused('SWAP_UNANSWERED'),
    );
    await event(508);
    await event(302, '{"engine":"mihomo","total":1}');
    await event(303, '{"ipv4":"203.0.113.9"}');
    final closing = change('switched', engine: 'mihomo');
    await snapshot(engine: 'mihomo', last: closing);
    expect(VpnSessionChangeChannel.instance.value?.replayed, isTrue);
    expect(VpnSessionChangeChannel.instance.value?.engine, 'mihomo');
    expect(VpnServerChannel.instance.value?.engine, 'mihomo');
    expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.9');
  });

  test(
    'a live switch clears the previous selection if no server arrives',
    () async {
      await sessionUp();
      await event(302, '{"engine":"xray","total":1}');
      final ended = expectLater(connect(replace: true), completes);
      await untilSwapAsked();
      await event(510, change('switched'));
      await ended;
      expect(VpnSessionChangeChannel.instance.value?.replayed, isFalse);
      expect(VpnServerChannel.instance.value, isNull);
    },
  );

  test('one matching live outcome can finish an unanswered change', () async {
    await sessionUp();
    GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
      milliseconds: 40,
    );
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 20);
    await event(302, '{"engine":"xray","total":1}');
    await event(303, '{"ipv4":"203.0.113.5"}');
    final result = connect(engine: VpnEngine.mihomo, replace: true);
    final unanswered = expectLater(
      result,
      throwsA(
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'SWAP_UNANSWERED')
            .having((error) => error.details, 'details', isA<String>()),
      ),
    );
    await untilSwapAsked();
    final opening = change('switching', engine: 'mihomo');
    await event(510, opening);
    GlitchVpnCore.debugReclaimStatus = () => unawaited(snapshot(open: opening));
    await unanswered;

    await event(510, change('switched', instance: 'other', engine: 'mihomo'));
    await event(510, change('switched'));
    await event(510, change('switched', engine: 'mihomo', revision: 1));
    expect(
      VpnSessionChangeChannel.instance.value,
      isA<VpnSessionChangeSwitching>(),
    );

    await event(302, '{"engine":"mihomo","total":1}');
    final closing = change('switched', engine: 'mihomo');
    await event(510, closing);
    final outcome = VpnSessionChangeChannel.instance.value!;
    expect(outcome, isA<VpnSessionChangeSwitched>());
    expect(outcome.id, firstId());
    expect(outcome.replayed, isFalse);
    expect(VpnServerChannel.instance.value?.engine, 'mihomo');
    expect(VpnIpChannel.instance.value, isNull);

    await event(303, '{"ipv4":"203.0.113.9"}');
    await event(510, closing);
    await snapshot(engine: 'mihomo', last: closing);
    expect(VpnSessionChangeChannel.instance.value, same(outcome));
    expect(VpnIpChannel.instance.value?.ipv4, '203.0.113.9');
    expect(
      device.notificationPhases.where((phase) => phase['phase'] == 'switched'),
      hasLength(1),
    );
  });

  test('a failed ask preserves the previous unanswered change', () async {
    await sessionUp();
    GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
      milliseconds: 20,
    );
    GlitchVpnCore.sessionChangeAnswerLimit = const Duration(milliseconds: 10);
    final first = expectLater(
      connect(replace: true),
      refused('SWAP_UNANSWERED'),
    );
    await untilSwapAsked();
    final id = firstId();
    await event(510, change('switching'));
    await first;

    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) =>
            throw StateError('setup failed');
    await expectLater(connect(replace: true), throwsStateError);
    expect(device.starts, hasLength(1));

    await event(510, change('switched', id: id));
    expect(
      VpnSessionChangeChannel.instance.value,
      isA<VpnSessionChangeSwitched>(),
    );
    expect(VpnSessionChangeChannel.instance.value?.id, id);
  });

  for (final newIp in [null, '203.0.113.9']) {
    test('an inherited success replays with exit IP $newIp', () async {
      await sessionUp();
      await event(303, '{"ipv4":"203.0.113.5"}');
      final opening = change('switching', id: 'inherited', engine: 'mihomo');
      await snapshot(open: opening);
      await event(303, '{"ipv4":"203.0.113.5"}');
      await snapshot(open: opening);
      if (newIp != null) await event(303, '{"ipv4":"$newIp"}');
      await snapshot(
        engine: 'mihomo',
        last: change('switched', id: 'inherited', engine: 'mihomo'),
      );

      expect(VpnIpChannel.instance.value?.ipv4, newIp);
      expect(device.notificationPhases.last['clearCountry'], newIp == null);
    });
  }

  test(
    'a recovered Windows session accepts its second replay ending empty',
    () async {
      await windowsSessionUp();
      device.engine = '';
      await event(509);
      expect(status.value.reason, 'service stopped');
      var requests = 0;
      GlitchVpnCore.debugReclaimStatus = () => requests++;

      await event(508);
      await snapshot();
      expect(requests, 2);
      expect(status.value.status, VpnStatus.connected);

      await snapshot(engine: '', revision: 1);
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'service stopped');
    },
  );

  test(
    'a replayed success resets notification traffic and keeps its country',
    () async {
      await sessionUp();
      await event(303, '{"ipv4":"203.0.113.5"}');
      final result = expectLater(connect(replace: true), completes);
      await untilSwapAsked();
      await event(303, '{"ipv4":"203.0.113.9"}');
      final closing = change('switched');
      await snapshot(last: closing);
      await result;
      expect(device.notificationPhases, [
        {
          'phase': 'switched',
          'session': 1,
          'swapRevision': 1,
          'clearCountry': false,
        },
      ]);
    },
  );

  test('a replayed opening keeps the current waiter', () async {
    await windowsSessionUp();
    final first = expectLater(
      connect(replace: true),
      refused('SWAP_SUPERSEDED'),
    );
    await untilSwapAsked();
    final opening = change('switching');
    await event(510, opening);
    await event(501, '[Xray] Connected (already running)');
    final second = expectLater(connect(replace: true), completes);
    await untilSwapAsked(2);

    await event(510, opening);
    await snapshot(open: opening);
    await event(510, change('failed', id: firstId(), reason: 'superseded'));
    await event(510, change('switching'));
    await event(510, change('switched'));
    await Future.wait([first, second]);
  });

  test(
    'a lost first end does not consume the next result after replay',
    () async {
      await windowsSessionUp();
      final first = expectLater(
        connect(replace: true),
        refused('SWAP_UNANSWERED'),
      );
      await untilSwapAsked();
      await event(510, change('switching'));
      await event(501, '[Xray] Connected (already running)');
      final second = expectLater(connect(replace: true), completes);
      await untilSwapAsked(2);
      await event(510, change('switching'));
      await event(510, change('switched'));
      await Future.wait([first, second]);
      final latest = VpnSessionChangeChannel.instance.value;
      await event(510, change('switched', id: firstId()));
      expect(VpnSessionChangeChannel.instance.value, same(latest));
    },
  );

  for (final replay in [false, true]) {
    test(
      'failed restoration ends the session once, replay = $replay',
      () async {
        await sessionUp();
        await event(303, '{"ipv4":"203.0.113.5"}');
        final result = expectLater(
          connect(replace: true),
          refused('SWAP_RESTORE_FAILED'),
        );
        await untilSwapAsked();
        final failure = change(
          'failed',
          reason: 'restore',
          text: 'restore failed',
        );
        if (replay) {
          await snapshot(engine: '', last: failure);
        } else {
          await event(510, failure);
        }
        await event(502, _androidTerminalSwapStatus);
        await result;
        expect(status.value.status, VpnStatus.error);
        expect(VpnIpChannel.instance.value, isNull);
        expect(VpnSessionChangeChannel.instance.value, isNull);
        expect(device.steps.where((s) => s == 'finalize'), isEmpty);
      },
    );
  }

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
              .having((error) => error.code, 'code', 'SWAP_RESTORE_FAILED')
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
    'a core without an Android guard and unmatched app rules use a fresh TUN',
    () async {
      GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
          '{"engines":["xray","mihomo"],"features":["sessionSwapId"]}';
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
    expect(device.interfaceChecks, 1);
    expect(device.checkedInterface, {
      'swapId': device.starts.single['swapId'],
      'addresses': ['198.18.0.1/30', 'fdfe:dcba:9876::1/126'],
      'routes': ['0.0.0.0/0', '198.18.0.2/32', '::/0'],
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

  for (final replay in [false, true]) {
    test(
      'a native Android interface refusal ends the session, replay = $replay',
      () async {
        final apps = ['some.app'];
        await sessionUp(splitTunnelingApps: apps);
        final result = expectLater(
          connect(replace: true, splitTunnelingApps: apps),
          refused('SWAP_INTERFACE_CHANGED'),
        );
        await untilSwapAsked();
        await event(510, change('switching'));
        device.engine = '';
        final failure = change(
          'failed',
          reason: 'interface',
          text: 'VPN application rules changed',
        );
        if (replay) {
          await snapshot(engine: '', last: failure);
        } else {
          await event(510, failure);
        }
        await result;
        expect(status.value.status, VpnStatus.error);
        expect(device.interfaceChecks, 1);
        expect(device.droppedGuards, isEmpty);
        expect(device.steps, ['start xray fd=0 swap=1 dns=1.1.1.1']);
        expect(
          device.notificationPhases.map((args) => args['phase']),
          isNot(contains('switched')),
        );
      },
    );
  }

  test(
    'a terminal event for another Android owner cannot finalize the current session',
    () async {
      await sessionUp();
      GlitchVpnCore.debugResetInitialization();
      status.emit(VpnStatus.disconnected);
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      final stepCount = device.steps.length;

      await event(
        510,
        change(
          'failed',
          id: 'previous-owner',
          reason: 'restore',
          text: 'restore failed',
        ),
      );
      await event(502, _androidTerminalSwapStatus);

      expect(device.steps.skip(stepCount), isNot(contains('finalize')));
      expect(status.value.status, VpnStatus.connected);
    },
  );

  test(
    'a terminal 502 on its own cannot end a fresh Android session',
    () async {
      await sessionUp();
      GlitchVpnCore.debugResetInitialization();
      status.emit(VpnStatus.disconnected);
      await GlitchVpnCore.initialize();
      await event(500);
      await event(501);
      final stepCount = device.steps.length;

      await event(502, _androidTerminalSwapStatus);

      expect(device.steps.skip(stepCount), isNot(contains('finalize')));
      expect(status.value.status, VpnStatus.connected);

      await event(502, 'restore failed');
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'restore failed');
    },
  );

  for (final sawFailure in [false, true]) {
    test(
      'an owner attaching during Android teardown sees the settled error, 510 received = $sawFailure',
      () async {
        device.engine = 'xray';
        await GlitchVpnCore.initialize();
        expect(status.value.status, VpnStatus.connected);

        final failure = change(
          'failed',
          id: 'another-owner',
          reason: 'restore',
        );
        device.engine = '';
        if (sawFailure) await event(510, failure);
        await event(502, _androidTerminalSwapStatus);
        expect(status.value.status, VpnStatus.connected);
        await snapshot(engine: '', last: failure);

        expect(status.value.status, VpnStatus.error);
        expect(status.value.reason, 'restore');
        expect(device.steps, isNot(contains('finalize')));
      },
    );
  }

  test(
    'the inherited deadline still accepts a settled Android error',
    () async {
      await sessionUp();
      GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
        milliseconds: 20,
      );
      final replayRequested = Completer<void>();
      GlitchVpnCore.debugReclaimStatus = replayRequested.complete;
      await snapshot(open: change('switching', id: 'inherited'));
      await replayRequested.future.timeout(const Duration(seconds: 1));
      expect(status.value.switching, isNull);

      final failure = change('failed', id: 'inherited', reason: 'interface');
      device.engine = '';
      await event(510, failure);
      await event(502, _androidTerminalSwapStatus);
      await snapshot(engine: '', last: failure);

      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'interface');
      expect(device.steps, isNot(contains('finalize')));
    },
  );

  test('the Android system start that hears the core again learns of a failure '
      'from the replay', () async {
    await sessionUp();
    final failure = change('failed', id: 'ui-owner', reason: 'restore');
    device.engine = '';
    await snapshot(engine: '', last: failure);

    expect(status.value.status, VpnStatus.error);
    expect(device.steps, isNot(contains('finalize')));
  });

  for (final beforeStart in [true, false]) {
    test(
      'Android registration replay during fresh connect, before EngineStart = $beforeStart',
      () async {
        late void Function(int, String) registered;
        GlitchVpnCore.debugRegisterStatus = (sink) => registered = sink;
        final failure = change('failed', id: 'previous', reason: 'restore');
        final replay = jsonEncode({
          'instance': 'core',
          'revision': device.revision,
          'engine': '',
          'last': jsonDecode(failure),
        });
        final changes = <VpnSessionChange>[];
        final subscription = VpnSessionChangeChannel.instance.stream.listen(
          changes.add,
        );
        addTearDown(subscription.cancel);
        Future<void> deliver() async {
          expect(status.value.status, VpnStatus.connecting);
          expect(device.starts, beforeStart ? isEmpty : hasLength(1));
          registered(511, replay);
          await Future<void>.delayed(Duration.zero);
        }

        if (beforeStart) device.duringPreparation = deliver;
        await connect();
        if (!beforeStart) await deliver();
        expect(status.value.status, VpnStatus.connecting);
        await event(500);
        await event(501);
        await snapshot(engine: '', last: failure);
        expect(changes, isEmpty);
        expect(status.value.status, VpnStatus.connected);
        expect(device.engine, 'xray');
      },
    );
  }

  test(
    'an Android replay during a connecting system start ignores the old failure',
    () async {
      final failure = change('failed', id: 'previous', reason: 'interface');
      GlitchVpnCore.debugSystemStartEngineRunning = () =>
          device.engine.isNotEmpty;
      device.duringPreparation = () => snapshot(engine: '', last: failure);

      await GlitchVpnCore.debugRunSystemStart();
      expect(device.engine, 'xray');
      expect(status.value.status, VpnStatus.connecting);
      await event(501);
      expect(status.value.status, VpnStatus.connected);

      final current = change('failed', id: 'current', reason: 'restore');
      Future<void>? replay;
      GlitchVpnCore.debugReclaimStatus = () {
        replay = snapshot(engine: '', last: current);
      };
      await event(510, current);
      expect(replay, isNotNull);
      await replay;
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'restore');
    },
  );

  test(
    'Android remembers an empty replay received while disconnected',
    () async {
      final failure = change('failed', id: 'previous', reason: 'restore');
      await GlitchVpnCore.initialize();
      await snapshot(engine: '', last: failure);
      await sessionUp();
      await snapshot(engine: '', last: failure);
      expect(status.value.status, VpnStatus.connected);
      await snapshot(
        engine: '',
        last: change('failed', id: 'current', reason: 'interface'),
      );
      expect(status.value.status, VpnStatus.error);
      expect(status.value.reason, 'interface');
    },
  );

  test('an empty terminal replay cannot end a newer Android session', () async {
    await sessionUp();
    await snapshot(revision: 4);
    final retired = change(
      'failed',
      id: 'earlier-session',
      reason: 'restore',
      revision: 3,
    );
    final foreign = change(
      'failed',
      id: 'foreign',
      reason: 'restore',
      revision: 5,
      instance: 'other',
    );

    await event(502, _androidTerminalSwapStatus);
    await snapshot(engine: '', last: retired, revision: 3);
    await snapshot(engine: '', last: foreign, revision: 5, instance: 'other');

    expect(status.value.status, VpnStatus.connected);
    expect(device.steps, isNot(contains('finalize')));
  });

  test(
    'an older Android terminal replay cannot settle a pending swap',
    () async {
      await sessionUp();
      final replacing = connect(replace: true);
      await untilSwapAsked();
      final older = change('failed', id: 'older-swap', reason: 'restore');
      final olderRevision = device.revision;
      await event(510, change('switching'));

      await event(510, older);
      await snapshot(engine: '', last: older, revision: olderRevision);

      expect(status.value.status, VpnStatus.connected);
      expect(status.value.switching, 'xray');
      await event(510, change('switched'));
      await replacing;
      expect(status.value.status, VpnStatus.connected);
      expect(device.steps, isNot(contains('finalize')));
    },
  );

  test('Disconnect during guard arming prevents EngineStart', () async {
    final apps = ['some.app'];
    await sessionUp(splitTunnelingApps: apps);
    final guard = device.interfaceReply = Completer<bool>();
    final result = expectLater(
      connect(replace: true, splitTunnelingApps: apps),
      refused('REPLACE_CANCELLED'),
    );
    while (device.interfaceChecks == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final stopping = core.disconnect();
    guard.complete(true);
    await stopping;
    await event(504);
    await result;
    expect(status.value.status, VpnStatus.disconnected);
    expect(device.starts, isEmpty);
    expect(device.steps.where((step) => step.startsWith('stop')), [
      'stop xray',
    ]);
  });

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
}
