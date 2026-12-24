import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:developer' as developer;
import 'package:ffi/ffi.dart' as pkg;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'src/bindings_generated.dart';
import 'src/core_status_port.dart';

enum GlitchVpnCoreFfiEventCode {
  engineConnecting(500),
  engineConnected(501),
  engineError(502),
  engineDisconnecting(503),
  engineDisconnected(504),
  engineAlreadyRunning(505),
  engineConflictOtherCore(506),
  engineStopRejectedNotRunning(507),
  serviceReattached(508),
  serviceGone(509),
  sessionSwap(510),
  sessionSnapshot(511),
  statsEvent(300),
  ownTrafficEvent(304),
  statsError(301),
  serverEvent(302),
  ipEvent(303),
  pingResultEvent(305),
  logEvent(400),
  logError(401),
  connEvent(402),
  hotspotSharingEvent(600),
  trafficBlockEvent(601);

  const GlitchVpnCoreFfiEventCode(this.code);
  final int code;

  static GlitchVpnCoreFfiEventCode fromCode(int code) {
    switch (code) {
      case 500:
        return GlitchVpnCoreFfiEventCode.engineConnecting;
      case 501:
        return GlitchVpnCoreFfiEventCode.engineConnected;
      case 502:
        return GlitchVpnCoreFfiEventCode.engineError;
      case 503:
        return GlitchVpnCoreFfiEventCode.engineDisconnecting;
      case 504:
        return GlitchVpnCoreFfiEventCode.engineDisconnected;
      case 505:
        return GlitchVpnCoreFfiEventCode.engineAlreadyRunning;
      case 506:
        return GlitchVpnCoreFfiEventCode.engineConflictOtherCore;
      case 507:
        return GlitchVpnCoreFfiEventCode.engineStopRejectedNotRunning;
      case 508:
        return GlitchVpnCoreFfiEventCode.serviceReattached;
      case 509:
        return GlitchVpnCoreFfiEventCode.serviceGone;
      case 510:
        return GlitchVpnCoreFfiEventCode.sessionSwap;
      case 511:
        return GlitchVpnCoreFfiEventCode.sessionSnapshot;
      case 300:
        return GlitchVpnCoreFfiEventCode.statsEvent;
      case 301:
        return GlitchVpnCoreFfiEventCode.statsError;
      case 302:
        return GlitchVpnCoreFfiEventCode.serverEvent;
      case 303:
        return GlitchVpnCoreFfiEventCode.ipEvent;
      case 304:
        return GlitchVpnCoreFfiEventCode.ownTrafficEvent;
      case 305:
        return GlitchVpnCoreFfiEventCode.pingResultEvent;
      case 400:
        return GlitchVpnCoreFfiEventCode.logEvent;
      case 401:
        return GlitchVpnCoreFfiEventCode.logError;
      case 402:
        return GlitchVpnCoreFfiEventCode.connEvent;
      case 600:
        return GlitchVpnCoreFfiEventCode.hotspotSharingEvent;
      case 601:
        return GlitchVpnCoreFfiEventCode.trafficBlockEvent;
      default:
        return GlitchVpnCoreFfiEventCode.logError;
    }
  }
}

/// What a caller sets on the core and a restarted Windows service has lost.
enum CoreSetting { logsVerbosity, connectionInspector, memoryLimit }

class GlitchVpnCoreFfi {
  /// `EngineStart` did not reach the Windows service, or its answer did not
  /// arrive; `EngineIsRunning` answers it when the service said nothing.
  static const serviceUnavailable = 2;

  /// A start with `swap` that the standing tunnel cannot carry. Nothing was
  /// touched; the caller stops the session and starts the next.
  static const sessionChangeReplace = 3;

  static Future<void> preloadInBackground() => Isolate.run(_backgroundOpen);

  @pragma('vm:entry-point')
  static void _backgroundOpen() {
    if (Platform.isWindows) {
      ffi.DynamicLibrary.open('libglitchcore.dll');
    } else if (Platform.isAndroid || Platform.isLinux) {
      ffi.DynamicLibrary.open('libglitchcore.so');
    } else if (Platform.isMacOS) {
      ffi.DynamicLibrary.open('libglitchcore.dylib');
    }
  }

