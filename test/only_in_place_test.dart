import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PluginUtilities;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/glitch_vpn_core_ffi.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';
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

const _link =
    'vless://00000000-0000-4000-8000-000000000001@one.example:443#one';

const _swapCapable =
    '{"engines":["xray","mihomo"],"features":["sessionSwapId","androidSessionGuard"]}';

VpnSessionMark? _handlerMark;
Object? _handlerFailure;
late Completer<void> _handlerDone;

// A system start's handler that asks for a change once its session is up.
@pragma('vm:entry-point')
Future<void> _changeInSystemStart(VpnSystemStart start) async {
  try {
    await GlitchVpnCore.instance.connect(
      engine: VpnEngine.xray,
      config: _link,
      notification: _texts,
      replace: true,
      inPlaceOf: _handlerMark,
    );
  } catch (e) {
    _handlerFailure = e;
  }
  _handlerDone.complete();
}

/// The platform and the core as the plugin sees them. [during] runs something
/// while the named call waits for its answer.
class _Device {
  final calls = <String>[];
  final starts = <Map<String, String>>[];
  final during = <String, Future<void> Function()>{};
  String capabilities = _swapCapable;
  String engine = '';
  String instance = 'core';
  int revision = 0;
  int startResult = 0;
  Object? startError;
  bool changeOpen = false;
  String kind = 'tunnel';
  bool sendsMark = true;
  bool interfaceStands = true;
  bool serviceUp = true;
  bool admin = true;

  Future<void> reach(String wait) async {
    calls.add(wait);
    await during.remove(wait)?.call();
  }

  Future<Object?> onCall(MethodCall call) async {
    await reach(call.method);
    return switch (call.method) {
      'prepareTunnel' => _opened('tunnel', {'fd': 100, 'session': 1}),
      'startProxySession' => _opened('proxy', {'session': 1}),
      'armSessionGuard' => interfaceStands,
      'serviceAvailable' => serviceUp,
      'checkAdmin' => admin,
      'systemStart' => {
        'handle': PluginUtilities.getCallbackHandle(
          _changeInSystemStart,
        )!.toRawHandle(),
        'reason': 'alwaysOn',
      },
      _ => null,
    };
  }

  Map<String, int> _opened(String kind, Map<String, int> session) {
    this.kind = kind;
    return session;
  }

  // As the core says it, in the events that settle.
  String? get swapOf =>
      sendsMark && kind == 'tunnel' ? '$instance:$revision' : null;

  Future<int> start(
    String id, {
    required String config,
    required int tunFd,
    required String dns,
    required int logLevel,
    Map<String, String> opts = const {},
    Map<String, dynamic>? dnsConfig,
  }) async {
    starts.add({'engine': id, ...opts});
    await reach('EngineStart');
    if (startError case final error?) throw error;
    // The core compares the mark when it takes the change.
    final named = opts['swapOf'];
    final result =
        named != null && (changeOpen || named != '$instance:$revision')
        ? GlitchVpnCoreFfi.sessionChangeReplace
        : startResult;
    if (result == 0 && opts['swap'] == '1') changeOpen = true;
    if (result == 0) engine = id;
    return result;
  }

