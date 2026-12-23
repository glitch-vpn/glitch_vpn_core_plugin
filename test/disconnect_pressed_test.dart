import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/src/core_status_port.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';

const _channel = MethodChannel('glitch_vpn_core');

var _handlerRan = false;
var _initDone = false;
var _sawInitBeforeHandler = false;
var _disconnects = 0;
var _engineStops = 0;
var _steps = <String>[];
var _sources = <VpnDisconnectSource>[];

@pragma('vm:entry-point')
Future<void> _recordingDisconnect(VpnDisconnectSource source) async {
  _sources.add(source);
  _sawInitBeforeHandler = _initDone;
  _handlerRan = true;
  VpnStatusChannel.instance.emit(VpnStatus.disconnecting);
}

@pragma('vm:entry-point')
Future<void> _idleDisconnect(VpnDisconnectSource source) async {
  _sources.add(source);
  _handlerRan = true;
}

@pragma('vm:entry-point')
Future<void> _hangingDisconnect(VpnDisconnectSource source) async {
  _sources.add(source);
  _handlerRan = true;
  await Completer<void>().future;
}

@pragma('vm:entry-point')
Future<void> _throwingDisconnect(VpnDisconnectSource source) async {
  _sources.add(source);
  throw StateError('handler failed');
}

@pragma('vm:entry-point')
Future<void> _disconnectThenThrow(VpnDisconnectSource source) async {
  _sources.add(source);
  await GlitchVpnCore.instance.disconnect();
  throw StateError('record failed');
}

@pragma('vm:entry-point')
void _wrongSignature() {}

@pragma('vm:entry-point')
Future<void> _orderedDisconnect(VpnDisconnectSource source) async {
  _sources.add(source);
  _steps.add('handler');
}

