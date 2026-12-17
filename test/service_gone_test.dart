import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/glitch_vpn_core_ffi.dart';
import 'package:glitch_vpn_core/vpn_hotspot_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';

const _notification = VpnNotificationTexts(
  title: 'VPN',
  channel: 'VPN',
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

class _Hotspot implements VpnHotspotChannel {
  _Hotspot(this.steps);
  final List<String> steps;

  @override
  void coreReattached() => steps.add('hotspot');

  @override
  void coreSessionStarting() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Windows service as the plugin sees it: whether it runs, the engine in
/// it, and what it answers.
class _Service {
  bool up = true;
  bool answers = true;
  String engine = '';
  int asked = 0;
  final steps = <String>[];
  final starts = <String>[];
  final stops = <String>[];

  /// What a start does; null accepts it and runs the engine.
  Future<int> Function(String engine)? onStart;
  Future<void> Function()? onAsk;

  Future<int> start(String name) async {
    starts.add(name);
    if (onStart != null) return onStart!(name);
    if (!up) return GlitchVpnCoreFfi.serviceUnavailable;
    engine = name;
    return 0;
  }

  Future<String?> ask() async {
    asked++;
    steps.add('ask');
    await onAsk?.call();
    return up && answers ? engine : null;
  }

  void die() {
    up = false;
    engine = '';
  }

  void restart() {
    up = true;
    engine = '';
  }
}

void main() {
  final core = GlitchVpnCore.instance;
  final status = VpnStatusChannel.instance;
  const channel = MethodChannel('glitch_vpn_core');

  late _Service service;
  late VpnHotspotChannel originalHotspot;
  late bool admin;
  final native = <String>[];

  Future<void> event(int code, [String message = '']) =>
      GlitchVpnCore.debugOnCoreEvent(code, message);

  void useWindows(WidgetTester tester, {bool inService = true}) {
    service = _Service();
    admin = false;
    native.clear();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      native.add(call.method);
      return switch (call.method) {
        'serviceAvailable' => service.up,
        'checkAdmin' => admin,
        'requestAdmin' => true,
        _ => null,
      };
    });
    originalHotspot = VpnHotspotChannel.instance;
    VpnHotspotChannel.debugInstance = _Hotspot(service.steps);
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: !inService,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
    GlitchVpnCore.debugRegisterStatus = (_) {};
    GlitchVpnCore.debugReclaimStatus = () => service.steps.add('reclaim');
    GlitchVpnCore.debugActiveEngine = () =>
        service.up && service.answers ? service.engine : '';
    GlitchVpnCore.debugEngineStop = (engine) {
      service.stops.add(engine);
      return 0;
    };
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async => '{"engines":[]}';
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
        }) => service.start(engine);
    GlitchVpnCore.debugAskRunningEngine = (_) => service.ask();
    // A core with no hold between sessions.
    GlitchVpnCore.debugSetTrafficBlock = (_) async => 2;
    GlitchVpnCore.debugApplySetting = (setting, value) =>
        service.steps.add('${setting.name}=$value');
    GlitchVpnCore.debugNow = tester.binding.clock.now;
    status.emit(VpnStatus.disconnected);
    addTearDown(() {
      status.emit(VpnStatus.disconnected);
      VpnHotspotChannel.debugInstance = originalHotspot;
      GlitchVpnCore.debugWindowsInitialization = null;
      GlitchVpnCore.debugRegisterStatus = null;
      GlitchVpnCore.debugReclaimStatus = null;
      GlitchVpnCore.debugActiveEngine = null;
      GlitchVpnCore.debugEngineStop = null;
      GlitchVpnCore.debugCapabilitiesJsonProvider = null;
      GlitchVpnCore.debugSetTun2SocksConfig = null;
      GlitchVpnCore.debugEngineStart = null;
      GlitchVpnCore.debugAskRunningEngine = null;
      GlitchVpnCore.debugSetTrafficBlock = null;
      GlitchVpnCore.debugApplySetting = null;
      GlitchVpnCore.debugResetCapabilitiesCache();
      GlitchVpnCore.debugResetInitialization();
      GlitchVpnCore.debugResetStopClock();
    });
  }

  /// 'done', or what [future] threw. A connect left to run while the test goes
  /// on needs it from the start, or its error is nobody's.
  Future<Object> outcomeOf(Future<Object?> future) =>
      future.then((value) => value ?? 'done', onError: (Object error) => error);

  /// Runs [future] under the test's clock; null when it has not ended in
  /// [limit].
  Future<Object?> settle(
    WidgetTester tester,
    Future<Object?> future, {
    Duration limit = const Duration(seconds: 30),
  }) async {
    Object? outcome;
    unawaited(outcomeOf(future).then((value) => outcome = value));
    for (
      var waited = Duration.zero;
      outcome == null && waited < limit;
      waited += const Duration(milliseconds: 10)
    ) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    return outcome;
  }

  Future<void> connect({
    bool allowElevation = true,
    VpnEngine engine = VpnEngine.mihomo,
    int? proxyPort,
    bool replace = false,
  }) => core.connect(
    engine: engine,
    config: 'fixture',
    notification: _notification,
    allowElevation: allowElevation,
    proxyPort: proxyPort,
    replace: replace,
  );

  Future<void> connected(WidgetTester tester, {int? proxyPort}) async {
    expect(await settle(tester, connect(proxyPort: proxyPort)), 'done');
    await event(501, '[mihomo] Connected');
    expect(status.value.status, VpnStatus.connected);
    service.asked = 0;
    service.steps.clear();
  }

  void expectServiceStopped() {
    expect(status.value.status, VpnStatus.error);
    expect(status.value.reason, 'service stopped');
  }

  Matcher refused(String code) => isA<PlatformException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', 'service stopped');

  test('509 is its own event', () {
    expect(
      GlitchVpnCoreFfiEventCode.fromCode(509),
      GlitchVpnCoreFfiEventCode.serviceGone,
    );
    expect(GlitchVpnCoreFfiEventCode.serviceGone.code, 509);
  });

  group('a service that is gone', () {
    testWidgets('ends the session and clears its data', (tester) async {
      useWindows(tester);
      await connected(tester);
      await event(300, '{"rx":5,"durationMs":29000}');
      await event(303, '{"ipv4":"203.0.113.7"}');
      await event(
        302,
        '{"engine":"mihomo","servers":[{"index":0,"host":"vpn.example"}]}',
      );

      service.die();
      expect(await settle(tester, event(509)), 'done');

      expectServiceStopped();
      expect(core.serverSelection, isNull);
      expect(core.externalIp, isNull);
      expect(VpnStatsChannel.instance.value.durationMs, 0);
      service.restart();
      await settle(tester, core.disconnect());
      expect(service.stops, isEmpty, reason: 'nothing was left active');
    });

    testWidgets('leaves a session that a newer process carries', (
      tester,
    ) async {
      useWindows(tester);
      await connected(tester);
      service.steps.clear();
      await settle(tester, event(509));
      expect(service.steps, ['ask']);
      expect(status.value.status, VpnStatus.connected);
    });

    testWidgets('waits for the connect under way', (tester) async {
      useWindows(tester);
      final answer = Completer<int>();
      service.onStart = (_) => answer.future;
      final connecting = outcomeOf(connect());
      await tester.pump(const Duration(milliseconds: 50));
      final gone = event(509);
      await tester.pump(const Duration(milliseconds: 50));
      expect(status.value.status, VpnStatus.connecting);
      expect(service.asked, 0);

      service.engine = 'mihomo';
      answer.complete(0);
      expect(await settle(tester, connecting), 'done');
      expect(await settle(tester, gone), 'done');
      expect(status.value.status, VpnStatus.connecting);
      await event(501);
      expect(status.value.status, VpnStatus.connected);
    });

    testWidgets('ends a stop in progress as a stop', (tester) async {
      useWindows(tester);
      await connected(tester);
      await settle(tester, core.disconnect());
      expect(status.value.status, VpnStatus.disconnecting);

      final next = outcomeOf(connect());
      await tester.pump(const Duration(milliseconds: 50));
      service.restart();
      unawaited(event(509));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        await settle(tester, next, limit: const Duration(seconds: 2)),
        'done',
        reason: 'the connect does not wait out the stop limit',
      );
    });

    for (final (name, inService, proxyPort) in [
      ('a proxy session', true, 1080),
      ('an engine of this process', false, null),
    ]) {
      testWidgets('does not touch $name', (tester) async {
        useWindows(tester, inService: inService);
        admin = true;
        await connected(tester, proxyPort: proxyPort);
        service.die();
        await settle(tester, event(509));
        await settle(tester, event(508));
        expect(service.asked, 0);
        expect(status.value.status, VpnStatus.connected);
      });
    }
  });

  group('a session that replaces another', () {
    late Future<Object> next;

    Future<void> replace(WidgetTester tester) async {
      useWindows(tester);
      await connected(tester);
      final seen = <VpnStatus>[];
      final watching = status.stream.listen((s) => seen.add(s.status));
      addTearDown(() {
        unawaited(watching.cancel());
        expect(seen.take(2), [VpnStatus.connecting, VpnStatus.connected]);
      });
      next = outcomeOf(connect(engine: VpnEngine.xray, replace: true));
      await tester.pump(const Duration(milliseconds: 50));
      expect(service.stops, ['mihomo']);
      expect(service.starts, ['mihomo']);
    }

    Future<void> comesUp(WidgetTester tester) async {
      expect(
        await settle(tester, next, limit: const Duration(seconds: 2)),
        'done',
      );
      expect(service.starts, ['mihomo', 'xray']);
      await event(501);
    }

    testWidgets('starts once the old engine has stopped', (tester) async {
      await replace(tester);
      service.engine = '';
      await event(504);
      await comesUp(tester);
    });

    testWidgets('does not wait for a process that is gone', (tester) async {
      await replace(tester);
      service.restart();
      unawaited(event(509));
      await comesUp(tester);
    });

    testWidgets('does not wait for a report nobody heard', (tester) async {
      await replace(tester);
      service.engine = '';
      unawaited(event(508));
      await comesUp(tester);
    });
  });

  group('a service attached again', () {
    testWidgets('keeps a session whose engine runs', (tester) async {
      useWindows(tester);
      await connected(tester);
      await settle(tester, event(508));
      expect(service.asked, 1);
      expect(status.value.status, VpnStatus.connected);
    });

    testWidgets('ends a session with no engine', (tester) async {
      useWindows(tester);
      await connected(tester);
      service.engine = '';
      await settle(tester, event(508));
      expectServiceStopped();
    });

    testWidgets("leaves the engine's own failure as it is", (tester) async {
      useWindows(tester);
      await connected(tester);
      service.engine = '';
      service.onAsk = () => event(502, '[mihomo] link refused');
      await settle(tester, event(508));
      expect(status.value.reason, '[mihomo] link refused');
    });

    for (final runs in [true, false]) {
      testWidgets('asks until it has an answer, running: $runs', (
        tester,
      ) async {
        useWindows(tester);
        await connected(tester);
        service.answers = false;
        final reattached = event(508);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 2));
        expect(status.value.status, VpnStatus.connected);
        expect(service.asked, greaterThan(1));
        service.answers = true;
        if (!runs) service.engine = '';
        expect(await settle(tester, reattached), 'done');
        runs
            ? expect(status.value.status, VpnStatus.connected)
            : expectServiceStopped();
      });
    }

    testWidgets('a disconnect goes between two questions', (tester) async {
      useWindows(tester);
      await connected(tester);
      service.answers = false;
      final reattached = event(508);
      await tester.pump(const Duration(milliseconds: 50));
      await settle(
        tester,
        core.disconnect(),
        limit: const Duration(seconds: 1),
      );
      expect(status.value.status, VpnStatus.disconnecting);
      expect(await settle(tester, reattached), 'done');
      await event(504);
      expect(status.value.status, VpnStatus.disconnected);
    });

    testWidgets('ends a stop that was over before it', (tester) async {
      useWindows(tester);
      await connected(tester);
      service.die();
      await settle(tester, event(509));
      service.restart();
      await settle(tester, connect(allowElevation: false));
      await settle(tester, core.disconnect());
      expect(service.stops, ['mihomo']);
      service
        ..engine = ''
        ..answers = false;

      final reattached = event(508);
      await tester.pump(const Duration(seconds: 1));
      expect(status.value.status, VpnStatus.disconnecting);
      service.answers = true;
      expect(await settle(tester, reattached), 'done');
      expect(status.value.status, VpnStatus.disconnected);
    });

    testWidgets('leaves a stop under way to its own report', (tester) async {
      useWindows(tester);
      await connected(tester);
      await settle(tester, core.disconnect());
      expect(await settle(tester, event(508)), 'done');
      expect(status.value.status, VpnStatus.disconnecting);
      await event(504);
      expect(status.value.status, VpnStatus.disconnected);
    });

    testWidgets('lets a connect that waits for the stop go on', (tester) async {
      useWindows(tester);
      await connected(tester);
      await settle(tester, core.disconnect());
      service.engine = '';
      final next = outcomeOf(connect());
      await tester.pump(const Duration(milliseconds: 50));
      unawaited(event(508));
      expect(
        await settle(tester, next, limit: const Duration(seconds: 2)),
        'done',
      );
      expect(status.value.status, VpnStatus.connecting);
    });

    testWidgets('settings, then the session, then the hotspot', (tester) async {
      useWindows(tester);
      await connected(tester);
      await GlitchVpnCore.setLogsVerbosity(2);
      await GlitchVpnCore.setConnectionInspector(true);
      await GlitchVpnCore.setMemoryLimit(MemoryLimit.values.first);
      service.steps.clear();
      await settle(tester, event(508));
      expect(service.steps, [
        'logsVerbosity=2',
        'connectionInspector=1',
        'memoryLimit=${MemoryLimit.values.first.bytes}',
        'ask',
        'hotspot',
      ]);
    });

    testWidgets('nothing set is nothing sent', (tester) async {
      useWindows(tester);
      await connected(tester);
      await settle(tester, event(508));
      expect(service.steps, ['ask', 'hotspot']);
    });

    testWidgets('a setting that fails does not stop the next', (tester) async {
      useWindows(tester);
      await GlitchVpnCore.setLogsVerbosity(2);
      await GlitchVpnCore.setConnectionInspector(true);
      service.steps.clear();
      GlitchVpnCore.debugApplySetting = (setting, value) {
        service.steps.add(setting.name);
        if (setting == CoreSetting.logsVerbosity) throw StateError('no pipe');
      };
      await settle(tester, event(508));
      expect(service.steps, [
        'logsVerbosity',
        'connectionInspector',
        'hotspot',
      ]);
    });

    testWidgets('a value set during the restore is the last one sent', (
      tester,
    ) async {
      useWindows(tester);
      await GlitchVpnCore.setLogsVerbosity(1);
      final sent = <int>[];
      final slow = Completer<void>();
      GlitchVpnCore.debugApplySetting = (_, value) async {
        if (value == 1) await slow.future;
        sent.add(value);
      };
      final reattached = event(508);
      await tester.pump();
      await GlitchVpnCore.setLogsVerbosity(2);
      slow.complete();
      await settle(tester, reattached);
      expect(sent.last, 2);
      expect(sent, [2, 1, 2]);
    });

    testWidgets('several during one become one more', (tester) async {
      useWindows(tester);
      await GlitchVpnCore.setLogsVerbosity(1);
      service.steps.clear();
      final slow = Completer<void>();
      GlitchVpnCore.debugApplySetting = (_, _) => slow.future;
      final first = event(508);
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        unawaited(event(508));
      }
      slow.complete();
      await settle(tester, first);
      expect(service.steps, ['hotspot', 'hotspot']);
    });
  });

  group('connect without elevation', () {
    for (final engine in VpnEngine.values) {
      testWidgets('refuses with no service, ${engine.name}', (tester) async {
        useWindows(tester);
        service.die();
        expect(
          await settle(tester, connect(allowElevation: false, engine: engine)),
          refused('SERVICE_NOT_RUNNING'),
        );
        expectServiceStopped();
        expect(service.starts, isEmpty);
        expect(native, isNot(contains('requestAdmin')));
      });

      testWidgets('is refused by an unreached service, ${engine.name}', (
        tester,
      ) async {
        useWindows(tester);
        service.onStart = (_) async => GlitchVpnCoreFfi.serviceUnavailable;
        expect(
          await settle(tester, connect(allowElevation: false, engine: engine)),
          refused('SERVICE_NOT_RUNNING'),
        );
        expectServiceStopped();
      });
    }

    testWidgets('neither starts nor stops an engine of this process', (
      tester,
    ) async {
      useWindows(tester, inService: false);
      admin = true;
      service.engine = 'xray';
      expect(
        await settle(tester, connect(allowElevation: false)),
        refused('SERVICE_NOT_RUNNING'),
      );
      expectServiceStopped();
      expect(service.starts, isEmpty);
      expect(service.stops, isEmpty);
    });

    testWidgets("keeps the engine's own failure apart", (tester) async {
      useWindows(tester);
      service.onStart = (_) async => 1;
      expect(
        await settle(tester, connect(allowElevation: false)),
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'MIHOMO_START_FAILED',
        ),
      );
      expect(status.value.reason, 'EngineStart=1');
    });

    testWidgets('a proxy connect ignores it', (tester) async {
      useWindows(tester);
      service.up = false;
      service.onStart = (_) async => 0;
      expect(
        await settle(tester, connect(allowElevation: false, proxyPort: 1080)),
        'done',
      );
    });
  });

  group('a start the service accepted', () {
    for (final (allowElevation, code) in [
      (false, 'SERVICE_NOT_RUNNING'),
      (true, 'MIHOMO_START_FAILED'),
    ]) {
      testWidgets('is refused once the process is gone: $code', (tester) async {
        useWindows(tester);
        service.onStart = (_) async {
          service.restart(); // a new process, already running
          return 0;
        };
        final connecting = outcomeOf(connect(allowElevation: allowElevation));
        await tester.pump(const Duration(milliseconds: 100));
        final gone = event(509);
        expect(
          await settle(tester, connecting, limit: const Duration(seconds: 1)),
          refused(code),
        );
        expectServiceStopped();
        expect(await settle(tester, gone), 'done');
        expectServiceStopped();
      });

      testWidgets('is refused with no engine and no word of it: $code', (
        tester,
      ) async {
        useWindows(tester);
        service.onStart = (_) async => 0;
        expect(
          await settle(tester, connect(allowElevation: allowElevation)),
          refused(code),
        );
        expectServiceStopped();
      });
    }

    testWidgets('that fails by itself is reported by its event alone', (
      tester,
    ) async {
      useWindows(tester);
      service.onStart = (_) async => 0;
      final connecting = outcomeOf(connect(allowElevation: false));
      await tester.pump(const Duration(milliseconds: 100));
      await event(502, '[mihomo] Failed to start: bad link');
      expect(await settle(tester, connecting), 'done');
      expect(status.value.reason, '[mihomo] Failed to start: bad link');
    });

    testWidgets('stands while the service says nothing', (tester) async {
      useWindows(tester);
      service.answers = false;
      expect(await settle(tester, connect(allowElevation: false)), 'done');
      expect(status.value.status, VpnStatus.connecting);
    });
  });

  group('service stopped stands', () {
    Future<void> lose(WidgetTester tester) async {
      useWindows(tester);
      await connected(tester);
      service.die();
      await settle(tester, event(509));
      expectServiceStopped();
    }

    testWidgets('over a getter and a setter', (tester) async {
      await lose(tester);
      await settle(tester, GlitchVpnCore.getCoreVersions());
      await settle(tester, GlitchVpnCore.getCapabilitiesJson());
      await settle(tester, GlitchVpnCore.setConnectionInspector(true));
      expectServiceStopped();
    });

    testWidgets('over late events of the process', (tester) async {
      await lose(tester);
      await event(500);
      await event(502, '[mihomo] pipe closed');
      await event(503);
      await event(504);
      await event(506);
      await event(300, '{"rx":5,"durationMs":29000}');
      await event(303, '{"ipv4":"203.0.113.7"}');
      await event(302, '{"engine":"mihomo","servers":[{"index":0}]}');
      await settle(tester, event(501));
      await settle(tester, event(505));
      expectServiceStopped();
      expect(core.externalIp, isNull);
      expect(core.serverSelection, isNull);
      expect(VpnStatsChannel.instance.value.durationMs, 0);
    });

    testWidgets('until a live session says connected', (tester) async {
      await lose(tester);
      service.restart();
      service.engine = 'mihomo';
      service.steps.clear();
      await settle(tester, event(501));
      expect(status.value.status, VpnStatus.connected);
      expect(service.steps, ['ask', 'reclaim']);
      await settle(tester, core.disconnect());
      expect(service.stops, ['mihomo']);
    });

    testWidgets('until a disconnect', (tester) async {
      await lose(tester);
      await settle(tester, core.disconnect());
      expect(status.value.status, VpnStatus.disconnected);
    });
  });

  testWidgets('a session that came up before the client was attached is '
      'heard of once it is', (tester) async {
    useWindows(tester);
    await connected(tester);
    service.die();
    await settle(tester, event(509));
    service.restart();
    await settle(tester, connect(allowElevation: false));
    expect(status.value.status, VpnStatus.connecting);

    GlitchVpnCore.debugReclaimStatus = () {
      service.steps.add('reclaim');
      unawaited(event(501));
    };
    service.steps.clear();
    await settle(tester, event(508));
    expect(status.value.status, VpnStatus.connected);
    expect(service.steps, ['ask', 'reclaim', 'hotspot']);

    service.steps.clear();
    await settle(tester, event(508));
    expect(service.steps, ['ask', 'hotspot']);
  });

  testWidgets('a stop the process took with it leaves a later connect alone', (
    tester,
  ) async {
    useWindows(tester);
    await connected(tester);
    await settle(tester, core.disconnect());
    status.emit(VpnStatus.disconnecting);
    final stopping = Completer<void>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'stopTunnel') await stopping.future;
      return call.method == 'serviceAvailable' ? service.up : null;
    });
    final gone = event(509);
    await tester.pump();
    status.emit(VpnStatus.connecting);
    stopping.complete();
    await settle(tester, gone);
    expect(status.value.status, VpnStatus.connecting);
  });

  testWidgets('a getter does not take silence for no session', (tester) async {
    useWindows(tester);
    await connected(tester);
    service.answers = false;
    await settle(tester, GlitchVpnCore.getCoreVersions());
    expect(status.value.status, VpnStatus.connected);
  });

  for (final seed in [1, 2, 3, 4]) {
    for (final endsUp in [true, false]) {
      testWidgets('fifty rounds of a dying service, seed $seed, '
          'ends up: $endsUp', (tester) async {
        useWindows(tester);
        final random = Random(seed);
        Future<void> wait(int milliseconds) =>
            Future<void>.delayed(Duration(milliseconds: milliseconds));
        var process = 1;
        service.onAsk = () => wait(random.nextInt(60));
        service.onStart = (engine) async {
          final served = process;
          await wait(random.nextInt(300));
          if (!service.up || served != process) {
            return GlitchVpnCoreFfi.serviceUnavailable;
          }
          service.engine = engine;
          unawaited(
            wait(random.nextInt(300)).then((_) {
              if (process == served && service.up) unawaited(event(501));
            }),
          );
          await wait(random.nextInt(60));
          return 0;
        };

        var rounds = 0;
        Future<void> dyingService() async {
          while (rounds < 50) {
            await wait(400 + random.nextInt(500));
            service.die();
            final downFor = 50 + random.nextInt(400);
            final toldAfter = random.nextInt(450);
            unawaited(wait(toldAfter).then((_) => event(509)));
            await wait(downFor);
            rounds++;
            if (rounds == 50 && !endsUp) return;
            process++;
            service.restart();
            final attachedAfter = max(0, toldAfter - downFor) + 1;
            unawaited(
              wait(attachedAfter + random.nextInt(200)).then((_) => event(508)),
            );
          }
        }

        final outcomes = <String>{};
        var polling = true;
        Future<void> app() async {
          while (polling) {
            await wait(1000);
            if (!service.up) continue;
            try {
              await connect(allowElevation: false);
              outcomes.add('connected');
            } on PlatformException catch (e) {
              outcomes.add(e.code);
            }
          }
        }

        unawaited(dyingService());
        final appLoop = app();
        const step = Duration(milliseconds: 20);
        var hollow = Duration.zero;
        var pending = Duration.zero;
        Future<void> watch(Duration span) async {
          for (var t = Duration.zero; t < span; t += step) {
            await tester.pump(step);
            final now = status.value.status;
            hollow = now == VpnStatus.connected && service.engine.isEmpty
                ? hollow + step
                : Duration.zero;
            pending = now == VpnStatus.connecting
                ? pending + step
                : Duration.zero;
            expect(hollow, lessThan(const Duration(seconds: 1)));
            expect(pending, lessThan(const Duration(seconds: 5)));
          }
        }

        while (rounds < 50) {
          await watch(const Duration(seconds: 1));
        }
        await watch(const Duration(seconds: 8));

        if (endsUp) {
          expect(status.value.status, VpnStatus.connected);
          expect(service.engine, 'mihomo');
        } else {
          expectServiceStopped();
        }
        expect(outcomes, containsAll(['connected', 'SERVICE_NOT_RUNNING']));
        expect(
          outcomes.difference({'connected', 'SERVICE_NOT_RUNNING', 'BUSY'}),
          isEmpty,
        );
        polling = false;
        expect(await settle(tester, appLoop), 'done');
        expect(await settle(tester, core.disconnect()), 'done');
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }
}