  int stop(String id) {
    calls.add('EngineStop');
    engine = '';
    return 0;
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
  late StreamSubscription<VpnStatusUpdate> subscription;
  late VpnSessionMark mark;

  void useWindows({required bool service}) {
    GlitchVpnCore.debugAndroid = false;
    GlitchVpnCore.debugWindowsInitialization = (
      isDebug: !service,
      setUseServiceIPC: (_) {},
      initialize: () async {},
    );
  }

  setUp(() {
    device = _Device();
    statuses = [];
    status.emit(VpnStatus.disconnected);
    useWindows(service: false);
    GlitchVpnCore.debugAndroid = true;
    GlitchVpnCore.debugRegisterStatus = (_) {};
    GlitchVpnCore.debugReclaimStatus = () {};
    GlitchVpnCore.debugActiveEngine = () => device.engine;
    GlitchVpnCore.debugAskRunningEngine = (_) async => device.engine;
    GlitchVpnCore.debugEngineStop = (id) => device.stop(id);
    GlitchVpnCore.debugEngineStart = device.start;
    GlitchVpnCore.debugSetTun2SocksConfig =
        ({required mtu, required udpTimeoutSeconds}) {};
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async =>
        device.capabilities;
    messenger.setMockMethodCallHandler(_channel, (call) => device.onCall(call));
    subscription = status.stream.listen((update) {
      statuses.add(update.status);
    });
  });

  tearDown(() async {
    await subscription.cancel();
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

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 10));

  Future<void> connect({
    VpnEngine engine = VpnEngine.xray,
    int? proxyPort,
    bool replace = false,
  }) => core.connect(
    engine: engine,
    config: _link,
    notification: _texts,
    proxyPort: proxyPort,
    replace: replace,
  );

  Future<void> changeInPlace({
    VpnEngine engine = VpnEngine.xray,
    String geoAssetsDir = '',
    int? proxyPort,
    VpnSessionMark? of,
    Set<String>? mayLack,
  }) => core.connect(
    engine: engine,
    config: _link,
    notification: _texts,
    geoAssetsDir: geoAssetsDir,
    proxyPort: proxyPort,
    replace: true,
    inPlaceOf: of ?? mark,
    mayLack: mayLack,
  );

  Future<void> snapshot({
    String engine = 'xray',
    Map<String, Object?>? open,
    Map<String, Object?>? last,
  }) => event(
    511,
    jsonEncode({
      'instance': device.instance,
      'revision': device.revision,
      'engine': engine,
      if (engine.isNotEmpty && open == null) 'swapOf': ?device.swapOf,
      'open': ?open,
      'last': ?last,
    }),
  );

  /// A session the core starts, as every isolate hears of it.
  Future<void> nextSession() async {
    device
      ..revision += 1
      ..engine = 'xray';
    await event(500);
    await event(501);
    await snapshot();
    await settle();
  }

  Future<void> sessionUp({int? proxyPort}) async {
    await connect(proxyPort: proxyPort);
    await nextSession();
    expect(status.value.status, VpnStatus.connected);
    mark = VpnSessionMark('${device.instance}:${device.revision}');
    device.calls.clear();
    device.starts.clear();
    statuses.clear();
  }

  Matcher refused(String code) => throwsA(
    isA<PlatformException>().having((error) => error.code, 'code', code),
  );
  final notPossible = refused('SWAP_NOT_POSSIBLE');

  Map<String, Object?> change(String phase, {String? reason, int? start}) {
    final asked = device.starts[start ?? device.starts.length - 1];
    device.changeOpen = phase == 'switching' || reason == 'superseded';
    return {
      'id': asked['swapId'],
      'instance': device.instance,
      'revision': ++device.revision,
      'phase': phase,
      'engine': asked['engine'],
      'from': 'xray',
      'reason': ?reason,
      if (phase == 'switched' || reason == 'start' || reason == 'rules')
        'swapOf': ?device.swapOf,
    };
  }

  Future<void> swapEvent(String phase, {String? reason, int? start}) =>
      event(510, jsonEncode(change(phase, reason: reason, start: start)));

  Future<void> untilAsked([int count = 1]) async {
    for (var i = 0; i < 50 && device.starts.length < count; i++) {
      await settle();
    }
    expect(device.starts, hasLength(count));
  }

  void expectUntouched() {
    expect(statuses, isEmpty);
    expect(status.value.status, VpnStatus.connected);
    expect(core.sessionMark, mark);
    expect(device.engine, 'xray');
    for (final call in [
      'EngineStop',
      'stopTunnel',
      'prepareTunnel',
      'startProxySession',
      'showNotificationPhase',
      'checkAdmin',
      'requestAdmin',
    ]) {
      expect(device.calls, isNot(contains(call)));
    }
  }

  group('a change that may lack only the lists it names', () {
    const lists = {'geosite:ads', 'geoip:cn'};

    test('hands them to the core, and any other change none', () async {
      device.capabilities = _swapCapable.replaceFirst(
        '"sessionSwapId"',
        '"sessionSwapId","sessionSwapMayLack"',
      );
      await sessionUp();
      for (final (mayLack, sent) in [
        (lists, 'geosite:ads,geoip:cn'),
        (const <String>{}, ''),
        (null, null),
      ]) {
        device.starts.clear();
        final changing = changeInPlace(of: core.sessionMark, mayLack: mayLack);
        await untilAsked();
        expect(device.starts.single['swapMayLack'], sent);
        await swapEvent('switching');
        await swapEvent('switched');
        await changing;
      }
    });

    test(
      'leaves the session where the core says it would lose rules',
      () async {
        device.capabilities = _swapCapable.replaceFirst(
          '"sessionSwapId"',
          '"sessionSwapId","sessionSwapMayLack"',
        );
        await sessionUp();
        final changing = expectLater(
          changeInPlace(mayLack: lists),
          refused('SWAP_LOSES_RULES'),
        );
        await untilAsked();
        await swapEvent('switching');
        await swapEvent('failed', reason: 'rules');
        await changing;
        expect(statuses.toSet(), {VpnStatus.connected});
        expect(device.calls, isNot(contains('EngineStop')));
      },
    );

    test(
      'is not made of a proxy, nor by a core that would not heed them',
      () async {
        await sessionUp();
        await expectLater(changeInPlace(mayLack: lists), notPossible);
        await expectLater(
          changeInPlace(mayLack: lists, proxyPort: 1080),
          notPossible,
        );
        expect(device.starts, isEmpty);
        expectUntouched();
      },
    );

    test('needs the session it is for', () async {
      await sessionUp();
      await expectLater(
        core.connect(
          engine: VpnEngine.xray,
          config: _link,
          notification: _texts,
          replace: true,
          mayLack: lists,
        ),
        throwsArgumentError,
      );
      expectUntouched();
    });
  });

  for (final engine in VpnEngine.values) {
    test('a ${engine.name} session takes the running one\'s place', () async {
      await sessionUp();
      final changing = changeInPlace(engine: engine);
      await untilAsked();
      expect(device.starts.single['swap'], '1');
      expect(device.starts.single['swapOf'], mark.value);
      await swapEvent('switching');
      await swapEvent('switched');
      await changing;

      expect(statuses.toSet(), {VpnStatus.connected});
      expect(device.calls, isNot(contains('EngineStop')));
      expect(device.calls, isNot(contains('prepareTunnel')));
    });
  }

  for (final current in VpnStatus.values) {
    if (current == VpnStatus.connected) continue;
    test('nothing happens while the status is ${current.name}', () async {
      await sessionUp();
      status.emit(current, reason: 'why');
      statuses.clear();

      await expectLater(changeInPlace(), notPossible);

      expect(statuses, isEmpty);
      expect(status.value.status, current);
      expect(status.value.reason, 'why');
      expect(device.calls, isEmpty);
      expect(device.starts, isEmpty);
    });
  }

  test('an open change is not replaced', () async {
    await sessionUp();
    final asked = connect(engine: VpnEngine.mihomo, replace: true);
    await untilAsked();
    // Not heard of as open yet: the core refuses it.
    await expectLater(changeInPlace(), notPossible);
    expect(device.starts, hasLength(2));
    await swapEvent('switching', start: 0);
    await expectLater(changeInPlace(), notPossible);
    expect(device.starts, hasLength(2));
    await swapEvent('switched', start: 0);
    await asked;
    expect(status.value.status, VpnStatus.connected);
    expect(device.calls, isNot(contains('EngineStop')));
  });

  for (final heard in [true, false]) {
    test('a change left unanswered, its opening heard = $heard, does not '
        'refuse the mark told after it', () async {
      await sessionUp();
      GlitchVpnCore.sessionChangeCompletionLimit = const Duration(
        milliseconds: 40,
      );
      final lost = expectLater(
        connect(replace: true),
        refused('SWAP_UNANSWERED'),
      );
      await untilAsked();
      if (heard) await swapEvent('switching');
      await lost;
      expect(core.sessionMark, heard ? isNull : mark);
      await expectLater(changeInPlace(), notPossible);

      // The change has ended, and the replay says only what runs.
      device
        ..changeOpen = false
        ..revision += 1;
      await snapshot();
      await settle();
      GlitchVpnCore.sessionChangeCompletionLimit = const Duration(seconds: 30);
      final changing = changeInPlace(of: core.sessionMark);
      final before = device.starts.length;
      await untilAsked(before + 1);
      await swapEvent('switched');
      await changing;
    });
  }

  test('a change asked for earlier is not replaced', () async {
    await sessionUp();
    // The first call has the lock and has not reached the core.
    final asked = connect(engine: VpnEngine.mihomo, replace: true);
    final late = expectLater(changeInPlace(), notPossible);
    await late;
    await swapEvent('switched', start: 0);
    await asked;
    expect(device.starts.first['engine'], 'mihomo');
    expect(device.engine, 'mihomo');
    expect(device.calls, isNot(contains('EngineStop')));
  });

  test('a change asked for later wins', () async {
    await sessionUp();
    final early = expectLater(changeInPlace(), refused('SWAP_SUPERSEDED'));
    final asked = connect(engine: VpnEngine.mihomo, replace: true);
    await untilAsked(2);
    await swapEvent('failed', reason: 'superseded', start: 0);
    await swapEvent('switched');
    await asked;
    await early;
  });

  test('a core that answers replace leaves the session', () async {
    await sessionUp();
    device.startResult = GlitchVpnCoreFfi.sessionChangeReplace;
    await expectLater(changeInPlace(), notPossible);
    expectUntouched();
    expect(device.starts.single['swap'], '1');
    expect(device.calls, contains('dropSessionGuard'));
  });

  test('a core without the feature is not asked', () async {
    await sessionUp();
    GlitchVpnCore.debugResetCapabilitiesCache();
    device.capabilities = '{"engines":["xray"],"features":[]}';
    await expectLater(changeInPlace(), notPossible);
    expectUntouched();
    expect(device.starts, isEmpty);
  });

  test('a proxy cannot take a tunnel\'s place', () async {
    await sessionUp();
    await expectLater(changeInPlace(proxyPort: 1080), notPossible);
    expectUntouched();
    expect(device.starts, isEmpty);
  });

  test('a tunnel cannot take a proxy\'s place', () async {
    await sessionUp(proxyPort: 1080);
    await expectLater(changeInPlace(), notPossible);
    expect(statuses, isEmpty);
    expect(device.starts, isEmpty);
  });

  test('another Android interface is refused', () async {
    await sessionUp();
    device.interfaceStands = false;
    await expectLater(changeInPlace(), notPossible);
    expectUntouched();
    expect(device.starts, isEmpty);
  });

  test('a new engine that does not start keeps its own code', () async {
    await sessionUp();
    final failed = expectLater(changeInPlace(), refused('SWAP_FAILED'));
    await untilAsked();
    await swapEvent('switching');
    await swapEvent('failed', reason: 'start');
    await failed;
    expect(status.value.status, VpnStatus.connected);
  });

  test('it needs replace', () async {
    await expectLater(
      core.connect(
        engine: VpnEngine.xray,
        config: _link,
        notification: _texts,
        inPlaceOf: const VpnSessionMark('core:1'),
      ),
      throwsArgumentError,
    );
    expect(device.calls, isEmpty);
  });

  group('Windows', () {
    Future<void> serviceSessionUp() async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      await sessionUp();
    }

    for (final admin in [true, false]) {
      test('without the service nothing is asked, admin = $admin', () async {
        await serviceSessionUp();
        device
          ..serviceUp = false
          ..admin = admin;
        await expectLater(changeInPlace(), notPossible);
        expectUntouched();
        expect(device.starts, isEmpty);
      });
    }

    test('a session in this process is changed without a prompt', () async {
      useWindows(service: false);
      await sessionUp();
      device.admin = false;
      final changing = changeInPlace();
      await untilAsked();
      await swapEvent('switched');
      await changing;
      expect(device.calls, isNot(contains('checkAdmin')));
      expect(device.calls, isNot(contains('requestAdmin')));
    });

    test('a service that goes while it is looked for', () async {
      await serviceSessionUp();
      device.during['serviceAvailable'] = () async {
        unawaited(event(509));
        await settle();
      };
      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, isEmpty);
    });

    test('a stop while the service is looked for', () async {
      await serviceSessionUp();
      device.during['serviceAvailable'] = () async {
        unawaited(core.disconnect());
        await settle();
      };
      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, isEmpty);
      await settle();
      await event(504);
      expect(status.value.status, VpnStatus.disconnected);
    });
  });

  for (final wait in ['armSessionGuard', 'EngineStart']) {
    group('while $wait is awaited', () {
      final beforeCore = wait != 'EngineStart';

      setUp(() async {
        await sessionUp();
        device.startResult = GlitchVpnCoreFfi.sessionChangeReplace;
      });

      test('a disconnect stands', () async {
        device.during[wait] = () async {
          unawaited(core.disconnect());
          await settle();
        };
        await expectLater(changeInPlace(), notPossible);
        await settle();
        await event(504);

        expect(statuses, [VpnStatus.disconnecting, VpnStatus.disconnected]);
        expect(
          device.calls.where((call) => call == 'EngineStop'),
          hasLength(1),
        );
        expect(device.starts, hasLength(beforeCore ? 0 : 1));
        expect(device.calls, isNot(contains('prepareTunnel')));
      });

      test('a session the core has ended stays off', () async {
        device.during[wait] = () async {
          device.engine = '';
          await event(503);
          await event(504);
        };
        await expectLater(changeInPlace(), notPossible);
        await settle();

        expect(statuses, [VpnStatus.disconnecting, VpnStatus.disconnected]);
        expect(device.starts, hasLength(beforeCore ? 0 : 1));
        expect(device.calls, isNot(contains('EngineStop')));
        expect(device.calls, isNot(contains('prepareTunnel')));
      });

      test('the next session is left alone', () async {
        device.startResult = 0;
        device.during[wait] = () async {
          await event(503);
          await event(504);
          await nextSession();
        };
        await expectLater(changeInPlace(), notPossible);

        expect(status.value.status, VpnStatus.connected);
        expect(core.sessionMark, isNot(mark));
        expect(core.sessionMark, isNotNull);
        expect(device.starts, hasLength(beforeCore ? 0 : 1));
        expect(device.calls, isNot(contains('EngineStop')));
        expect(device.calls, contains('dropSessionGuard'));
      });

      test('the next session is left alone before it is heard of', () async {
        device.startResult = 0;
        device.during[wait] = () async => device.revision++;
        await expectLater(changeInPlace(), notPossible);
        expectUntouched();
        // Never a mark fresher than the one the caller judged.
        expect(device.starts.single['swapOf'], mark.value);
      });
    });
  }

  group('in a system start', () {
    Future<void> change() async {
      _handlerMark = mark;
      _handlerFailure = null;
      _handlerDone = Completer();
      GlitchVpnCore.debugSystemStartEngineRunning = () => true;
      addTearDown(() => GlitchVpnCore.debugSystemStartEngineRunning = null);
      unawaited(
        GlitchVpnCore.debugOnNativeCall(const MethodCall('runSystemStart', 7)),
      );
      // Shorter than a connect waits for a stop to end.
      await _handlerDone.future.timeout(const Duration(seconds: 5));
      expect(device.calls, contains('checkSystemStart'));
      expect(
        _handlerFailure,
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'SWAP_NOT_POSSIBLE',
        ),
      );
      expect(device.starts, isEmpty);
    }

    test('a stop under way is not waited for', () async {
      await sessionUp();
      device.during['checkSystemStart'] = () => event(503);
      await change();
      expect(statuses, [VpnStatus.disconnecting]);
    });

    test('a cancelled one reads the same', () async {
      await sessionUp();
      device.during['checkSystemStart'] = () async =>
          throw PlatformException(code: 'SYSTEM_START_CANCELLED');
      await change();
      expectUntouched();
    });
  });

  test('a session that fails while the arguments are checked', () async {
    await sessionUp();
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugCapabilitiesJsonProvider = () async {
      await event(502, 'the engine died');
      device.calls.clear();
      return device.capabilities;
    };
    await expectLater(changeInPlace(), notPossible);
    expect(statuses, [VpnStatus.error]);
    expect(status.value.reason, 'the engine died');
    expect(device.calls, isNot(contains('stopTunnel')));
    expect(device.starts, isEmpty);
  });

  for (final (name, set) in [
    ('throws', (_Device device) => device.startError = StateError('ffi')),
    ('answers something else', (_Device device) => device.startResult = 9),
  ]) {
    test('a request that $name was not taken', () async {
      await sessionUp();
      set(device);
      await expectLater(changeInPlace(), notPossible);
      expectUntouched();
      expect(device.calls, contains('dropSessionGuard'));
    });
  }

  test('a stop while the call waits for its turn', () async {
    await sessionUp();
    device.during['showNotificationPhase'] = () async {
      await expectLater(changeInPlace(), notPossible);
    };
    await core.disconnect();
    await event(504);
    expect(device.starts, isEmpty);
    expect(status.value.status, VpnStatus.disconnected);
  });

  test('a disconnect after the core has taken the change ends both', () async {
    await sessionUp();
    final ended = expectLater(changeInPlace(), refused('REPLACE_CANCELLED'));
    await untilAsked();
    await settle();
    await core.disconnect();
    await event(504);
    await ended;
    expect(status.value.status, VpnStatus.disconnected);
  });

  test('a bad argument sends no status', () async {
    await sessionUp();
    await expectLater(
      changeInPlace(geoAssetsDir: 'relative'),
      refused('RELATIVE_GEO_PATH'),
    );
    expectUntouched();
  });

  test('a first read of the capabilities sends no status', () async {
    await sessionUp();
    GlitchVpnCore.debugResetCapabilitiesCache();
    GlitchVpnCore.debugCapabilitiesJsonProvider = null;
    device.engine = '';
    await expectLater(changeInPlace(), notPossible);
    expect(statuses, isEmpty);
    expect(status.value.status, VpnStatus.connected);
    expect(device.starts, isEmpty);
    expect(device.calls, isNot(contains('EngineStop')));
  });

  group('the mark', () {
    late List<VpnSessionMark?> heard;

    setUp(() {
      heard = [];
      void hear() => heard.add(core.sessionMarkListenable.value);
      core.sessionMarkListenable.addListener(hear);
      addTearDown(() => core.sessionMarkListenable.removeListener(hear));
    });

    VpnSessionMark markOf(int revision) =>
        VpnSessionMark('${device.instance}:$revision');

    test('comes after connected and says so itself', () async {
      final streamed = <VpnSessionMark>[];
      final sub = core.onSessionMarkChanged.listen(streamed.add);
      await connect();
      await event(500);
      await event(501);
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, isNull);
      expect(heard, isEmpty);

      device.revision = 4;
      statuses.clear();
      await snapshot();
      await settle();
      expect(statuses, isEmpty);
      expect(core.sessionMark, markOf(4));
      expect(heard, [markOf(4)]);
      await snapshot();
      await settle();
      expect(heard, [markOf(4)]);
      expect(streamed, [markOf(4)]);
      await sub.cancel();
    });

    test('is gone while a change is open and new once it settles', () async {
      await sessionUp();
      heard.clear();
      final changing = changeInPlace();
      await untilAsked();
      await swapEvent('switching');
      expect(core.sessionMark, isNull);
      await swapEvent('switched');
      await changing;
      expect(heard, [null, markOf(3)]);
    });

    test('is new after a return to the previous session', () async {
      await sessionUp();
      final failed = expectLater(changeInPlace(), refused('SWAP_FAILED'));
      await untilAsked();
      await swapEvent('switching');
      await swapEvent('failed', reason: 'start');
      await failed;
      expect(core.sessionMark, markOf(3));

      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, hasLength(1));
    });

    test('is new after a request refused for its options', () async {
      await sessionUp();
      final failed = expectLater(changeInPlace(), refused('SWAP_FAILED'));
      await untilAsked();
      await swapEvent('failed', reason: 'start');
      await failed;
      expect(core.sessionMark, markOf(2));
    });

    test('can be used by the listener that hears of it', () async {
      await sessionUp();
      final first = changeInPlace();
      await untilAsked();
      Future<void>? next;
      void ask() {
        if (core.sessionMark case final fresh? when next == null) {
          next = changeInPlace(of: fresh);
        }
      }

      core.sessionMarkListenable.addListener(ask);
      addTearDown(() => core.sessionMarkListenable.removeListener(ask));
      await swapEvent('switching');
      await swapEvent('switched');
      await first;
      await untilAsked(2);
      expect(device.starts.last['swapOf'], markOf(3).value);
      await swapEvent('switched');
      await next;
    });

    test('does not come from a superseded change', () async {
      await sessionUp();
      final first = expectLater(
        connect(replace: true),
        refused('SWAP_SUPERSEDED'),
      );
      await untilAsked();
      await swapEvent('switching');
      final second = connect(replace: true);
      await untilAsked(2);
      await swapEvent('failed', reason: 'superseded', start: 0);
      expect(core.sessionMark, isNull);
      await swapEvent('switching');
      await swapEvent('switched');
      await first;
      await second;
      expect(core.sessionMark, markOf(device.revision));
    });

    test('goes with a disconnect', () async {
      await sessionUp();
      await core.disconnect();
      expect(core.sessionMark, isNull);
      await event(504);
      await snapshot(engine: '');
      expect(core.sessionMark, isNull);
    });

    for (final code in [500, 501, 502, 503, 504, 505, 506]) {
      test('goes with event $code', () async {
        await sessionUp();
        await event(code);
        expect(core.sessionMark, isNull);
      });
    }

    test('comes back when the interface attaches to a session', () async {
      await sessionUp();
      GlitchVpnCore.debugResetInitialization();
      GlitchVpnCore.debugResetCapabilitiesCache();
      status.emit(VpnStatus.disconnected);
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, isNull);
      await event(501);
      await snapshot();
      await settle();
      expect(core.sessionMark, mark);
    });

    test('does not outlive a session the service has ended', () async {
      await sessionUp();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      expect(status.value.status, VpnStatus.disconnected);
      expect(core.sessionMark, isNull);

      device.engine = 'mihomo';
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, isNull);
      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, isEmpty);
    });

    test('is never there for a proxy another isolate opened', () async {
      device
        ..kind = 'proxy'
        ..engine = 'xray';
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      await event(501);
      await snapshot();
      await settle();
      expect(heard, isEmpty);
    });

    for (final engine in ['', 'xray']) {
      test('is not touched by an older snapshot, engine = "$engine"', () async {
        device.revision = 5;
        await sessionUp();
        heard.clear();
        device.revision = 3;
        await snapshot(engine: engine);
        await settle();
        expect(core.sessionMark, mark);
        expect(heard, isEmpty);
      });

      test('is not touched by another instance, engine = "$engine"', () async {
        await sessionUp();
        heard.clear();
        device
          ..instance = 'foreign'
          ..revision = 9;
        await snapshot(engine: engine);
        await settle();
        expect(core.sessionMark, mark);
        expect(heard, isEmpty);
      });
    }

    test('is not touched by a change of another instance', () async {
      await sessionUp();
      heard.clear();
      for (final phase in ['switching', 'switched']) {
        await event(
          510,
          jsonEncode({
            'id': 'foreign',
            'instance': 'foreign',
            'revision': 9,
            'phase': phase,
            'engine': 'xray',
            'from': 'xray',
            if (phase == 'switched') 'swapOf': 'foreign:9',
          }),
        );
      }
      await settle();
      expect(heard, isEmpty);
    });

    test('follows a change of another isolate, and no older word', () async {
      device.revision = 3;
      await sessionUp();
      heard.clear();
      Future<void> foreign(String phase, int revision) => event(
        510,
        jsonEncode({
          'id': 'another-isolate',
          'instance': 'core',
          'revision': revision,
          'phase': phase,
          'engine': 'mihomo',
          'from': 'xray',
          if (phase == 'switched') 'swapOf': 'core:$revision',
        }),
      );
      await foreign('switching', 5);
      expect(core.sessionMark, isNull);
      await foreign('switched', 6);
      expect(core.sessionMark, markOf(6));

      device.revision = 4;
      await snapshot();
      await settle();
      expect(heard, [null, markOf(6)]);
    });

    test('says nothing of a replayed end with the next change open', () async {
      await sessionUp();
      final changing = changeInPlace();
      await untilAsked();
      heard.clear();
      final last = change('switched');
      final open = {...change('switching'), 'id': 'another-isolate'};
      await snapshot(last: last, open: open);
      await changing;
      await settle();
      expect(heard, [null]);
    });

    test('stays away while the replay shows a change open', () async {
      await sessionUp();
      final changing = changeInPlace();
      await untilAsked();
      await event(501);
      await snapshot(open: change('switching'));
      expect(core.sessionMark, isNull);
      await swapEvent('switched');
      await changing;
      await settle();
      expect(core.sessionMark, markOf(device.revision));
    });

    test('is the new service\'s after a restart', () async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      await sessionUp();
      device.engine = '';
      unawaited(event(509));
      expect(core.sessionMark, isNull);
      await settle();
      // Still on its way from the process that ended.
      await snapshot();
      await settle();
      expect(core.sessionMark, isNull);

      device
        ..instance = 'next'
        ..revision = 0;
      await connect();
      await event(500);
      await event(501);
      device.instance = 'core';
      await snapshot();
      await settle();
      expect(core.sessionMark, isNull);
      device.instance = 'next';
      await nextSession();
      expect(core.sessionMark, const VpnSessionMark('next:1'));
      device.starts.clear();
      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, isEmpty);
    });

    test('is never there for a proxy', () async {
      await sessionUp(proxyPort: 1080);
      expect(heard, isEmpty);
      expect(core.sessionMark, isNull);
    });

    test('is never there with a core that takes none', () async {
      device.sendsMark = false;
      await sessionUp();
      expect(heard, isEmpty);
      await expectLater(changeInPlace(), notPossible);
      expect(device.starts, isEmpty);
    });

    for (final initialized in [true, false]) {
      test('is there for another isolate\'s tunnel after a proxy, '
          'initialized = $initialized', () async {
        await sessionUp(proxyPort: 1080);
        await event(503);
        await event(504);
        device.kind = 'tunnel';
        if (initialized) await GlitchVpnCore.initialize();
        await nextSession();
        mark = markOf(device.revision);
        expect(core.sessionMark, mark);

        final changing = changeInPlace();
        await untilAsked();
        await swapEvent('switched');
        await changing;
        expect(core.sessionMark, markOf(device.revision));
      });

      test('is the service\'s after a proxy of this process, '
          'initialized = $initialized', () async {
        useWindows(service: true);
        await GlitchVpnCore.initialize();
        device
          ..instance = 'local'
          ..kind = 'proxy';
        await sessionUp(proxyPort: 1080);
        await event(503);
        await event(504);

        device
          ..instance = 'service'
          ..kind = 'tunnel'
          ..revision = 0
          ..engine = 'xray';
        if (initialized) await GlitchVpnCore.initialize();
        await nextSession();
        mark = markOf(1);
        expect(core.sessionMark, mark);
        final changing = changeInPlace();
        await untilAsked();
        await swapEvent('switching');
        await swapEvent('switched');
        await changing;
        expect(core.sessionMark, markOf(3));
      });
    }

    test('of a newer session stays when an older one is refused', () async {
      await sessionUp();
      device.during['EngineStart'] = nextSession;
      await expectLater(changeInPlace(), notPossible);
      expect(core.sessionMark, markOf(device.revision));
    });

    test('and the session outlive an old terminal snapshot', () async {
      device.revision = 3;
      await sessionUp();
      Map<String, Object?> told(String phase, int revision, String? reason) => {
        'id': 'another-isolate',
        'instance': 'core',
        'revision': revision,
        'phase': phase,
        'engine': 'xray',
        'from': 'xray',
        'reason': ?reason,
        if (phase == 'switched') 'swapOf': 'core:$revision',
      };
      await event(510, jsonEncode(told('switched', 6, null)));
      expect(core.sessionMark, markOf(6));

      device.revision = 5;
      await snapshot(engine: '', last: told('failed', 5, 'restore'));
      await settle();
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, markOf(6));
    });

    test('of an ended session is not the next start\'s', () async {
      await sessionUp();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      device.engine = '';
      await connect();
      // Ahead of the core's own word.
      await GlitchVpnCore.debugOnNativeCall(
        const MethodCall('sessionConnected'),
      );
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, isNull);
    });

    test('of the session before is refused until the next one\'s is heard, '
        'with another engine found running', () async {
      await sessionUp();
      device
        ..revision += 1
        ..engine = 'mihomo';
      await GlitchVpnCore.initialize();
      statuses.clear();
      await expectLater(changeInPlace(), notPossible);
      expect(statuses, isEmpty);
      expect(device.engine, 'mihomo');
      expect(device.calls, isNot(contains('EngineStop')));
      expect(device.calls, isNot(contains('prepareTunnel')));

      await event(501);
      await snapshot(engine: 'mihomo');
      expect(core.sessionMark, markOf(device.revision));
    });

    test('is there for a start of another isolate', () async {
      await GlitchVpnCore.initialize();
      await nextSession();
      expect(core.sessionMark, markOf(device.revision));
      await GlitchVpnCore.initialize();
      expect(core.sessionMark, markOf(device.revision));
    });

    test('is there with initialize between the 501 and the 511', () async {
      await GlitchVpnCore.initialize();
      await event(504);
      device
        ..engine = 'xray'
        ..revision = 2;
      await event(500);
      await event(501);
      await GlitchVpnCore.initialize();
      await snapshot();
      expect(core.sessionMark, markOf(2));
    });

    test('stays when initialize follows another isolate\'s change of '
        'engine', () async {
      await sessionUp();
      for (final phase in ['switching', 'switched']) {
        device.revision++;
        await event(
          510,
          jsonEncode({
            'id': 'another-isolate',
            'instance': device.instance,
            'revision': device.revision,
            'phase': phase,
            'engine': 'mihomo',
            'from': 'xray',
            if (phase == 'switched') 'swapOf': ?device.swapOf,
          }),
        );
      }
      device.engine = 'mihomo';
      await GlitchVpnCore.initialize();
      expect(core.sessionMark, markOf(device.revision));
    });

    test('stands through a lost link', () async {
      await sessionUp();
      heard.clear();
      for (final linkUp in [false, true]) {
        await event(300, jsonEncode({'linkUp': linkUp}));
      }
      expect(core.sessionMark, mark);
      expect(heard, isEmpty);
    });

    test('cannot be written from outside', () async {
      await connect();
      await event(501);
      final dynamic listenable = core.sessionMarkListenable;
      expect(
        () => listenable.value = const VpnSessionMark('core:9'),
        throwsNoSuchMethodError,
      );
      expect(core.sessionMark, isNull);
    });

    test('stands when the core refuses the options of a change', () async {
      await sessionUp();
      device.startResult = GlitchVpnCoreFfi.sessionChangeReplace;
      await expectLater(changeInPlace(), notPossible);
      expect(core.sessionMark, mark);

      device.startResult = 0;
      final changing = changeInPlace();
      await untilAsked(2);
      await swapEvent('switched');
      await changing;
    });

    test('is the running session\'s after a late one of the session '
        'before', () async {
      await sessionUp();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      await GlitchVpnCore.initialize();
      expect(status.value.status, VpnStatus.connected);
      expect(core.sessionMark, isNull);

      // Still on its way from the session that ended.
      await snapshot();
      device.revision = 3;
      statuses.clear();
      await expectLater(changeInPlace(), notPossible);
      expect(statuses, isEmpty);
      await event(501);
      await snapshot();
      expect(core.sessionMark, markOf(3));
    });

    test('is there for a start of this isolate after a session whose end only '
        'the service told', () async {
      await sessionUp();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      await GlitchVpnCore.initialize();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      device.engine = '';
      await connect();
      await nextSession();
      expect(core.sessionMark, markOf(device.revision));
    });

    test('comes with a change of a session found running', () async {
      await sessionUp();
      await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
      await GlitchVpnCore.initialize();
      final changing = connect(replace: true);
      await untilAsked();
      await swapEvent('switching');
      await swapEvent('switched');
      await changing;
      expect(core.sessionMark, markOf(device.revision));
    });

    test('is there for a start that initialize meets', () async {
      await sessionUp();
      await event(503);
      await event(504);
      device
        ..revision += 1
        ..engine = 'xray';
      await event(500);
      await GlitchVpnCore.initialize();
      await event(501);
      await snapshot();
      expect(core.sessionMark, markOf(device.revision));
    });

    test('is not the service\'s while a proxy of this process runs', () async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      device
        ..instance = 'local'
        ..kind = 'proxy';
      await sessionUp(proxyPort: 1080);

      device
        ..instance = 'service'
        ..kind = 'tunnel'
        ..revision = 5;
      await event(501);
      await snapshot();
      await settle();
      expect(heard, isEmpty);
      expect(core.proxyCredentials, isNotNull);

      // Still the proxy of this process: its change is no request to the service.
      final changing = connect(replace: true);
      await settle();
      await event(504);
      await untilAsked();
      expect(device.starts.single['swap'], isNull);
      await changing;
    });

    test('is not the service\'s when initialize meets the start of a proxy '
        'of this process', () async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      await event(504);
      device.during['EngineStart'] = () async {
        device.engine = 'xray';
        await GlitchVpnCore.initialize();
      };
      await connect(proxyPort: 1080);
      await event(500);
      await event(501);
      device
        ..instance = 'service'
        ..kind = 'tunnel'
        ..revision = 5;
      await snapshot();
      expect(heard, isEmpty);
    });

    test('comes back with a service that answers again', () async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      await sessionUp();
      await event(508);
      await event(501);
      await snapshot();
      expect(core.sessionMark, mark);
    });

    test('is there for a session the service was asked about', () async {
      useWindows(service: true);
      await GlitchVpnCore.initialize();
      await sessionUp();
      status.emit(VpnStatus.error, reason: 'service stopped');
      await event(501);
      expect(status.value.status, VpnStatus.connected);
      await snapshot();
      expect(core.sessionMark, mark);
    });

    test('is not sent by a plain replace', () async {
      await sessionUp();
      final changing = connect(replace: true);
      await untilAsked();
      expect(device.starts.single['swapOf'], isNull);
      await swapEvent('switched');
      await changing;
    });
  });
}
