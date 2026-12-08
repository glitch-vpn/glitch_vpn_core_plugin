import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

const _channel = MethodChannel('glitch_vpn_core');

var _handlerRan = false;
var _initDone = false;
var _sawInitBeforeHandler = false;
var _disconnects = 0;

@pragma('vm:entry-point')
Future<void> _recordingDisconnect() async {
  _sawInitBeforeHandler = _initDone;
  _handlerRan = true;
}

@pragma('vm:entry-point')
Future<void> _throwingDisconnect() async {
  throw StateError('handler failed');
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
    GlitchVpnCore.debugPersistDisconnectHandler = true;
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
          return null;
        });
  });

  tearDown(() async {
    GlitchVpnCore.debugPersistDisconnectHandler = false;
    GlitchVpnCore.debugBackgroundDisconnectInitialize = null;
    GlitchVpnCore.debugBackgroundDisconnect = null;
    await GlitchVpnCore.registerDisconnectPressedHandler(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  int handleOf(Future<void> Function() handler) =>
      PluginUtilities.getCallbackHandle(handler)!.toRawHandle();

  test("a top-level handler's handle is stored", () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    expect(storedHandles, [handleOf(_recordingDisconnect)]);
  });

  test('the background entry point calls the stored handler', () async {
    storedHandles.add(handleOf(_recordingDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isTrue);
    expect(_sawInitBeforeHandler, isTrue);
    expect(_disconnects, 0);
  });

  test('no stored handle falls back to disconnect', () async {
    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_handlerRan, isFalse);
    expect(_disconnects, 1);
  });

  test('a throwing handler falls back to disconnect', () async {
    storedHandles.add(handleOf(_throwingDisconnect));

    await GlitchVpnCore.debugRunBackgroundDisconnect();

    expect(_disconnects, 1);
  });

  test('a failed handle lookup falls back to disconnect', () async {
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

  test('passing null clears the stored handle', () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);
    await GlitchVpnCore.registerDisconnectPressedHandler(null);

    expect(storedHandles, [handleOf(_recordingDisconnect), null]);
  });

  test('a closure clears the stored handle', () async {
    await GlitchVpnCore.registerDisconnectPressedHandler(_recordingDisconnect);

    Future<void> closure() async {}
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
