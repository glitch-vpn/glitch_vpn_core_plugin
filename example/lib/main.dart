import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
import 'package:glitch_vpn_core/vpn_conn_channel.dart';
import 'package:glitch_vpn_core/vpn_server_channel.dart';
import 'package:glitch_vpn_core/vpn_ip_channel.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';

import 'hotspot_card.dart';
import 'traffic_block_card.dart';

void main() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'libglitchcore Go modules',
    ], await rootBundle.loadString(coreGoModuleNoticesAsset));
  });
  runZonedGuarded(() => runApp(const CoreTestApp()), (error, stack) {
    debugPrint('Uncaught error: $error\n$stack');
  });
}

const _sampleVlessReality =
    'vless://00000000-0000-0000-0000-000000000000@192.0.2.10:8443?type=tcp&security=reality&encryption=none&sni=www.bing.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0123456789abcdef&flow=xtls-rprx-vision#reality-sample';

// v2rayN's share-link form: base64 of the server's JSON.
const _sampleVmessServer = {
  'v': '2',
  'ps': 'vmess-sample',
  'add': '192.0.2.30',
  'port': '443',
  'id': '00000000-0000-0000-0000-000000000000',
  'aid': '0',
  'net': 'ws',
  'host': 'example.com',
  'path': '/ws',
  'tls': 'tls',
  'sni': 'example.com',
};
final _sampleVmess =
    'vmess://${base64.encode(utf8.encode(jsonEncode(_sampleVmessServer)))}';

const _sampleTuic =
    'tuic://00000000-0000-0000-0000-000000000000:password@192.0.2.40:443?sni=example.com&alpn=h3&congestion_control=bbr#tuic-sample';

const _sampleAnyTls =
    'anytls://password@192.0.2.50:443?sni=example.com#anytls-sample';

const _sampleAwg = '''
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Jc = 4
Jmin = 40
Jmax = 70
S1 = 50
S2 = 100
H1 = 1000000001
H2 = 1000000002
H3 = 1000000003
H4 = 1000000004
Address = 10.10.0.2/32
DNS = 1.1.1.1
MTU = 1420

[Peer]
PublicKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 192.0.2.20:51820
PersistentKeepalive = 25
''';

// The app owns the notification's words; the plugin has none of its own.
const _notificationTexts = VpnNotificationTexts(
  title: 'Core Test',
  channel: 'Connection status',
  connecting: 'Connecting…',
  reconnecting: 'Reconnecting…',
  switching: 'Switching…',
  connected: 'Connected',
  disconnecting: 'Disconnecting…',
  disconnectAction: 'Disconnect',
  byteUnits: VpnByteUnits(
    bytes: 'B',
    kilobytes: 'KB',
    megabytes: 'MB',
    gigabytes: 'GB',
    terabytes: 'TB',
  ),
);

// A second language, to replace the words mid-session.
const _notificationTextsDe = VpnNotificationTexts(
  title: 'Core Test',
  channel: 'Verbindungsstatus',
  connecting: 'Verbinden…',
  reconnecting: 'Neu verbinden…',
  switching: 'Wechseln…',
  connected: 'Verbunden',
  disconnecting: 'Trennen…',
  disconnectAction: 'Trennen',
  byteUnits: VpnByteUnits(
    bytes: 'Byte',
    kilobytes: 'kB',
    megabytes: 'MB',
    gigabytes: 'GB',
    terabytes: 'TB',
  ),
);

final exampleLastSystemStart = ValueNotifier<VpnSystemStart?>(null);

// How many times the disconnect handler has run, including headless. The
// page reads it back after the app is opened again.
final exampleDisconnectRuns = ValueNotifier<int>(0);

// The source of the last disconnect-handler run, including a headless one.
// The page reads it back after the app is opened again.
final exampleLastDisconnectSource = ValueNotifier<String>('none');

const _disconnectRunsKey = 'disconnect_handler_runs';
const _disconnectSourceKey = 'disconnect_handler_source';
const _lastProxyPortKey = 'last_proxy_port';

// Reconnects the sample in direct-all, using the last session's kind and port.
@pragma('vm:entry-point')
Future<void> exampleSystemStart(VpnSystemStart start) async {
  exampleLastSystemStart.value = start;
  debugPrint('system start: ${start.name}');
  final prefs = await SharedPreferences.getInstance();
  final proxyPort = prefs.getInt(_lastProxyPortKey);
  if (start == VpnSystemStart.alwaysOn && proxyPort != null) return;
  _configureCore();
  if (!await GlitchVpnCore.systemStartStands()) {
    debugPrint('system start: cancelled');
    return;
  }
  await GlitchVpnCore.instance.connect(
    engine: VpnEngine.xray,
    config: _sampleVlessReality,
    notification: _notificationTexts,
    routing: const VpnRouting(mode: 'direct-all'),
    proxyPort: proxyPort,
  );
}

// The notification's Disconnect, and Android revoking the tunnel. The source
// is notification, revoked (the wait ended with no VPN as the default: none
// within two seconds, or one on the first look that then dropped; the user
// turned it off, or another VPN excludes this app), or takenOver (a VPN
// network is the default).
// Top-level, so the headless engine can run it when the UI isolate is gone.
@pragma('vm:entry-point')
Future<void> exampleDisconnectPressed(VpnDisconnectSource source) async {
  exampleLastDisconnectSource.value = source.name;
  final prefs = await SharedPreferences.getInstance();
  final n = (prefs.getInt(_disconnectRunsKey) ?? 0) + 1;
  await prefs.setInt(_disconnectRunsKey, n);
  await prefs.setString(_disconnectSourceKey, source.name);
  exampleDisconnectRuns.value = n;
  debugPrint('disconnect handler: $n ${source.name}');
  await GlitchVpnCore.instance.disconnect();
}

// The UI's isolate and a system start's own isolate both start from here.
void _configureCore() =>
    GlitchVpnCore.instance.configure(logLevel: 3, dnsAddress: '1.1.1.1');

class CoreTestApp extends StatelessWidget {
  const CoreTestApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Glitch Core Test',
    theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
    home: const CoreTestPage(),
  );
}

class CoreTestPage extends StatefulWidget {
  const CoreTestPage({super.key});
  @override
  State<CoreTestPage> createState() => _CoreTestPageState();
}

class _CoreTestPageState extends State<CoreTestPage> {
  final _configCtrl = TextEditingController(text: _sampleVlessReality);
  final _tunMtuCtrl = TextEditingController();
  final _directRulesCtrl = TextEditingController();
  final _proxyRulesCtrl = TextEditingController();
  final _blockRulesCtrl = TextEditingController();
  // Named targets: one `id link` / `id member member` / `id hop hop` line per
  // entry, and one `id matcher matcher` line per tier-1 route.
  final _targetServersCtrl = TextEditingController();
  final _targetGroupsCtrl = TextEditingController();
  final _targetChainsCtrl = TextEditingController();
  final _routesCtrl = TextEditingController();
  bool _routeTargetsSupported = false;
  bool _linkRelaySupported = false;
  // Extra routing tiers below tier 1 (the three fields above).
  final List<
    ({
      TextEditingController block,
      TextEditingController direct,
      TextEditingController proxy,
    })
  >
  _extraTiers = [];
  final _geoAssetsDirCtrl = TextEditingController();
  final _packageProbeCtrl = TextEditingController();
  String? _packageProbeResult;
  String? _appsListingResult;
  final _dnsServersCtrl = TextEditingController(text: '1.1.1.1');
  final _fakeIpFilterCtrl = TextEditingController();
  final _dnsHostsCtrl = TextEditingController();
  final _dnsDirectServersCtrl = TextEditingController();
  final _proxyPortCtrl = TextEditingController(text: '10808');
  final _proxyUserCtrl = TextEditingController();
  final _proxyPassCtrl = TextEditingController();
  final _probeUrlCtrl = TextEditingController();
  final _relayUrlCtrl = TextEditingController(text: 'http://api.ipify.org/');
  final _livenessCtrl = TextEditingController();
  final _muxCtrl = TextEditingController();
  final _xudpCtrl = TextEditingController();
  String _fingerprint = '';
  bool _proxyMode = false;
  bool _proxyAuth = true;
  bool _allowElevation = true;
  bool _resolveExternalIp = true;

