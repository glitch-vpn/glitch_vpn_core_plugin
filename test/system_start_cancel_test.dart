import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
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

Object? _connectOutcome;
bool? _stands;
final _disconnectSources = <VpnDisconnectSource>[];

@pragma('vm:entry-point')
Future<void> _connectingHandler(VpnSystemStart start) async {
  try {
    await GlitchVpnCore.instance.connect(
      engine: VpnEngine.xray,
      config: 'x',
      notification: _texts,
    );
    _connectOutcome = 'connected';
  } on PlatformException catch (e) {
    _connectOutcome = e.code;
    rethrow;
  }
}

@pragma('vm:entry-point')
Future<void> _askingHandler(VpnSystemStart start) async {
  _stands = await GlitchVpnCore.systemStartStands();
}

@pragma('vm:entry-point')
Future<void> _disconnectingHandler(VpnSystemStart start) async {
  await GlitchVpnCore.instance.disconnect();
}

@pragma('vm:entry-point')
Future<void> _recordingDisconnect(VpnDisconnectSource source) async {
  _disconnectSources.add(source);
  await GlitchVpnCore.instance.disconnect();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;
  late Map<Object?, Object?>? systemStart;
  late bool attemptIsCurrent;
  late bool cancelsPending;
  late PlatformException? checkFailure;
  late int disconnects;

  setUp(() {
    calls = [];
    systemStart = null;
    attemptIsCurrent = true;
    cancelsPending = false;
    checkFailure = null;
    disconnects = 0;
    _connectOutcome = null;
    _stands = null;
    _disconnectSources.clear();
    GlitchVpnCore.debugSystemStartInitialize = () async {};
    GlitchVpnCore.debugBackgroundDisconnectInitialize = () async {};
    GlitchVpnCore.debugSystemStartEngineRunning = () => false;
    GlitchVpnCore.debugPersistDisconnectHandler = true;
    GlitchVpnCore.debugBackgroundDisconnect = () async => disconnects++;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'systemStart':
              return systemStart;
            case 'checkSystemStart':
              if (checkFailure != null) throw checkFailure!;
              if (!attemptIsCurrent) {
                throw PlatformException(code: 'SYSTEM_START_CANCELLED');
              }
              return null;
            case 'cancelSystemStart':
              return cancelsPending || !attemptIsCurrent;
            case 'disconnectPressedHandler':
              return PluginUtilities.getCallbackHandle(
                _recordingDisconnect,
              )!.toRawHandle();
          }
          return null;
        });
  });

  tearDown(() async {
    GlitchVpnCore.debugSystemStartInitialize = null;
    GlitchVpnCore.debugSystemStartEngineRunning = null;
    GlitchVpnCore.debugPersistDisconnectHandler = false;
    GlitchVpnCore.debugBackgroundDisconnect = null;
    GlitchVpnCore.debugBackgroundDisconnectInitialize = null;
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  int handleOf(Function handler) =>
      PluginUtilities.getCallbackHandle(handler)!.toRawHandle();

  List<String> names() => [for (final call in calls) call.method];

  test('the start asks the platform about its own attempt', () async {
    systemStart = {'handle': handleOf(_disconnectingHandler), 'reason': 'boot'};

    await GlitchVpnCore.debugRunSystemStart(7);

    expect(calls.first.method, 'systemStart');
    expect(calls.first.arguments, 7);
  });

  test('a start the platform no longer knows runs no handler', () async {
    systemStart = {'handle': handleOf(_connectingHandler), 'reason': null};

    await GlitchVpnCore.debugRunSystemStart(7);

    expect(names(), ['systemStart']);
    expect(_connectOutcome, isNull);
  });

  test(
    'a connect the handler makes after the cancel is refused as cancelled',
    () async {
      systemStart = {'handle': handleOf(_connectingHandler), 'reason': 'boot'};
      attemptIsCurrent = false;

      await GlitchVpnCore.debugRunSystemStart(7);

      expect(_connectOutcome, 'SYSTEM_START_CANCELLED');
      expect(
        names(),
        isNot(anyOf(contains('prepareTunnel'), contains('startProxySession'))),
      );
      expect(VpnStatusChannel.instance.value.status, VpnStatus.disconnected);
      expect(
        calls
            .where((call) => call.method == 'checkSystemStart')
            .single
            .arguments,
        7,
      );
    },
  );

  test('a handler is told whether its own start still stands', () async {
    systemStart = {'handle': handleOf(_askingHandler), 'reason': 'boot'};

    await GlitchVpnCore.debugRunSystemStart(7);
    expect(_stands, isTrue);
    final asked = calls.singleWhere((c) => c.method == 'checkSystemStart');
    expect(asked.arguments, 7);

    attemptIsCurrent = false;
    await GlitchVpnCore.debugRunSystemStart(7);
    expect(_stands, isFalse);
  });

  test('outside a system start nothing is asked and it stands', () async {
    attemptIsCurrent = false;

    expect(await GlitchVpnCore.systemStartStands(), isTrue);
    expect(calls, isEmpty);
  });

  test('a question that fails otherwise is no answer', () async {
    systemStart = {'handle': handleOf(_askingHandler), 'reason': 'boot'};
    checkFailure = PlatformException(code: 'OTHER');

    await GlitchVpnCore.debugRunSystemStart(7);

    expect(_stands, isNull);
  });

  test('a cancelled start is not declined afterwards', () async {
    systemStart = {'handle': handleOf(_connectingHandler), 'reason': 'boot'};
    attemptIsCurrent = false;

    await GlitchVpnCore.debugRunSystemStart(7);

    expect(names(), isNot(contains('declineSystemStart')));
  });

  test('a start that fails otherwise is still declined', () async {
    systemStart = {'handle': handleOf(_disconnectingHandler), 'reason': 'boot'};

    await GlitchVpnCore.debugRunSystemStart(7);

    expect(calls.last.method, 'declineSystemStart');
    expect(calls.last.arguments, 7);
  });

  test('a disconnect from the handler asks the platform to cancel', () async {
    systemStart = {'handle': handleOf(_disconnectingHandler), 'reason': 'boot'};
    cancelsPending = true;

    await GlitchVpnCore.debugRunSystemStart(7);

    final cancel = calls.singleWhere((c) => c.method == 'cancelSystemStart');
    expect(cancel.arguments, 7);
    expect(disconnects, 0);
  });

  test('a native run reports the end of its handler', () async {
    systemStart = {'handle': handleOf(_disconnectingHandler), 'reason': 'boot'};

    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('runSystemStart', 7),
    );
    await pumpEventQueue();

    final done = calls.singleWhere((c) => c.method == 'systemStartDone');
    expect(done.arguments, 7);
  });

  test(
    'a disconnect that cancelled a start reaches the handler and stops there',
    () async {
      await GlitchVpnCore.debugOnNativeCall(
        const MethodCall('onDisconnectPressed', {
          'source': 'notification',
          'cancelledSystemStart': 7,
        }),
      );

      expect(_disconnectSources, [VpnDisconnectSource.notification]);
      expect(disconnects, 0);
      final done = calls.singleWhere(
        (c) => c.method == 'cancelledSystemStartDisconnectDone',
      );
      expect(done.arguments, 7);
    },
  );

  test('a headless disconnect that cancelled a start runs the handler and '
      'stops nothing', () async {
    attemptIsCurrent = false;

    await GlitchVpnCore.debugRunBackgroundDisconnect(7);

    expect(_disconnectSources, [VpnDisconnectSource.notification]);
    final cancel = calls.singleWhere((c) => c.method == 'cancelSystemStart');
    expect(cancel.arguments, 7);
    expect(disconnects, 0);
  });

  test('a plain disconnect press still reaches the handler', () async {
    await GlitchVpnCore.debugOnNativeCall(
      const MethodCall('onDisconnectPressed', 'notification'),
    );

    expect(_disconnectSources, [VpnDisconnectSource.notification]);
    expect(names(), isNot(contains('cancelledSystemStartDisconnectDone')));
  });
}