  GlitchVpnCoreFfi._() {
    final lib = _openLib();
    final initDartApi = lib
        .lookupFunction<
          ffi.Int32 Function(ffi.Pointer<ffi.Void>),
          int Function(ffi.Pointer<ffi.Void>)
        >('InitDartApiDL');
    final initRes = initDartApi(ffi.NativeApi.initializeApiDLData);
    if (initRes != 0) {
      throw Exception('InitDartApiDL failed: $initRes');
    }
    _lib = lib;
    _bindings = GlitchCoreBindings(lib);
    final registerStatusPort = _lib
        .lookupFunction<ffi.Void Function(ffi.Int64), void Function(int)>(
          'RegisterStatusPort',
        );
    statusPort = CoreStatusPort(
      (port) => Platform.isAndroid
          // Several isolates share the core there, and it has one status port:
          // the plugin's native side gives it the port of the one to hear it.
          ? const MethodChannel(
              'glitch_vpn_core',
            ).invokeMethod<void>('offerCorePort', port.nativePort)
          : registerStatusPort(port.nativePort),
    );
  }

  static final GlitchVpnCoreFfi instance = GlitchVpnCoreFfi._();

  late final GlitchCoreBindings _bindings;
  late final ffi.DynamicLibrary _lib;
  late final CoreStatusPort statusPort;

  static ffi.DynamicLibrary _openLib() {
    if (Platform.isWindows) return ffi.DynamicLibrary.open('libglitchcore.dll');
    if (Platform.isAndroid || Platform.isLinux) {
      return ffi.DynamicLibrary.open('libglitchcore.so');
    }
    if (Platform.isMacOS) return ffi.DynamicLibrary.open('libglitchcore.dylib');
    throw UnsupportedError('unsupported');
  }

  Future<void> initialize() async {
    final initCtl = _lib.lookupFunction<ffi.Void Function(), void Function()>(
      'InitializeController',
    );
    initCtl();
  }

  /// Has the core replay the live session to the port [registerStatus] opened.
  /// On Android, where another isolate can be the one that hears the core, it
  /// then stays that one.
  void reclaimStatus() => statusPort.offerAgain();

  void registerStatus(void Function(int, String) cb) => statusPort.open(cb);

  String _consumeCString(ffi.Pointer<ffi.Char> ptr, String fallback) {
    if (ptr == ffi.nullptr) return fallback;
    try {
      return ptr.cast<pkg.Utf8>().toDartString();
    } finally {
      _bindings.FreeStatusMessage(ptr);
    }
  }

  String getCoreVersionsJson() =>
      _consumeCString(_bindings.GetCoreVersions(), '{}');

  String coreCapabilitiesJson() =>
      _consumeCString(_bindings.CoreCapabilities(), '{"engines":[]}');

  // A start can wait on another engine's start or stop in the core, and the
  // UI isolate runs on Android's main thread - keep it off there.
  Future<int> engineStart(
    String engineId, {
    required String config,
    required int tunFd,
    required String dns,
    required int logLevel,
    Map<String, String> opts = const {},
    Map<String, dynamic>? dnsConfig,
  }) async {
    final request = jsonEncode({
      'config': config,
      'tunFd': tunFd,
      'dns': dns,
      'logLevel': logLevel,
      if (opts.isNotEmpty) 'opts': opts,
      'dnsConfig': ?dnsConfig,
    });
    developer.log('EngineStart($engineId)');
    final res = await Isolate.run(() => _engineStartSync(engineId, request));
    developer.log('EngineStart($engineId) = $res');
    return res;
  }

  @pragma('vm:entry-point')
  static int _engineStartSync(String engineId, String requestJson) {
    final enginePtr = engineId.toNativeUtf8();
    final requestPtr = requestJson.toNativeUtf8();
    try {
      return GlitchCoreBindings(
        _openLib(),
      ).EngineStart(enginePtr.cast(), requestPtr.cast());
    } finally {
      pkg.malloc.free(enginePtr);
      pkg.malloc.free(requestPtr);
    }
  }

  int engineStop(String engineId) {
    final enginePtr = engineId.toNativeUtf8();
    try {
      return _bindings.EngineStop(enginePtr.cast());
    } finally {
      pkg.malloc.free(enginePtr);
    }
  }