  VpnEngine _engine = VpnEngine.xray;
  List<VpnEngine> _availableEngines = VpnEngine.values;
  String _balancerStrategy = ''; // '', leastping, random, roundrobin
  String _routingMode = ''; // '', proxy-all, direct-all
  String _domainStrategy = ''; // xray only: '', asis, ipifnonmatch, ipondemand
  bool _localNetworksDirect = false;
  bool _disableIPv6 = false;
  bool _disableUDP = false;
  bool _sniffing = true;
  VpnDnsMode _dnsMode = VpnDnsMode.fakeIp;
  int _verbosity = -1; // logs OFF by default (matches the core default)
  MemoryLimit _memoryLimit = MemoryLimit.unlimited;

  String _capabilities = '(loading…)';
  CoreVersions _versions = const CoreVersions();
  String _activeEngine = '';
  final List<String> _logs = [];
  StreamSubscription? _logSub;
  final List<VpnConnEvent> _conns = [];
  StreamSubscription? _connSub;
  StreamSubscription? _serverSub;
  StreamSubscription<VpnStatusUpdate>? _statusSub;
  bool _notificationGerman = false;

  Future<void> _probePackages() async {
    final names = _packageProbeCtrl.text
        .split(RegExp(r'[\s,]+'))
        .where((name) => name.isNotEmpty)
        .toList();
    final installed = await GlitchVpnCore.instance.appsInstalled(names);
    if (!mounted) return;
    setState(() => _packageProbeResult = 'installed: ${installed.toList()}');
  }

  Future<void> _listApps({required bool launchableOnly}) async {
    final page = await GlitchVpnCore.instance.appsListing(
      null,
      launchableOnly: launchableOnly,
    );
    if (!mounted) return;
    setState(
      () => _appsListingResult =
          'launchableOnly: $launchableOnly, ${page.total} apps, first: '
          '${page.items.take(5).map((app) => app.packageName).toList()}',
    );
  }

  VpnAlwaysOn? _alwaysOn;
  VpnSessionKind? _sessionKind;
  // What the app's native code reads from GlitchVpnService.phase.
  static const _phaseChannel = MethodChannel('example/session_phase');
  String? _sessionPhase;
  bool _startWithSystem = false;
  bool? _vpnPermissionGranted;
  String? _consentRequest;
  bool _consentRequesting = false;
  VpnBatteryState? _batteryState;
  bool _inspector = false;
  String _logFilter = '';
  bool _fileLog = false;

  String? _connectRefusal;

  StreamSubscription<PingResult>? _pingSubscription;
  bool get _pinging => _pingSubscription != null;
  List<PingResult>? _pingResults;
  String? _pingError;

  bool _checkingLinks = false;
  List<LinkCheckResult>? _linkChecks;
  String? _linkCheckError;

  LinkRelay? _relay;
  bool _relayBusy = false;
  String? _relayResult;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _ensureNotificationPermission();
    _configureCore();
    await GlitchVpnCore.initialize(
      useWindowsService: const bool.fromEnvironment(
        'USE_WINDOWS_SERVICE',
        defaultValue: true,
      ),
    );
    await GlitchVpnCore.ensureAdmin();
    await GlitchVpnCore.registerSystemStartHandler(exampleSystemStart);
    await GlitchVpnCore.registerDisconnectPressedHandler(
      exampleDisconnectPressed,
    );
    final prefs = await SharedPreferences.getInstance();
    exampleDisconnectRuns.value = prefs.getInt(_disconnectRunsKey) ?? 0;
    exampleLastDisconnectSource.value =
        prefs.getString(_disconnectSourceKey) ?? 'none';
    await GlitchVpnCore.setLogsVerbosity(_verbosity);

    _logSub = GlitchVpnCore.instance.onLogsChanged.listen((log) {
      final line =
          '${_clock(log.at)} [${log.level.name}] '
          '${log.component}: ${log.message}';
      if (!mounted) return;
      setState(() {
        _logs.insert(0, line);
        if (_logs.length > 300) _logs.removeLast();
      });
    });

    _connSub = GlitchVpnCore.instance.onConnEvent.listen((c) {
      if (!mounted) return;
      setState(() {
        _conns.insert(0, c);
        if (_conns.length > 200) _conns.removeLast();
      });
    });

    // The picked server heads the notification, as an app would show it.
    _serverSub = GlitchVpnCore.instance.onServerSelectionChanged.listen((sel) {
      final picked = sel.selected;
      if (picked == null) return;
      _updateNotification(countryLine: picked.displayName);
    });
    _statusSub = GlitchVpnCore.instance.onStatusChanged.listen((_) {
      unawaited(_refreshSessionKind());
    });