@pragma('vm:entry-point')
Future<void> _orderedStop(VpnDisconnectSource source) async {
  _sources.add(source);
  _steps.add('handler');
  VpnStatusChannel.instance.emit(VpnStatus.disconnecting);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Object?> storedHandles;

  setUp(() {
    storedHandles = [];
    _handlerRan = false;
    _initDone = false;
    _sawInitBeforeHandler = false;
    _disconnects = 0;
    _engineStops = 0;
    _steps = [];
    _sources = [];
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    GlitchVpnCore.debugResetStopClock();
    GlitchVpnCore.debugPersistDisconnectHandler = true;
    GlitchVpnCore.debugDisconnectHandlerLimit = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugEngineStop = null;
    GlitchVpnCore.debugBackgroundDisconnectInitialize = () async {
      _initDone = true;
    };
    GlitchVpnCore.debugBackgroundDisconnect = () async {
      _disconnects++;
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'registerDisconnectPressedHandler') {
            storedHandles.add((call.arguments as Map)['handle']);
          }
          if (call.method == 'disconnectPressedHandler') {
            return storedHandles.isEmpty ? null : storedHandles.last;
          }
          if (call.method == 'headlessDisconnectDone') _steps.add('done');
          return null;
        });
  });

  tearDown(() async {
    GlitchVpnCore.debugPersistDisconnectHandler = false;
    GlitchVpnCore.debugDisconnectHandlerLimit = null;
    GlitchVpnCore.debugBackgroundDisconnectInitialize = null;
    GlitchVpnCore.debugBackgroundDisconnect = null;
    GlitchVpnCore.debugActiveEngine = null;
    GlitchVpnCore.debugEngineStop = null;
    GlitchVpnCore.debugResetStopClock();
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    await GlitchVpnCore.registerDisconnectPressedHandler(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  int handleOf(Function handler) =>
      PluginUtilities.getCallbackHandle(handler)!.toRawHandle();

  void sessionUp() {
    VpnStatusChannel.instance.emit(VpnStatus.connected);
  }

  test("a top-level handler's handle is stored", () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    expect(storedHandles, [handleOf(_recordingDisconnect)]);
  });

  test('the background entry point calls the stored handler', () async {
    sessionUp();
    storedHandles.add(handleOf(_recordingDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isTrue);
    expect(_sawInitBeforeHandler, isTrue);
    expect(_disconnects, 0);
    expect(_sources, [VpnDisconnectSource.notification]);
  });

  test('no stored handle falls back to disconnect', () async {
    sessionUp();

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isFalse);
    expect(_disconnects, 1);
  });

  test('a throwing handler falls back to disconnect', () async {
    sessionUp();
    storedHandles.add(handleOf(_throwingDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_disconnects, 1);
  });

  test('a failed handle lookup falls back to disconnect', () async {
    sessionUp();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'disconnectPressedHandler') {
            throw PlatformException(code: 'x');
          }
          return null;
        });

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isFalse);
    expect(_disconnects, 1);
  });

  test('a hanging handler times out into the fallback', () async {
    sessionUp();
    GlitchVpnCore.debugDisconnectHandlerLimit = const Duration(
      milliseconds: 30,
    );
    storedHandles.add(handleOf(_hangingDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isTrue);
    expect(_disconnects, 1);
  });

  test('a handler that returns without disconnecting falls back', () async {
    sessionUp();
    storedHandles.add(handleOf(_idleDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isTrue);
    expect(_disconnects, 1);
  });

  test('a handler that throws after disconnect sends one engineStop', () async {
    sessionUp();
    GlitchVpnCore.debugBackgroundDisconnect = null;
    GlitchVpnCore.debugActiveEngine = () => 'xray';
    GlitchVpnCore.debugEngineStop = (_) {
      _engineStops++;
      return 0;
    };
    storedHandles.add(handleOf(_disconnectThenThrow));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_engineStops, 1);
    expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnecting);
  });

  test('a stale handle falls back to disconnect', () async {
    sessionUp();
    storedHandles.add(0x7fffffff);

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isFalse);
    expect(_disconnects, 1);
  });

  test('a handle of the wrong signature falls back to disconnect', () async {
    sessionUp();
    storedHandles.add(handleOf(_wrongSignature));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isFalse);
    expect(_disconnects, 1);
  });

  test('the system-start isolate resolves the stored handle', () async {
    sessionUp();
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);
    GlitchVpnCore.debugForgetLocalDisconnectHandler();

    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('onDisconnectPressed', 'notification'),
    );

    expect(_handlerRan, isTrue);
    expect(_initDone, isFalse);
    expect(_disconnects, 0);
    expect(_sources, [VpnDisconnectSource.notification]);
  });

  test('the ui isolate is told about a takeover', () async {
    sessionUp();
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('onDisconnectPressed', 'takenOver'),
    );

    expect(_sources, [VpnDisconnectSource.takenOver]);
    expect(_disconnects, 0);
  });

  test('the ui isolate is told about a revoke with no VPN network', () async {
    sessionUp();
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('onDisconnectPressed', 'revoked'),
    );

    expect(_sources, [VpnDisconnectSource.revoked]);
    expect(_disconnects, 0);
  });

  test('an unknown source is the notification Disconnect', () async {
    sessionUp();
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('onDisconnectPressed', 'other'),
    );

    expect(_sources, [VpnDisconnectSource.notification]);
  });

  test('the headless entry passes a takeover to the stored handler', () async {
    sessionUp();
    storedHandles.add(handleOf(_recordingDisconnect));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          if (call.method == 'disconnectPressedHandler') {
            return storedHandles.isEmpty ? null : storedHandles.last;
          }
          if (call.method == 'disconnectPressedSource') return 'takenOver';
          return null;
        });

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_sources, [VpnDisconnectSource.takenOver]);
    expect(_disconnects, 0);
  });

  test(
    'the headless entry passes a revoke with no VPN network to the stored handler',
    () async {
      sessionUp();
      storedHandles.add(handleOf(_recordingDisconnect));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            if (call.method == 'disconnectPressedHandler') {
              return storedHandles.isEmpty ? null : storedHandles.last;
            }
            if (call.method == 'disconnectPressedSource') return 'revoked';
            return null;
          });

      await GlitchVpnCore.debugRunBackgroundDisconnect();

      expect(_sources, [VpnDisconnectSource.revoked]);
      expect(_disconnects, 0);
    },
  );

  test(
    'a failed source read still runs the handler as the notification Disconnect',
    () async {
      sessionUp();
      storedHandles.add(handleOf(_recordingDisconnect));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            if (call.method == 'disconnectPressedHandler') {
              return storedHandles.isEmpty ? null : storedHandles.last;
            }
            if (call.method == 'disconnectPressedSource') {
              throw PlatformException(code: 'x');
            }
            return null;
          });

      await GlitchVpnCore.debugRunBackgroundDisconnect();

      expect(_handlerRan, isTrue);
      expect(_sources, [VpnDisconnectSource.notification]);
      expect(_disconnects, 0);
    },
  );

  group('an isolate started to disconnect a session', () {
    late List<MethodCall> calls;
    late List<int> namedStops;
    late int stopResult;
    late String engine;
    late CoreStatusPort port;
    Object? source;
    late Function? stored;
    late bool held;

    setUp(() {
      calls = [];
      stored = _disconnectThenThrow;
      held = true;
      namedStops = [];
      stopResult = 0;
      source = 'notification';
      engine = 'xray';
      port = CoreStatusPort((_) async {});
      GlitchVpnCore.debugAndroid = true;
      GlitchVpnCore.debugWindowsInitialization = (
        isDebug: true,
        setUseServiceIPC: (_) {},
        initialize: () async {},
      );
      GlitchVpnCore.debugStatusPort = port;
      GlitchVpnCore.debugBackgroundDisconnectInitialize = null;
      GlitchVpnCore.debugBackgroundDisconnect = null;
      GlitchVpnCore.debugActiveEngine = () => engine;
      GlitchVpnCore.debugEngineStop = (_) => fail('stopped without a name');
      GlitchVpnCore.debugEngineStopSession = (session) {
        namedStops.add(session);
        return stopResult;
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            calls.add(call);
            if (call.method == 'stopTunnel') held = false;
            return switch (call.method) {
              'disconnectPressedHandler' =>
                stored == null ? null : handleOf(stored!),
              'holdsSession' => held,
              'disconnectPressedSource' => source,
              'cancelSystemStart' => true,
              _ => null,
            };
          });
    });

    tearDown(() {
      port.close();
      GlitchVpnCore.debugStatusPort = null;
      GlitchVpnCore.debugWindowsInitialization = null;
      GlitchVpnCore.debugEngineStopSession = null;
      GlitchVpnCore.debugResetInitialization();
      GlitchVpnCore.debugAndroid = false;
    });

    Object? sent(String method) =>
        calls.singleWhere((call) => call.method == method).arguments;

    test('stops the engine for that session only', () async {
      unawaited(glitchVpnCoreBackgroundDisconnect(const ['session', '5']));
      await pumpEventQueue();

      expect(sent('disconnectPressedSource'), 5);
      expect(namedStops, [5]);
      expect(sent('showNotificationPhase'), {
        'phase': 'disconnecting',
        'session': 5,
      });
      // Whoever pressed Disconnect has marked that session, not the next one.
      expect(
        calls.map((call) => call.method),
        isNot(
          anyOf(contains('cancelSystemStart'), contains('disconnectAsked')),
        ),
      );
    });

    test('names the session though no engine reads as running', () async {
      engine = '';
      stopResult = 1;
      await glitchVpnCoreBackgroundDisconnect(const ['session', '5']);

      expect(namedStops, [5]);
      expect(sent('stopTunnel'), {'session': 5});
    });

    test("waits for the core's answer to its stop", () async {
      final answer = Completer<int>();
      GlitchVpnCore.debugEngineStopSession = (_) => answer.future;
      final entry = glitchVpnCoreBackgroundDisconnect(const ['session', '5']);
      await pumpEventQueue();
      expect(calls.map((call) => call.method), isNot(contains('stopTunnel')));

      answer.complete(1);
      await entry;
      expect(sent('stopTunnel'), {'session': 5});
    });

    test(
      "is a system start's own, and stays until the handler is done",
      () async {
        sessionUp();
        GlitchVpnCore.debugForgetLocalDisconnectHandler();
        final handling = GlitchVpnCore.debugOnNativeCall(
          const MethodCall('onDisconnectPressed', {
            'source': 'notification',
            'session': 6,
          }),
        );
        await pumpEventQueue();
        expect(namedStops, [6]);
        expect(_sources, [VpnDisconnectSource.notification]);
        final methods = calls.map((call) => call.method);
        expect(methods, isNot(contains('cancelSystemStart')));
        expect(methods, isNot(contains('headlessDisconnectDone')));

        held = false;
        await GlitchVpnCore.debugOnNativeCall(const MethodCall('sessionEnded'));
        await handling;
        expect(calls.last.method, 'headlessDisconnectDone');
      },
    );

    test('lets go by name when the engine runs for another', () async {
      stopResult = 1;
      await glitchVpnCoreBackgroundDisconnect(const ['session', '5']);

      expect(namedStops, [5]);
      expect(sent('stopTunnel'), {'session': 5});
      expect(calls.last.method, 'headlessDisconnectDone');
    });

    test('lets go by name when the stop cannot be asked', () async {
      GlitchVpnCore.debugEngineStopSession = (_) => throw StateError('isolate');
      await glitchVpnCoreBackgroundDisconnect(const ['session', '5']);

      expect(sent('stopTunnel'), {'session': 5});
      expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnected);
    });

    for (final (name, handler) in [
      ('no', null),
      ('a stale', _wrongSignature),
      ('a failing', _throwingDisconnect),
    ]) {
      test(
        'ends a session with no engine at once, with $name handler',
        () async {
          engine = '';
          stopResult = 1;
          stored = handler;
          await glitchVpnCoreBackgroundDisconnect(const ['session', '5']);

          expect(namedStops, [5]);
          expect(sent('stopTunnel'), {'session': 5});
        },
      );
    }

    for (final (ended, asked, done) in [
      ({'session': 5}, 5, 'headlessDisconnectDone'),
      ({'cancelledSystemStart': 7}, null, 'cancelledSystemStartDisconnectDone'),
    ]) {
      test("in a system start's isolate does nothing once another has begun, "
          '$ended', () async {
        source = 'over';
        GlitchVpnCore.debugForgetLocalDisconnectHandler();
        await GlitchVpnCore.debugOnNativeCall(
          MethodCall('onDisconnectPressed', {
            'source': 'notification',
            ...ended,
          }),
        );

        expect(sent('disconnectPressedSource'), asked);
        expect(_sources, isEmpty);
        expect(namedStops, isEmpty);
        expect(calls.last.method, done);
      });
    }

    test('does nothing once another session has begun', () async {
      source = 'over';
      await glitchVpnCoreBackgroundDisconnect(const ['session', '5']);

      expect(_sources, isEmpty);
      expect(namedStops, isEmpty);
      expect(calls.last.method, 'headlessDisconnectDone');
    });

    test('for a cancelled start names the attempt', () async {
      await glitchVpnCoreBackgroundDisconnect(const ['systemStart', '7']);

      expect(sent('disconnectPressedSource'), isNull);
      expect(sent('cancelSystemStart'), 7);
    });
  });

  test(
    'the entry point reports done after the handler and the fallback',
    () async {
      sessionUp();
      storedHandles.add(handleOf(_orderedDisconnect));
      GlitchVpnCore.debugBackgroundDisconnect = () async {
        _steps.add('fallback');
      };

      await glitchVpnCoreBackgroundDisconnect(const []);

      expect(_steps, ['handler', 'fallback', 'done']);
    },
  );

  test('the entry point reports done only once the stop is reported', () async {
    sessionUp();
    storedHandles.add(handleOf(_orderedStop));

    final entry = glitchVpnCoreBackgroundDisconnect(const []);
    for (var turn = 0; turn < 50 && !_steps.contains('handler'); turn++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(_steps, ['handler']);

    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    await entry;

    expect(_steps, ['handler', 'done']);
    expect(_disconnects, 0);
  });

  test(
    'a stop pending longer than the stop report limit is finalized without a second engineStop',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      GlitchVpnCore.debugNow = () => now;
      GlitchVpnCore.debugActiveEngine = () => 'xray';
      GlitchVpnCore.debugEngineStop = (_) {
        _engineStops++;
        return 0;
      };
      final tunnels = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            if (call.method == 'stopTunnel') tunnels.add(call.method);
            return null;
          });

      VpnStatusChannel.instance.emit(VpnStatus.connected);
      await GlitchVpnCore.instance.disconnect();
      expect(_engineStops, 1);
      expect(tunnels, isEmpty);
      expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnecting);

      now = now.add(GlitchVpnCore.stopReportLimit);
      await GlitchVpnCore.instance.disconnect();
      expect(_engineStops, 1);
      expect(tunnels, isEmpty);
      expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnecting);

      now = now.add(const Duration(milliseconds: 1));
      await GlitchVpnCore.instance.disconnect();
      expect(_engineStops, 1);
      expect(tunnels, ['stopTunnel']);
      expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnected);
    },
  );

  test('passing null clears the stored handle', () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);
    await GlitchVpnCore.registerDisconnectPressedHandler(null);

    expect(storedHandles, [handleOf(_recordingDisconnect), null]);
  });

  test('a closure clears the stored handle', () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    Future<void> closure(VpnDisconnectSource source) async {}
    await GlitchVpnCore.registerDisconnectPressedHandler(closure);

    expect(storedHandles, [handleOf(_recordingDisconnect), null]);
  });

  test('off Android the handle stays unstored', () async {
    expect(Platform.isAndroid, isFalse);
    GlitchVpnCore.debugPersistDisconnectHandler = false;

    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    expect(storedHandles, isEmpty);
  });
}