  /// Stops whatever engine starts or runs for the session a start named in
  /// `platformSession`; 0 too while its stop is under way. Refused, with no
  /// event, once the core has accepted a start with another name.
  ///
  /// Off the calling thread: the core waits for its stats loop first.
  Future<int> engineStopSession(int platformSession) =>
      Isolate.run(() => _engineStopSessionSync(platformSession));

  @pragma('vm:entry-point')
  static int _engineStopSessionSync(int platformSession) =>
      GlitchCoreBindings(_openLib()).EngineStopSession(platformSession);

  bool engineIsRunning(String engineId) {
    final enginePtr = engineId.toNativeUtf8();
    try {
      return _bindings.EngineIsRunning(enginePtr.cast()) == 0;
    } catch (_) {
      return false;
    } finally {
      pkg.malloc.free(enginePtr);
    }
  }

  /// The one of [engineIds] that runs, empty when none does, and null when the
  /// Windows service did not answer, which [activeEngine] reads as none.
  static Future<String?> askRunningEngine(List<String> engineIds) =>
      Isolate.run(() => _askRunningEngineSync(engineIds));

  @pragma('vm:entry-point')
  static String? _askRunningEngineSync(List<String> engineIds) {
    final bindings = GlitchCoreBindings(_openLib());
    var answered = true;
    for (final engineId in engineIds) {
      final enginePtr = engineId.toNativeUtf8();
      try {
        final result = bindings.EngineIsRunning(enginePtr.cast());
        if (result == 0) return engineId;
        if (result == serviceUnavailable) answered = false;
      } finally {
        pkg.malloc.free(enginePtr);
      }
    }
    return answered ? '' : null;
  }

  String activeEngine() {
    try {
      return _consumeCString(_bindings.ActiveEngine(), '');
    } catch (_) {
      return '';
    }
  }

  // Blocks up to the per-link timeout - keep off the UI isolate.
  static Future<String> measurePings(String requestJson) =>
      Isolate.run(() => _callJsonExportSync('MeasurePings', requestJson, ''));

  // In this process on every platform, Windows included: a link check is not
  // a service command. Keep both engines' builds off the UI isolate.
  static Future<String> checkLinks(String requestJson) =>
      Isolate.run(() => _callJsonExportSync('CheckLinks', requestJson, '{}'));

  // Blocks while the link's engine instance starts - keep off the UI isolate.
  static Future<String> openLinkRelay(String requestJson) => Isolate.run(
    () => _callJsonExportSync('OpenLinkRelay', requestJson, '{}'),
  );

  // Asks Windows for the state of the service - keep off the UI isolate.
  static Future<String> openFetchPass(String requestJson) => Isolate.run(
    () => _callJsonExportSync('OpenFetchPass', requestJson, '{}'),
  );

  // Returns once the relay's connections have ended - keep off the UI isolate.
  static Future<void> closeLinkRelay(String id) =>
      Isolate.run(() => _closeLinkRelaySync(id));

  @pragma('vm:entry-point')
  static void _closeLinkRelaySync(String id) {
    final idPtr = id.toNativeUtf8();
    try {
      GlitchCoreBindings(_openLib()).CloseLinkRelay(idPtr.cast());
    } finally {
      pkg.malloc.free(idPtr);
    }
  }

  /// The capabilities JSON without the session path of [coreCapabilitiesJson]:
  /// no instance is built and no status port is registered, so it is safe from
  /// an isolate that is not the one holding the connection.
  static String readCapabilitiesJson() {
    final bindings = GlitchCoreBindings(_openLib());
    final ptr = bindings.CoreCapabilities();
    if (ptr == ffi.nullptr) return '{"engines":[]}';
    try {
      return ptr.cast<pkg.Utf8>().toDartString();
    } finally {
      bindings.FreeStatusMessage(ptr);
    }
  }