    if (Platform.isAndroid) {
      _phaseChannel.setMethodCallHandler((call) async {
        if (call.method == 'phaseChanged' && mounted) {
          setState(() => _sessionPhase = call.arguments as String?);
        }
      });
      try {
        final phase = await _phaseChannel.invokeMethod<String>('phase');
        if (mounted) setState(() => _sessionPhase = phase);
      } catch (_) {}
    }
    await _refreshSessionKind();
    await _refreshCapabilities();
  }

  Future<void> _refreshSessionKind() async {
    final kind = await GlitchVpnCore.sessionKind();
    if (mounted && kind != _sessionKind) setState(() => _sessionKind = kind);
  }

  Future<void> _updateNotification({
    VpnNotificationTexts? texts,
    String? countryLine,
  }) async {
    try {
      await GlitchVpnCore.instance.updateNotification(
        texts: texts,
        countryLine: countryLine,
      );
    } on PlatformException catch (e) {
      debugPrint('updateNotification: ${e.code}');
    }
  }

  Future<void> _toggleNotificationLanguage() async {
    setState(() => _notificationGerman = !_notificationGerman);
    await _updateNotification(
      texts: _notificationGerman ? _notificationTextsDe : _notificationTexts,
    );
  }

  Future<void> _ensureNotificationPermission() async {
    await GlitchVpnCore.requestNotificationPermission();
  }

  Future<void> _refreshSystemStartReads() async {
    final withSystem = await GlitchVpnCore.startWithSystem();
    final permission = await GlitchVpnCore.vpnPermissionGranted();
    final battery = await GlitchVpnCore.batteryState();
    if (!mounted) return;
    setState(() {
      _startWithSystem = withSystem;
      _vpnPermissionGranted = permission;
      _batteryState = battery;
    });
  }

  Future<void> _setStartWithSystem(bool on) async {
    try {
      await GlitchVpnCore.setStartWithSystem(on);
    } on PlatformException catch (e) {
      debugPrint('setStartWithSystem: ${e.code}');
    }
    if (!mounted) return;
    await _refreshSystemStartReads();
  }

  Future<void> _requestVpnConsent() async {
    if (_consentRequesting) return;
    setState(() => _consentRequesting = true);
    try {
      final answer = await GlitchVpnCore.requestVpnPermission();
      // The grant line is a separate read. Without this it stays on the
      // value from startup, so "granted" sits beside "not granted".
      bool? granted = _vpnPermissionGranted;
      try {
        granted = await GlitchVpnCore.vpnPermissionGranted();
      } on PlatformException catch (e) {
        debugPrint('vpnPermissionGranted: ${e.code}');
      }
      if (!mounted) return;
      setState(() {
        _consentRequest = answer.name;
        _vpnPermissionGranted = granted;
      });
    } finally {
      if (mounted) setState(() => _consentRequesting = false);
    }
  }

  String _permissionLine(bool? granted) {
    switch (granted) {
      case true:
        return 'VPN consent: granted';
      case false:
        return 'VPN consent: not granted';
      case null:
        return "VPN consent: can't be checked";
    }
  }

  Future<void> _refreshCapabilities() async {
    await _refreshSystemStartReads();
    try {
      final caps = await GlitchVpnCore.getCapabilitiesJson();
      final active = GlitchVpnCore.activeEngine();
      final engines = await GlitchVpnCore.availableEngines();
      final versions = await GlitchVpnCore.getCoreVersions();
      final alwaysOn = await GlitchVpnCore.alwaysOn();
      final routeTargets = await GlitchVpnCore.routeTargetsSupported();
      final linkRelay = await GlitchVpnCore.linkRelaySupported();
      if (!mounted) return;
      setState(() {
        _routeTargetsSupported = routeTargets;
        _linkRelaySupported = linkRelay;
        _alwaysOn = alwaysOn;
        _capabilities = caps;
        _versions = versions;
        _activeEngine = active;
        _availableEngines = engines;
        // If the current pick isn't in this build (composition-dependent),
        // snap to the first available engine.
        if (engines.isNotEmpty && !engines.contains(_engine)) {
          _engine = engines.first;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _capabilities = 'error: $e');
    }
  }

  List<String> _csv(String s) =>
      s.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  // Rule fields take one matcher per line: a regexp may hold a comma.
  List<String> _lines(String s) =>
      s.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  // `id rest rest` per line → (id, [rest…]); a line with no rest is skipped.
  List<(String, List<String>)> _idLines(String s) => [
    for (final line in _lines(s))
      if (line.split(RegExp(r'\s+')).length > 1)
        (
          line.split(RegExp(r'\s+')).first,
          line.split(RegExp(r'\s+')).skip(1).toList(),
        ),
  ];

  VpnRouteTargets _routeTargets() => VpnRouteTargets(
    servers: [
      for (final (id, rest) in _idLines(_targetServersCtrl.text))
        VpnRouteServer(id: id, link: rest.join(' ')),
    ],
    groups: [
      for (final (id, rest) in _idLines(_targetGroupsCtrl.text))
        VpnRouteGroup(id: id, servers: rest),
    ],
    chains: [
      for (final (id, rest) in _idLines(_targetChainsCtrl.text))
        VpnRouteChain(id: id, hops: rest),
    ],
  );

  // One `name=ip1,ip2` entry per line; `=` because keys carry `:` prefixes.
  Map<String, List<String>> _hosts(String s) {
    final out = <String, List<String>>{};
    for (final raw in s.split('\n')) {
      final line = raw.trim();
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      final vals = _csv(line.substring(eq + 1));
      if (key.isNotEmpty && vals.isNotEmpty) out[key] = vals;
    }
    return out;
  }

  Future<void> _toggle(VpnStatus status) async {
    if (status == VpnStatus.connected ||
        status == VpnStatus.connecting ||
        status == VpnStatus.error) {
      await GlitchVpnCore.instance.disconnect();
      await _refreshCapabilities();
      return;
    }
    await _connect();
  }

  Future<void> _connect({
    bool replace = false,
    VpnSessionMark? inPlaceOf,
  }) async {
    setState(() => _connectRefusal = null);
    try {
      final routing = VpnRouting(
        mode: _routingMode,
        targets: _routeTargets(),
        tiers: [
          VpnRoutingTier(
            block: _lines(_blockRulesCtrl.text),
            direct: _lines(_directRulesCtrl.text),
            routes: [
              for (final (id, match) in _idLines(_routesCtrl.text))
                VpnRoute(to: id, match: match),
            ],
            proxy: _lines(_proxyRulesCtrl.text),
          ),
          for (final t in _extraTiers)
            VpnRoutingTier(
              block: _lines(t.block.text),
              direct: _lines(t.direct.text),
              proxy: _lines(t.proxy.text),
            ),
        ],
        localNetworksDirect: _localNetworksDirect,
        disableIPv6: _disableIPv6,
        disableUDP: _disableUDP,
      );
      final dns = VpnDns(
        mode: _dnsMode,
        servers: _csv(_dnsServersCtrl.text),
        fakeIpFilter: _csv(_fakeIpFilterCtrl.text),
        hosts: _hosts(_dnsHostsCtrl.text),
        directServers: _csv(_dnsDirectServersCtrl.text),
      );
      final proxyPort = _proxyMode
          ? (int.tryParse(_proxyPortCtrl.text.trim()) ?? 10808)
          : null;
      final mtu = int.tryParse(_tunMtuCtrl.text.trim());
      GlitchVpnCore.instance.configure(
        logLevel: 3,
        dnsAddress: '1.1.1.1',
        tunMtu: mtu ?? GlitchVpnCoreConfig.defaultTunMtu,
      );
      await GlitchVpnCore.instance.connect(
        engine: _engine,
        config: _configCtrl.text.trim(),
        notification: _notificationGerman
            ? _notificationTextsDe
            : _notificationTexts,
        balancerStrategy: _balancerStrategy,
        routing: routing,
        dns: dns,
        geoAssetsDir: _geoAssetsDirCtrl.text.trim(),
        domainStrategy: _domainStrategy,
        sniffing: _sniffing,
        probeUrl: _probeUrlCtrl.text.trim(),
        livenessIntervalSec: int.tryParse(_livenessCtrl.text.trim()),
        fingerprint: _fingerprint,
        muxConcurrency: int.tryParse(_muxCtrl.text.trim()),
        xudpConcurrency: int.tryParse(_xudpCtrl.text.trim()),
        proxyPort: proxyPort,
        proxyAuth: _proxyAuth,
        allowElevation: _allowElevation,
        // Empty → plugin generates random creds (read via proxyCredentials).
        proxyUser: _proxyUserCtrl.text.trim().isEmpty
            ? null
            : _proxyUserCtrl.text.trim(),
        proxyPass: _proxyPassCtrl.text.trim().isEmpty
            ? null
            : _proxyPassCtrl.text.trim(),
        resolveExternalIp: _resolveExternalIp,
        replace: replace,
        inPlaceOf: inPlaceOf,
      );
      if (Platform.isAndroid) {
        final prefs = await SharedPreferences.getInstance();
        if (proxyPort == null) {
          await prefs.remove(_lastProxyPortKey);
        } else {
          await prefs.setInt(_lastProxyPortKey, proxyPort);
        }
        await _refreshSessionKind();
      }
      await _refreshCapabilities();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _connectRefusal = '${e.code}: ${e.message ?? ''}');
      }
    }
  }

  /// Splits the config box into measurable links: one WireGuard/AmneziaWG INI or
  /// awg:// entry, or N newline-separated links (the balancer input).
  List<String> _linksFromConfig() {
    final text = _configCtrl.text.trim();
    if (text.isEmpty) return const [];
    if (text.contains('[Interface]') || text.startsWith('awg://')) {
      return [text];
    }
    return text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  void _measurePings() {
    final links = _linksFromConfig();
    if (links.isEmpty) return;
    final probe = _probeUrlCtrl.text.trim();
    setState(() {
      _pingResults = [];
      _pingError = null;
      _pingSubscription =
          GlitchVpnCore.measurePings(
            links,
            probeUrl: probe.isEmpty ? null : probe,
          ).listen(
            (result) {
              if (mounted) setState(() => _pingResults!.add(result));
            },
            onError: (Object error) {
              if (!mounted) return;
              setState(() {
                _pingError = error is PlatformException
                    ? '${error.code}: ${error.message ?? ''}'
                    : '$error';
              });
            },
            onDone: () {
              if (mounted) setState(() => _pingSubscription = null);
            },
          );
    });
  }

  void _stopPings() {
    _pingSubscription?.cancel().ignore();
    setState(() => _pingSubscription = null);
  }

  Future<void> _checkLinks() async {
    final links = _linksFromConfig();
    if (links.isEmpty) return;
    setState(() {
      _checkingLinks = true;
      _linkChecks = null;
      _linkCheckError = null;
    });
    List<LinkCheckResult>? results;
    String? error;
    try {
      results = await GlitchVpnCore.checkLinks(
        links,
        fingerprint: _fingerprint,
      );
    } catch (e) {
      error = e is PlatformException ? '${e.code}: ${e.message ?? ''}' : '$e';
    }
    if (!mounted) return;
    setState(() {
      _checkingLinks = false;
      _linkChecks = results;
      _linkCheckError = error;
    });
  }

  Future<void> _openRelay() async {
    final links = _linksFromConfig();
    if (links.isEmpty) return;
    setState(() {
      _relayBusy = true;
      _relayResult = null;
    });
    LinkRelay? relay;
    String? result;
    try {
      relay = await GlitchVpnCore.openLinkRelay(links.first, idleSec: 120);
    } on PlatformException catch (e) {
      result = '${e.code}: ${e.message ?? ''}';
    }
    if (!mounted) {
      await relay?.close();
      return;
    }
    setState(() {
      _relayBusy = false;
      _relay = relay;
      _relayResult = result;
    });
  }

  Future<void> _fetchThroughRelay() async {
    final relay = _relay;
    final url = Uri.tryParse(_relayUrlCtrl.text.trim());
    if (relay == null || url == null || url.host.isEmpty) return;
    setState(() {
      _relayBusy = true;
      _relayResult = null;
    });
    String result;
    try {
      result = await _socksGet(relay, url);
    } catch (e) {
      result = 'error: $e';
    }
    if (!mounted) return;
    setState(() {
      _relayBusy = false;
      _relayResult = result;
    });
  }

  Future<void> _closeRelay() async {
    final relay = _relay;
    if (relay == null) return;
    setState(() => _relayBusy = true);
    await relay.close();
    if (!mounted) return;
    setState(() {
      _relayBusy = false;
      _relay = null;
      _relayResult = 'closed';
    });
  }

  /// A plain-HTTP GET through the relay, with the SOCKS5 greeting, login and
  /// CONNECT sent ahead of the answers: the replies come back in order.
  Future<String> _socksGet(LinkRelay relay, Uri url) async {
    if (url.scheme != 'http') return 'http URLs only';
    final socket = await Socket.connect(
      LinkRelay.host,
      relay.port,
      timeout: const Duration(seconds: 5),
    );
    try {
      final userBytes = utf8.encode(relay.user);
      final passwordBytes = utf8.encode(relay.password);
      final hostBytes = utf8.encode(url.host);
      final port = url.hasPort ? url.port : 80;
      socket.add([5, 1, 2]);
      socket.add([
        1,
        userBytes.length,
        ...userBytes,
        passwordBytes.length,
        ...passwordBytes,
      ]);
      socket.add([
        5,
        1,
        0,
        3,
        hostBytes.length,
        ...hostBytes,
        port >> 8,
        port & 0xff,
      ]);
      final target = url.hasQuery ? '${url.path}?${url.query}' : url.path;
      socket.write(
        'GET ${target.isEmpty ? '/' : target} HTTP/1.0\r\n'
        'Host: ${url.host}\r\n\r\n',
      );

      final received = BytesBuilder(copy: false);
      await socket.forEach(received.add).timeout(const Duration(seconds: 20));
      final reply = received.takeBytes();
      if (reply.length < 14 ||
          reply[0] != 5 ||
          reply[1] != 2 ||
          reply[3] != 0) {
        return 'the relay refused the login (${reply.length} bytes)';
      }
      if (reply[5] != 0) {
        return 'the relay could not connect (code ${reply[5]})';
      }
      final httpResponse = utf8.decode(reply.sublist(14), allowMalformed: true);
      return httpResponse.length > 600
          ? '${httpResponse.substring(0, 600)}...'
          : httpResponse;
    } finally {
      socket.destroy();
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) _phaseChannel.setMethodCallHandler(null);
    _pingSubscription?.cancel().ignore();
    unawaited(_relay?.close());
    _relayUrlCtrl.dispose();
    _logSub?.cancel();
    _connSub?.cancel();
    _serverSub?.cancel();
    _statusSub?.cancel();
    _configCtrl.dispose();
    _tunMtuCtrl.dispose();
    _directRulesCtrl.dispose();
    _proxyRulesCtrl.dispose();
    _blockRulesCtrl.dispose();
    _targetServersCtrl.dispose();
    _targetGroupsCtrl.dispose();
    _targetChainsCtrl.dispose();
    _routesCtrl.dispose();
    for (final t in _extraTiers) {
      t.block.dispose();
      t.direct.dispose();
      t.proxy.dispose();
    }
    _geoAssetsDirCtrl.dispose();
    _packageProbeCtrl.dispose();
    _dnsServersCtrl.dispose();
    _fakeIpFilterCtrl.dispose();
    _dnsHostsCtrl.dispose();
    _dnsDirectServersCtrl.dispose();
    _probeUrlCtrl.dispose();
    _livenessCtrl.dispose();
    _muxCtrl.dispose();
    _xudpCtrl.dispose();
    _proxyPortCtrl.dispose();
    _proxyUserCtrl.dispose();
    _proxyPassCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Glitch Core Test'),
        actions: [
          IconButton(
            onPressed: _refreshCapabilities,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ValueListenableBuilder<VpnStatusUpdate>(
        valueListenable: VpnStatusChannel.instance.listenable,
        builder: (context, upd, _) {
          final s = upd.status;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _capabilitiesCard(),
              const SizedBox(height: 12),
              _statusCard(upd),
              const SizedBox(height: 12),
              _configCard(),
              const SizedBox(height: 12),
              _routingCard(),
              const SizedBox(height: 12),
              _dnsCard(),
              const SizedBox(height: 12),
              _pingCard(),
              const SizedBox(height: 12),
              _linkCheckCard(),
              const SizedBox(height: 12),
              _relayCard(),
              const SizedBox(height: 12),
              if (Platform.isWindows) const HotspotCard(),
              if (Platform.isWindows) const SizedBox(height: 12),
              if (Platform.isWindows) const TrafficBlockCard(),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: (s == VpnStatus.disconnecting)
                    ? null
                    : () => _toggle(s),
                icon: Icon(
                  s == VpnStatus.connected ? Icons.stop : Icons.play_arrow,
                ),
                label: Text(_buttonText(s)),
              ),
              const SizedBox(height: 12),
              // Puts a session with the settings above in the running one's place.
              OutlinedButton.icon(
                onPressed: s == VpnStatus.connected || s == VpnStatus.connecting
                    ? () => _connect(replace: true)
                    : null,
                icon: const Icon(Icons.swap_horiz),
                label: Text('Switch (${_engine.name})'),
              ),
              const SizedBox(height: 12),
              ValueListenableBuilder(
                valueListenable: GlitchVpnCore.instance.sessionMarkListenable,
                builder: (_, mark, _) => OutlinedButton.icon(
                  onPressed: mark == null
                      ? null
                      : () => _connect(replace: true, inPlaceOf: mark),
                  icon: const Icon(Icons.published_with_changes),
                  label: Text('Switch only in place (${_engine.name})'),
                ),
              ),
              const SizedBox(height: 12),
              _inspectorCard(),
              const SizedBox(height: 12),
              _logsCard(),
            ],
          );
        },
      ),
    );
  }

  Widget _capabilitiesCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'CoreCapabilities',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              Chip(
                label: Text(
                  _activeEngine.isEmpty ? 'idle' : 'active: $_activeEngine',
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            _capabilities,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
          SelectableText(
            'core ${_versions.core ?? '-'} · '
            'xray ${_versions.xrayCore ?? '-'} · '
            'mihomo ${_versions.mihomo ?? '-'}',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ],
      ),
    ),
  );

  Widget _statusCard(VpnStatusUpdate upd) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _statusText(upd.status),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: _statusColor(upd.status),
            ),
          ),
          if (upd.switching != null)
            Text(
              'switching to ${upd.switching}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          if (upd.reason != null && upd.reason!.isNotEmpty)
            Text(
              upd.reason!,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ValueListenableBuilder<VpnSessionChange?>(
            valueListenable: VpnSessionChangeChannel.instance.listenable,
            builder: (context, change, _) {
              if (change == null) return const SizedBox.shrink();
              final step = switch (change) {
                VpnSessionChangeSwitching() => 'switching',
                VpnSessionChangeSwitched() => 'switched',
                VpnSessionChangeFailed() => 'failed',
              };
              final details = switch (change) {
                VpnSessionChangeFailed(:final reason, :final text) =>
                  ' ${reason.name}${text == null ? '' : ' $text'}',
                VpnSessionChangeSwitching() || VpnSessionChangeSwitched() => '',
              };
              return Text(
                'session change: $step ${change.from} → ${change.engine}$details',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              );
            },
          ),
          if (Platform.isAndroid) ...[
            Text('Android session: ${_sessionKind?.name ?? 'none'}'),
            Text('Session phase (native): ${_sessionPhase ?? 'unknown'}'),
            OutlinedButton(
              onPressed: () => _phaseChannel.invokeMethod('quickStart'),
              child: const Text('Quick start (native, as a tile)'),
            ),
            StreamBuilder<bool>(
              stream: GlitchVpnCore.onNetworkBlocked,
              builder: (context, snapshot) => Text(
                'App network blocked: ${snapshot.hasError ? 'unavailable' : snapshot.data ?? 'waiting'}',
              ),
            ),
          ],
          if (Platform.isAndroid)
            Text(
              _alwaysOn == null
                  ? 'always-on: unknown (no tunnel, or before Android 10)'
                  : 'always-on: ${_alwaysOn!.enabled ? 'on' : 'off'}, '
                        'lockdown: ${_alwaysOn!.lockdown ? 'on' : 'off'}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Start with the system'),
            value: _startWithSystem,
            onChanged: _setStartWithSystem,
          ),
          Text(
            _permissionLine(_vpnPermissionGranted),
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          TextButton(
            onPressed: _consentRequesting ? null : _requestVpnConsent,
            child: const Text('Request VPN consent'),
          ),
          if (_consentRequest != null)
            Text(
              'VPN consent request: $_consentRequest',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          Text(
            'Battery: ${_batteryState?.name ?? 'unknown'}',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          ValueListenableBuilder<VpnSystemStart?>(
            valueListenable: exampleLastSystemStart,
            builder: (context, start, _) => Text(
              'Last system start: ${start?.name ?? 'none'}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
          ValueListenableBuilder<int>(
            valueListenable: exampleDisconnectRuns,
            builder: (context, n, _) => Text(
              'Disconnect handler runs: $n',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
          ValueListenableBuilder<String>(
            valueListenable: exampleLastDisconnectSource,
            builder: (context, source, _) => Text(
              'Last disconnect source: $source',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
          if (Platform.isAndroid)
            TextButton(
              onPressed: _toggleNotificationLanguage,
              child: Text(
                'Notification texts: ${_notificationGerman ? 'German' : 'English'}',
              ),
            ),
          if (Platform.isAndroid)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _packageProbeCtrl,
                    decoration: const InputDecoration(
                      labelText: 'package names (installed check)',
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _probePackages,
                  child: const Text('check'),
                ),
              ],
            ),
          if (Platform.isAndroid)
            Row(
              children: [
                TextButton(
                  onPressed: () => _listApps(launchableOnly: true),
                  child: const Text('list launchable apps'),
                ),
                TextButton(
                  onPressed: () => _listApps(launchableOnly: false),
                  child: const Text('list all packages'),
                ),
              ],
            ),
          if (Platform.isAndroid && _appsListingResult != null)
            SelectableText(
              _appsListingResult!,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          if (Platform.isAndroid && _packageProbeResult != null)
            SelectableText(
              _packageProbeResult!,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          if (_connectRefusal != null)
            SelectableText(
              'connect() threw $_connectRefusal',
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: Colors.red,
              ),
            ),
          ValueListenableBuilder<VpnStats>(
            valueListenable: VpnStatsChannel.instance.listenable,
            builder: (context, st, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '↓ ${_fmt(st.downloadBytes)}   ↑ ${_fmt(st.uploadBytes)}\n'
                  'RSS ${_fmt(st.rssBytes)} (proc)   Go ${_fmt(st.goMemBytes)} (engine)',
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                if (st.linkUp != null)
                  Row(
                    children: [
                      Icon(
                        st.linkUp! ? Icons.check_circle : Icons.cancel,
                        size: 14,
                        color: st.linkUp! ? Colors.green : Colors.red,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        st.linkUp!
                            ? 'internet${st.probeMs >= 0 ? ' ${st.probeMs} ms' : ''}'
                            : 'no internet through tunnel',
                        style: TextStyle(
                          fontSize: 12,
                          color: st.linkUp! ? Colors.green : Colors.red,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          ValueListenableBuilder<VpnServerSelection?>(
            valueListenable: VpnServerChannel.instance.listenable,
            builder: (context, sel, _) {
              if (sel == null) return const SizedBox.shrink();
              final picked = sel.selected;
              final label = picked == null
                  ? 'per-connection (${sel.strategy})'
                  : '${picked.displayName}'
                        '${picked.port > 0 ? ':${picked.port}' : ''}'
                        ' (#${picked.index + 1}/${sel.total}'
                        '${sel.strategy.isNotEmpty ? ', ${sel.strategy}' : ''})';
              return Text(
                'server: $label',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              );
            },
          ),
          ValueListenableBuilder<VpnExternalIp?>(
            valueListenable: VpnIpChannel.instance.listenable,
            builder: (context, ip, _) {
              if (ip == null) return const SizedBox.shrink();
              final v4 = ip.ipv4 ?? '- (${ip.ipv4Error ?? '?'})';
              final v6 =
                  ip.ipv6 ??
                  '- (${ip.ipv6Verdict == VpnIpv6Verdict.absent ? 'absent' : ip.ipv6Error ?? '?'})';
              return Text(
                'IPv4 $v4\nIPv6 $v6',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              );
            },
          ),
        ],
      ),
    ),
  );

  void _selectEngine(VpnEngine engine) {
    _engine = engine;
    // strategy/fingerprint/domain-strategy sets differ per engine
    _balancerStrategy = '';
    _fingerprint = '';
    _domainStrategy = '';
  }

  // A sample also picks an engine that speaks it, when this build has one.
  Widget _sampleButton(String label, String link, VpnEngine engine) =>
      TextButton(
        onPressed: () => setState(() {
          _configCtrl.text = link;
          if (_availableEngines.contains(engine)) _selectEngine(engine);
        }),
        child: Text(label),
      );

  Widget _configCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Engine:'),
              const SizedBox(width: 8),
              DropdownButton<VpnEngine>(
                value: _engine,
                // Only engines this native build links (per-composition core).
                items: _availableEngines
                    .map((e) => DropdownMenuItem(value: e, child: Text(e.name)))
                    .toList(),
                onChanged: (e) => setState(() => _selectEngine(e!)),
              ),
            ],
          ),
          Wrap(
            children: [
              _sampleButton('vless', _sampleVlessReality, VpnEngine.xray),
              _sampleButton('vmess', _sampleVmess, VpnEngine.xray),
              _sampleButton('tuic', _sampleTuic, VpnEngine.mihomo),
              _sampleButton('anytls', _sampleAnyTls, VpnEngine.mihomo),
              _sampleButton('awg', _sampleAwg, VpnEngine.mihomo),
              TextButton(
                onPressed: () => setState(() {
                  final t = _configCtrl.text.trim();
                  if (t.isNotEmpty && !t.startsWith('awg://')) {
                    _configCtrl.text =
                        'awg://${base64Url.encode(utf8.encode(t))}';
                  }
                }),
                child: const Text('→awg://'),
              ),
            ],
          ),
          TextField(
            controller: _configCtrl,
            maxLines: 5,
            minLines: 2,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
              helperText:
                  'one link, or several (newline) → balancer. awg raw INI = single.',
            ),
          ),
          TextField(
            controller: _tunMtuCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
              labelText: 'tunMtu',
              helperText: 'Default: 1420',
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text('Balancer:'),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _balancerStrategy,
                items: [
                  const DropdownMenuItem(value: '', child: Text('default')),
                  ...balancerStrategiesFor(
                    _engine,
                  ).map((s) => DropdownMenuItem(value: s, child: Text(s))),
                ],
                onChanged: (v) => setState(() => _balancerStrategy = v!),
              ),
              const Expanded(
                child: Text(
                  '  (2+ links)',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Text('Fingerprint:'),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _fingerprint,
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('(link default)'),
                  ),
                  ...fingerprintsFor(
                    _engine,
                  ).map((f) => DropdownMenuItem(value: f, child: Text(f))),
                ],
                onChanged: (v) => setState(() => _fingerprint = v!),
              ),
            ],
          ),
          if (_engine == VpnEngine.xray)
            Row(
              children: [
                const Text('Mux:'),
                const SizedBox(width: 8),
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _muxCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'conc',
                      helperText: '0 off, <0 XUDP only',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _xudpCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'xudp',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          Row(
            children: [
              Switch(
                value: _proxyMode,
                onChanged: (v) => setState(() => _proxyMode = v),
              ),
              const Text('Proxy mode (no TUN)'),
              const SizedBox(width: 8),
              if (!_proxyMode) ...[
                Switch(
                  value: _allowElevation,
                  onChanged: (v) => setState(() => _allowElevation = v),
                ),
                const Text('Allow elevation'),
              ],
              if (_proxyMode)
                SizedBox(
                  width: 90,
                  child: TextField(
                    controller: _proxyPortCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'port',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              if (_proxyMode)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: _proxyAuth,
                      visualDensity: VisualDensity.compact,
                      onChanged: (v) => setState(() => _proxyAuth = v ?? true),
                    ),
                    const Text('auth', style: TextStyle(fontSize: 12)),
                  ],
                ),
              if (_proxyMode && _proxyAuth)
                SizedBox(
                  width: 110,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: TextField(
                      controller: _proxyUserCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: 'user (rnd)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ),
              if (_proxyMode && _proxyAuth)
                SizedBox(
                  width: 110,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: TextField(
                      controller: _proxyPassCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: 'pass (rnd)',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (_proxyMode)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 4),
              child: Builder(
                builder: (_) {
                  final creds = GlitchVpnCore.instance.proxyCredentials;
                  final port = _proxyPortCtrl.text.trim();
                  final String url;
                  if (!_proxyAuth) {
                    url =
                        'socks5://127.0.0.1:$port - no auth (open to local apps)';
                  } else if (creds != null) {
                    url =
                        'socks5://${creds.user}:${creds.pass}@127.0.0.1:$port';
                  } else {
                    url =
                        'socks5://<user>:<pass>@127.0.0.1:$port - empty fields = random; creds shown here after connect';
                  }
                  return SelectableText(
                    url,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.grey,
                      fontFamily: 'monospace',
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    ),
  );

  Widget _routingCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('Routing mode:'),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _routingMode,
                items: const [
                  DropdownMenuItem(value: '', child: Text('proxy-all (def)')),
                  DropdownMenuItem(
                    value: 'proxy-all',
                    child: Text('proxy-all'),
                  ),
                  DropdownMenuItem(
                    value: 'direct-all',
                    child: Text('direct-all'),
                  ),
                ],
                onChanged: (v) => setState(() => _routingMode = v!),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Rules: one matcher per line. Prefix sets the type - '
              'geoip:cn · geosite:category-ru · domain:youtube.com · domain:рф · '
              'full:x · keyword:x · regexp:x · process:App.exe · 1.2.3.4 · '
              '10.0.0.0/8 · ::/0. domain: covers the zone and its subdomains '
              '(domain:ru = ru + *.ru; a leading dot is stripped). Within a '
              'tier: block → direct → proxy; tiers evaluated in order, then '
              'LAN bypass and the mode catch-all.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Tier 1',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          _ruleField(
            'direct (bypass VPN)',
            _directRulesCtrl,
            'domain:gov.ru\ngeoip:ru',
          ),
          _ruleField(
            'proxy (force via VPN)',
            _proxyRulesCtrl,
            'domain:youtube.com\ngeosite:youtube',
          ),
          _ruleField(
            'block (drop)',
            _blockRulesCtrl,
            r'regexp:^ad[0-9]{2,5}\.example$'
                '\ngeosite:category-ads-all',
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Named targets (core: '
              '${_routeTargetsSupported ? 'supported' : 'not supported'}). '
              'Ids are a-z0-9, up to 16, unique. Server: id link · '
              'group: id server-id … · chain: id hop-id hop-id (2-4) · '
              'route (tier 1): id matcher matcher …',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
          _ruleField('named servers', _targetServersCtrl, 's1 ss://…#one'),
          _ruleField('named groups', _targetGroupsCtrl, 'g1 s1 s2'),
          _ruleField('named chains', _targetChainsCtrl, 'c1 s1 s2'),
          _ruleField(
            'routes (tier 1)',
            _routesCtrl,
            'c1 domain:example.com\ns1 geosite:netflix',
          ),
          for (var i = 0; i < _extraTiers.length; i++)
            Card(
              margin: const EdgeInsets.only(top: 8),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Tier ${i + 2}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => setState(() {
                            final t = _extraTiers.removeAt(i);
                            t.block.dispose();
                            t.direct.dispose();
                            t.proxy.dispose();
                          }),
                        ),
                      ],
                    ),
                    _ruleField('direct', _extraTiers[i].direct, 'domain:ru'),
                    _ruleField('proxy', _extraTiers[i].proxy, 'domain:vk.ru'),
                    _ruleField('block', _extraTiers[i].block, 'geosite:ads'),
                  ],
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add, size: 16),
              label: const Text('+ tier'),
              onPressed: () => setState(() {
                _extraTiers.add((
                  block: TextEditingController(),
                  direct: TextEditingController(),
                  proxy: TextEditingController(),
                ));
              }),
            ),
          ),
          if (_engine == VpnEngine.xray)
            Row(
              children: [
                const Text('Domain strategy:'),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _domainStrategy,
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('default (asis)'),
                    ),
                    ...domainStrategiesFor(
                      _engine,
                    ).map((s) => DropdownMenuItem(value: s, child: Text(s))),
                  ],
                  onChanged: (v) => setState(() => _domainStrategy = v!),
                ),
                const Expanded(
                  child: Text(
                    '  (router: resolve domains to match IP rules)',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ),
              ],
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: _geoField(
                  'geo assets dir (geoip.dat + geosite.dat)',
                  _geoAssetsDirCtrl,
                  r'C:\path\to\geo (empty = beside core binary)',
                ),
              ),
              if (Platform.isWindows)
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 2),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: const Text('browse'),
                    onPressed: () async {
                      final dir = await GlitchVpnCore.instance.pickDirectory();
                      if (dir == null || !mounted) return;
                      setState(() => _geoAssetsDirCtrl.text = dir);
                    },
                  ),
                ),
            ],
          ),
          if (Platform.isWindows)
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.apps, size: 16),
                  label: const Text('+ app → direct'),
                  onPressed: () => _pickAppInto(_directRulesCtrl),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.apps, size: 16),
                  label: const Text('+ app → proxy'),
                  onPressed: () => _pickAppInto(_proxyRulesCtrl),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.apps, size: 16),
                  label: const Text('+ app → block'),
                  onPressed: () => _pickAppInto(_blockRulesCtrl),
                ),
              ],
            ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Checkbox(
                value: _localNetworksDirect,
                onChanged: (v) =>
                    setState(() => _localNetworksDirect = v ?? false),
              ),
              const Text('LAN direct'),
              const SizedBox(width: 12),
              Checkbox(
                value: _disableIPv6,
                onChanged: (v) => setState(() => _disableIPv6 = v ?? false),
              ),
              const Text('no IPv6'),
              const SizedBox(width: 12),
              Checkbox(
                value: _disableUDP,
                onChanged: (v) => setState(() => _disableUDP = v ?? false),
              ),
              const Text('no UDP (except :53)'),
              const SizedBox(width: 12),
              Checkbox(
                value: _sniffing,
                onChanged: (v) => setState(() => _sniffing = v ?? true),
              ),
              const Tooltip(
                message:
                    'Recover domains from TLS/HTTP/QUIC for flows that '
                    'bypass our DNS (in-app DoH, hardcoded IPs). With '
                    'dns=normal, domain routing does not work without it.',
                child: Text('sniffing'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  // Appends process:<exe> to a rule field, chosen from installed apps (with a
  // classic file-picker fallback). Windows per-process routing.
  Future<void> _pickAppInto(TextEditingController target) async {
    final apps = await GlitchVpnCore.instance.listInstalledApps();
    if (!mounted) return;
    final proc = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final searchCtrl = TextEditingController();
        var filtered = apps;
        final icons = <String, Uint8List>{};
        return StatefulBuilder(
          builder: (ctx, setInner) {
            // Lazily load icons once (like Android's appsIcon), then refresh.
            if (icons.isEmpty) {
              GlitchVpnCore.instance
                  .appIcons(apps.map((a) => a.path).toList())
                  .then((m) {
                    if (m.isNotEmpty && ctx.mounted) {
                      setInner(() => icons.addAll(m));
                    }
                  });
            }
            return AlertDialog(
              title: const Text('Pick an application'),
              content: SizedBox(
                width: 420,
                height: 460,
                child: Column(
                  children: [
                    TextField(
                      controller: searchCtrl,
                      decoration: const InputDecoration(
                        hintText: 'filter…',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                      ),
                      onChanged: (q) => setInner(() {
                        final lq = q.toLowerCase();
                        filtered = apps
                            .where(
                              (a) =>
                                  a.name.toLowerCase().contains(lq) ||
                                  a.process.toLowerCase().contains(lq),
                            )
                            .toList();
                      }),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final icon = icons[filtered[i].path];
                          return ListTile(
                            dense: true,
                            leading: icon != null
                                ? Image.memory(icon, width: 24, height: 24)
                                : const Icon(Icons.apps, size: 24),
                            title: Text(filtered[i].name),
                            subtitle: Text(
                              filtered[i].process,
                              style: const TextStyle(fontSize: 11),
                            ),
                            onTap: () =>
                                Navigator.pop(ctx, filtered[i].process),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  child: const Text('Browse .exe…'),
                  onPressed: () async {
                    final exe = await GlitchVpnCore.instance.pickExecutable();
                    if (ctx.mounted) Navigator.pop(ctx, exe);
                  },
                ),
                TextButton(
                  child: const Text('Cancel'),
                  onPressed: () => Navigator.pop(ctx, null),
                ),
              ],
            );
          },
        );
      },
    );
    if (proc == null || proc.isEmpty) return;
    final entry = 'process:$proc';
    final cur = target.text.trim();
    setState(() {
      target.text = cur.isEmpty ? entry : '$cur\n$entry';
    });
  }

  Widget _ruleField(String label, TextEditingController c, String hint) =>
      _geoField(label, c, hint, maxLines: null);

  Widget _geoField(
    String label,
    TextEditingController c,
    String hint, {
    int? maxLines = 1,
  }) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: TextField(
      controller: c,
      maxLines: maxLines,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    ),
  );

  Widget _dnsCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('DNS', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(width: 12),
              DropdownButton<VpnDnsMode>(
                value: _dnsMode,
                items: const [
                  DropdownMenuItem(
                    value: VpnDnsMode.fakeIp,
                    child: Text('fake-ip'),
                  ),
                  DropdownMenuItem(
                    value: VpnDnsMode.normal,
                    child: Text('normal'),
                  ),
                ],
                onChanged: (v) => setState(() => _dnsMode = v!),
              ),
              if (_engine != VpnEngine.mihomo)
                Expanded(
                  child: Text(
                    '  (xray: mode ignored)',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ),
            ],
          ),
          _geoField(
            'servers (csv): 1.1.1.1, https://…, tls://… (mihomo), quic://…',
            _dnsServersCtrl,
            '1.1.1.1, https://dns.google/dns-query',
          ),
          if (_dnsMode == VpnDnsMode.fakeIp)
            _geoField(
              'fake-ip filter (csv)',
              _fakeIpFilterCtrl,
              '*.lan, geosite:private',
            ),
          _geoField(
            'hosts (name=ip1,ip2 per line)',
            _dnsHostsCtrl,
            'dns.google=8.8.8.8,8.8.4.4',
            maxLines: 3,
          ),
          _geoField(
            'direct resolvers (csv; for direct-routed names)',
            _dnsDirectServersCtrl,
            '77.88.8.8',
          ),
        ],
      ),
    ),
  );

  Widget _relayCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Link relay',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              if (_relayBusy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              TextButton.icon(
                onPressed:
                    (_relayBusy || _relay != null || !_linkRelaySupported)
                    ? null
                    : _openRelay,
                icon: const Icon(Icons.call_split),
                label: const Text('Open'),
              ),
              TextButton.icon(
                onPressed: (_relayBusy || _relay == null) ? null : _closeRelay,
                icon: const Icon(Icons.close),
                label: const Text('Close'),
              ),
            ],
          ),
          Text(
            'A loopback SOCKS5 listener through the first link above. '
            'No session, VPN permission or status change; it works with the '
            'tunnel up, in proxy mode or with neither. '
            '(${_linkRelaySupported ? 'supported' : 'not supported'} by this '
            'core)',
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
          if (_relay != null) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                '${_relay!.engine}  ${LinkRelay.host}:${_relay!.port}  '
                '${_relay!.user} / ${_relay!.password}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _relayUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'GET through the relay',
                      hintText: 'http://host/path',
                      isDense: true,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _relayBusy ? null : _fetchThroughRelay,
                  child: const Text('Fetch'),
                ),
              ],
            ),
          ],
          if (_relayResult != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                _relayResult!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _pingCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Ping (url-test)',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              if (_pinging)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              TextButton.icon(
                onPressed: _pinging ? _stopPings : _measurePings,
                icon: Icon(_pinging ? Icons.stop : Icons.speed),
                label: Text(_pinging ? 'Stop' : 'Measure'),
              ),
            ],
          ),
          TextField(
            controller: _probeUrlCtrl,
            decoration: const InputDecoration(
              labelText: 'Probe URL',
              hintText: 'https://www.gstatic.com/generate_204 (default)',
              helperText:
                  'Used by Measure and by the balancer health-check on connect. '
                  'http(s) only - the core ignores anything else',
              isDense: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: _livenessCtrl,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      labelText: 'liveness sec',
                      hintText: '20',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Checkbox(
                  value: _resolveExternalIp,
                  onChanged: (v) =>
                      setState(() => _resolveExternalIp = v ?? true),
                ),
                const Tooltip(
                  message:
                      'Fetch the external IPv4/IPv6 through the tunnel '
                      'after link-up (IPEvent).',
                  child: Text('external IP'),
                ),
              ],
            ),
          ),
          if (_pingError != null)
            SelectableText(
              _pingError!,
              style: const TextStyle(color: Colors.red, fontSize: 11),
            ),
          if (!_pinging && _pingError == null && _pingResults?.isEmpty == true)
            const Text('no results', style: TextStyle(color: Colors.grey)),
          if (_pingResults != null) ..._pingResults!.map(_pingRow),
        ],
      ),
    ),
  );

  Widget _pingRow(PingResult r) {
    final links = _linksFromConfig();
    final label = r.index < links.length
        ? _shortLink(links[r.index])
        : 'link ${r.index}';
    final Widget trailing = r.alive
        ? Text(
            '${r.delayMs} ms',
            style: TextStyle(
              color: _pingColor(r.delayMs),
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
            ),
          )
        : Text(
            r.error ?? 'dead',
            style: const TextStyle(color: Colors.red, fontSize: 11),
            overflow: TextOverflow.ellipsis,
          );
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              r.engine.isEmpty ? '?' : r.engine,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: trailing,
          ),
        ],
      ),
    );
  }

  Widget _linkCheckCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Link check',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              if (_checkingLinks)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              TextButton.icon(
                onPressed: _checkingLinks ? null : _checkLinks,
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Check'),
              ),
            ],
          ),
          const Text(
            'Uses the fingerprint above. carried is the pool; a later hop '
            'can still be accepted when the pool refuses the link.',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
          if (_linkCheckError != null)
            SelectableText(
              _linkCheckError!,
              style: const TextStyle(color: Colors.red, fontSize: 11),
            ),
          if (_linkChecks != null)
            for (var i = 0; i < _linkChecks!.length; i++) _linkCheckBlock(i),
        ],
      ),
    ),
  );

  Widget _linkCheckBlock(int index) {
    final links = _linksFromConfig();
    final label = index < links.length
        ? _shortLink(links[index])
        : 'link $index';
    final result = _linkChecks![index];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
          ),
          _verdictLine('xray', result.xray),
          _verdictLine('mihomo', result.mihomo),
        ],
      ),
    );
  }

  Widget _verdictLine(String engine, LinkEngineVerdict verdict) {
    final bits = [
      verdict.carried ? 'carried' : 'refused',
      if (verdict.laterHop) 'later hop',
      if (verdict.wire.isNotEmpty) verdict.wire,
      if (verdict.detail.isNotEmpty) verdict.detail,
    ].join('  ');
    return Text(
      '$engine  $bits',
      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
    );
  }

  String _shortLink(String link) {
    if (link.contains('[Interface]')) return 'WireGuard config';
    final hash = link.indexOf('#');
    if (hash >= 0 && hash < link.length - 1) {
      return Uri.decodeComponent(link.substring(hash + 1));
    }
    return link.length > 48 ? '${link.substring(0, 48)}…' : link;
  }

  Color _pingColor(int ms) {
    if (ms < 150) return Colors.green;
    if (ms < 400) return Colors.orange;
    return Colors.red;
  }

  Widget _inspectorCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Connections',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 8),
              Switch(
                value: _inspector,
                onChanged: (v) {
                  setState(() => _inspector = v);
                  GlitchVpnCore.setConnectionInspector(v);
                },
              ),
              const Text('inspect', style: TextStyle(fontSize: 12)),
              const Spacer(),
              TextButton(
                onPressed: () => setState(_conns.clear),
                child: const Text('clear'),
              ),
            ],
          ),
          if (!_inspector)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Toggle on to see each routed connection (inbound → host → outbound).',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            )
          else
            SizedBox(
              height: 200,
              child: ListView.builder(
                itemCount: _conns.length,
                itemBuilder: (_, i) {
                  final c = _conns[i];
                  final color = c.blocked
                      ? Colors.red
                      : (c.outbound == 'direct' ? Colors.orange : Colors.green);
                  return Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        margin: const EdgeInsets.only(right: 6),
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          '${_clock(c.at)} '
                          '${c.status == 'rejected' ? 'rejected ' : ''}'
                          '${c.inbound.isNotEmpty ? '${c.inbound} → ' : ''}'
                          '${c.network} ${c.host}:${c.port}  →  ${c.outbound}'
                          '${c.rule.isNotEmpty ? '  (${c.rule})' : ''}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    ),
  );

  Widget _logsCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              const Text('Logs', style: TextStyle(fontWeight: FontWeight.bold)),
              DropdownButton<int>(
                value: _verbosity,
                items: const [
                  DropdownMenuItem(value: -1, child: Text('off')),
                  DropdownMenuItem(value: 0, child: Text('v0 errors')),
                  DropdownMenuItem(value: 1, child: Text('v1 no debug')),
                  DropdownMenuItem(value: 2, child: Text('v2 all')),
                ],
                onChanged: (v) {
                  setState(() => _verbosity = v!);
                  GlitchVpnCore.setLogsVerbosity(_verbosity);
                },
              ),
              const Text('mem:'),
              DropdownButton<MemoryLimit>(
                value: _memoryLimit,
                items: const [
                  DropdownMenuItem(
                    value: MemoryLimit.unlimited,
                    child: Text('∞'),
                  ),
                  DropdownMenuItem(value: MemoryLimit.mb64, child: Text('64M')),
                  DropdownMenuItem(
                    value: MemoryLimit.mb128,
                    child: Text('128M'),
                  ),
                  DropdownMenuItem(
                    value: MemoryLimit.mb256,
                    child: Text('256M'),
                  ),
                  DropdownMenuItem(
                    value: MemoryLimit.mb512,
                    child: Text('512M'),
                  ),
                ],
                onChanged: (v) {
                  setState(() => _memoryLimit = v!);
                  GlitchVpnCore.setMemoryLimit(_memoryLimit);
                },
              ),
              // File logging OFF by default; toggle mirrors log lines to a temp
              // file (getLogFilePath / clearLogFile via the plugin).
              IconButton(
                tooltip: _fileLog
                    ? 'File logging ON - tap path to view'
                    : 'Log to file',
                visualDensity: VisualDensity.compact,
                icon: Icon(_fileLog ? Icons.save : Icons.save_outlined),
                color: _fileLog ? Colors.green : null,
                onPressed: () async {
                  await GlitchVpnCore.instance.configureLogging(
                    toFile: !_fileLog,
                  );
                  if (mounted) setState(() => _fileLog = !_fileLog);
                },
              ),
              IconButton(
                tooltip: 'Show log file path',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.folder_open),
                onPressed: () async {
                  final path = await GlitchVpnCore.instance.getLogFilePath();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(path ?? 'file logging not enabled yet'),
                    ),
                  );
                },
              ),
              TextButton(
                onPressed: () async {
                  await GlitchVpnCore.instance.clearLogFile();
                  if (mounted) setState(_logs.clear);
                },
                child: const Text('clear'),
              ),
            ],
          ),
          TextField(
            decoration: const InputDecoration(
              isDense: true,
              prefixIcon: Icon(Icons.search, size: 18),
              hintText: 'filter logs…',
            ),
            style: const TextStyle(fontSize: 12),
            onChanged: (v) =>
                setState(() => _logFilter = v.trim().toLowerCase()),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 220,
            child: Builder(
              builder: (_) {
                final shown = _logFilter.isEmpty
                    ? _logs
                    : _logs
                          .where((l) => l.toLowerCase().contains(_logFilter))
                          .toList();
                return ListView.builder(
                  reverse: true,
                  itemCount: shown.length,
                  itemBuilder: (_, i) => Text(
                    shown[i],
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );

  String _buttonText(VpnStatus s) => switch (s) {
    VpnStatus.connected => 'Disconnect',
    VpnStatus.connecting => 'Connecting… (tap to cancel)',
    VpnStatus.disconnecting => 'Disconnecting…',
    VpnStatus.error => 'Error - retry',
    VpnStatus.disconnected => 'Connect (${_engine.name})',
  };

  String _statusText(VpnStatus s) => switch (s) {
    VpnStatus.connected => 'CONNECTED',
    VpnStatus.connecting => 'CONNECTING…',
    VpnStatus.disconnecting => 'DISCONNECTING…',
    VpnStatus.error => 'ERROR',
    VpnStatus.disconnected => 'DISCONNECTED',
  };

  Color _statusColor(VpnStatus s) => switch (s) {
    VpnStatus.connected => Colors.green,
    VpnStatus.connecting => Colors.orange,
    VpnStatus.disconnecting => Colors.amber,
    VpnStatus.error => Colors.red,
    VpnStatus.disconnected => Colors.grey,
  };

  // The core's time, shown local to the machine running the example.
  String _clock(DateTime at) {
    final t = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms';
  }

  String _fmt(int b) {
    if (b < 1024) return '$b B';
    if (b < 1 << 20) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1 << 30) return '${(b / (1 << 20)).toStringAsFixed(2)} MB';
    return '${(b / (1 << 30)).toStringAsFixed(2)} GB';
  }
}