  // [symbol] is one of the core's string-in, string-out exports; [emptyAnswer]
  // stands for a null return.
  @pragma('vm:entry-point')
  static String _callJsonExportSync(
    String symbol,
    String requestJson,
    String emptyAnswer,
  ) {
    final lib = _openLib();
    final callExport = lib
        .lookupFunction<
          ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>),
          ffi.Pointer<ffi.Char> Function(ffi.Pointer<ffi.Char>)
        >(symbol);
    final free = lib
        .lookupFunction<
          ffi.Void Function(ffi.Pointer<ffi.Char>),
          void Function(ffi.Pointer<ffi.Char>)
        >('FreeStatusMessage');
    final reqPtr = requestJson.toNativeUtf8();
    ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
    try {
      resPtr = callExport(reqPtr.cast());
      if (resPtr == ffi.nullptr) return emptyAnswer;
      return resPtr.cast<pkg.Utf8>().toDartString();
    } finally {
      pkg.malloc.free(reqPtr);
      if (resPtr != ffi.nullptr) free(resPtr.cast());
    }
  }

  // The repair can restart a service and wait for it for minutes - keep off
  // the UI isolate. In service mode the core carries the call over the
  // service's pipe itself, as it does for every export.
  static Future<int> prepareHotspot() => Isolate.run(_prepareHotspotSync);

  @pragma('vm:entry-point')
  static int _prepareHotspotSync() =>
      GlitchCoreBindings(_openLib()).PrepareHotspot();

  // Stores the state and returns; in service mode a pipe round trip.
  static Future<int> setHotspotSharing(String requestJson) =>
      Isolate.run(() => _setHotspotSharingSync(requestJson));

  @pragma('vm:entry-point')
  static int _setHotspotSharingSync(String requestJson) {
    final requestPtr = requestJson.toNativeUtf8();
    try {
      return GlitchCoreBindings(
        _openLib(),
      ).SetHotspotSharing(requestPtr.cast());
    } finally {
      pkg.malloc.free(requestPtr);
    }
  }

  // The service applies the block and returns; a pipe round trip there.
  static Future<int> setTrafficBlock(String requestJson) =>
      Isolate.run(() => _setTrafficBlockSync(requestJson));

  @pragma('vm:entry-point')
  static int _setTrafficBlockSync(String requestJson) {
    final requestPtr = requestJson.toNativeUtf8();
    try {
      return GlitchCoreBindings(_openLib()).SetTrafficBlock(requestPtr.cast());
    } finally {
      pkg.malloc.free(requestPtr);
    }
  }

  int listenStats(int intervalMs) {
    try {
      return _bindings.ListenStats(intervalMs);
    } catch (_) {
      return -1;
    }
  }

  /// Stands in for the core's environment, which every isolate shares.
  @visibleForTesting
  static void Function(String key, String value)? debugSetEnvVar;

  static void setEnvVar(String key, String value) {
    if (debugSetEnvVar case final write?) return write(key, value);
    final bindings = GlitchCoreBindings(_openLib());
    final keyPtr = key.toNativeUtf8();
    final valuePtr = value.toNativeUtf8();
    bindings.SetEnvVar(keyPtr.cast(), valuePtr.cast());
    pkg.malloc.free(keyPtr);
    pkg.malloc.free(valuePtr);
  }

  void setTun2SocksConfig({required int mtu, required int udpTimeoutSeconds}) {
    _bindings.SetTun2SocksConfig(mtu, udpTimeoutSeconds);
  }

  static void applySetting(CoreSetting setting, int value) {
    try {
      final bindings = GlitchCoreBindings(_openLib());
      switch (setting) {
        case CoreSetting.logsVerbosity:
          bindings.SetStatusVerbosity(value);
        case CoreSetting.connectionInspector:
          bindings.SetConnInspector(value);
        case CoreSetting.memoryLimit:
          bindings.SetMemoryLimit(value);
      }
    } catch (_) {}
  }

  static Future<void> applySettingInBackground(
    CoreSetting setting,
    int value,
  ) => Isolate.run(() => applySetting(setting, value));

  // Call before [initialize].
  void setUseServiceIPC(bool enabled) {
    try {
      _bindings.SetUseServiceIPC(enabled ? 1 : 0);
    } catch (_) {}
  }

  int stopStats() {
    try {
      return _bindings.StopStats();
    } catch (_) {
      return -1;
    }
  }

  void dispose() => statusPort.close();
}
