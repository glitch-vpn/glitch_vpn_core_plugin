import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' show CallbackHandle, DartPluginRegistrant, PluginUtilities;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:glitch_vpn_core/glitch_vpn_core_ffi.dart';
import 'package:glitch_vpn_core/src/core_status_port.dart';
import 'package:glitch_vpn_core/src/session_change_protocol.dart';
import 'package:glitch_vpn_core/src/vpn_engine.dart';
import 'package:glitch_vpn_core/vpn_hotspot_channel.dart';
import 'package:glitch_vpn_core/vpn_traffic_block_channel.dart';
import 'package:glitch_vpn_core/vpn_status_channel.dart';
import 'package:glitch_vpn_core/vpn_stats_channel.dart';
import 'package:glitch_vpn_core/vpn_logs_channel.dart';
import 'package:glitch_vpn_core/vpn_conn_channel.dart';
import 'package:glitch_vpn_core/vpn_server_channel.dart';
import 'package:glitch_vpn_core/vpn_geo_lists_channel.dart';
import 'package:glitch_vpn_core/vpn_ip_channel.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';

export 'package:glitch_vpn_core/src/vpn_engine.dart' show VpnEngine;

/// The licence of every Go module the pinned core links, as the core's release
/// generates it (`THIRD_PARTY_GO_MODULES.txt` at the core's tag); read it with
/// `rootBundle.loadString`.
const String coreGoModuleNoticesAsset =
    'packages/glitch_vpn_core/assets/THIRD_PARTY_GO_MODULES.txt';

/// Plugin-wide defaults; per-call [connect] args override them.
class GlitchVpnCoreConfig {
  /// Default tunnel MTU. Android's GlitchVpnService.DEFAULT_TUN_MTU mirrors it.
  static const int defaultTunMtu = 1420;
  static const int defaultTunUdpTimeoutSeconds = 30;

  final int logLevel;
  final String dnsAddress;

  final int tunMtu;
  final int tunUdpTimeoutSeconds;
  final SplitTunnelingType splitTunnelingType;
  final List<String> splitTunnelingApps;

  const GlitchVpnCoreConfig({
    this.logLevel = 0,
    this.dnsAddress = '1.1.1.1',
    this.tunMtu = defaultTunMtu,
    this.tunUdpTimeoutSeconds = defaultTunUdpTimeoutSeconds,
    this.splitTunnelingType = SplitTunnelingType.blacklist,
    this.splitTunnelingApps = const <String>[],
  });

  GlitchVpnCoreConfig copyWith({
    int? logLevel,
    String? dnsAddress,
    int? tunMtu,
    int? tunUdpTimeoutSeconds,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
  }) => GlitchVpnCoreConfig(
    logLevel: logLevel ?? this.logLevel,
    dnsAddress: dnsAddress ?? this.dnsAddress,
    tunMtu: tunMtu ?? this.tunMtu,
    tunUdpTimeoutSeconds: tunUdpTimeoutSeconds ?? this.tunUdpTimeoutSeconds,
    splitTunnelingType: splitTunnelingType ?? this.splitTunnelingType,
    splitTunnelingApps: splitTunnelingApps ?? this.splitTunnelingApps,
  );
}

/// The words of the Android session notification, supplied by the app.
/// [channel] names the notification channel in system settings. For a tunnel,
/// [title] also names the session in VPN settings.
/// [connected] stands as the line while no `countryLine` has
/// been sent ([GlitchVpnCore.updateNotification]). [byteUnits] label the
/// traffic counter. An omitted or blank [reconnecting] uses [connecting].
/// [switching] overrides the status line while a session is being replaced.
/// An omitted or blank [switching] uses the usual status line.
class VpnNotificationTexts {
  final String title;
  final String channel;
  final String connecting;
  final String? reconnecting;
  final String? switching;
  final String connected;
  final String disconnecting;
  final String disconnectAction;
  final VpnByteUnits byteUnits;

  const VpnNotificationTexts({
    required this.title,
    required this.channel,
    required this.connecting,
    this.reconnecting,
    this.switching,
    required this.connected,
    required this.disconnecting,
    required this.disconnectAction,
    required this.byteUnits,
  });

  Map<String, String> toMap() => {
    'title': title,
    'channel': channel,
    'connecting': connecting,
    'reconnecting': ?reconnecting,
    'switching': ?switching,
    'connected': connected,
    'disconnecting': disconnecting,
    'disconnectAction': disconnectAction,
    'bytes': byteUnits.bytes,
    'kilobytes': byteUnits.kilobytes,
    'megabytes': byteUnits.megabytes,
    'gigabytes': byteUnits.gigabytes,
    'terabytes': byteUnits.terabytes,
  };
}

/// The unit words of the notification's traffic counter, in the app's
/// language: `1.5 MB` in English, `1.5 МБ` in Russian. Each step is 1024 of
/// the one before; the number keeps a dot for its decimal mark in every
/// language.
class VpnByteUnits {
  final String bytes;
  final String kilobytes;
  final String megabytes;
  final String gigabytes;
  final String terabytes;

  const VpnByteUnits({
    required this.bytes,
    required this.kilobytes,
    required this.megabytes,
    required this.gigabytes,
    required this.terabytes,
  });
}

/// The kind of session held by the Android foreground service.
enum VpnSessionKind { tunnel, proxy }

/// Why Android started the service with no app session behind it.
enum VpnSystemStart {
  /// The system's always-on VPN started the service.
  alwaysOn,

  /// The process died with a session up and Android restarted the service.
  /// A tunnel is refused with `ANOTHER_VPN_ACTIVE` while a VPN network is up.
  restart,

  /// Boot completed, after the first unlock.
  boot,

  /// The package was replaced.
  update,

  /// The app's own native code started the service with
  /// `GlitchVpnService.ACTION_QUICK_START`: a quick settings tile, say.
  quickAction,
}

/// Why [GlitchVpnCore.registerDisconnectPressedHandler] ran.
///
/// A source this version does not name arrives as [notification].
enum VpnDisconnectSource {
  /// The notification's Disconnect.
  notification,

  /// Android revoked the tunnel. The two-second wait ended with no VPN
  /// network as the default: none showed up, or one was on the first look
  /// and then dropped. The user turned it off, or another VPN excludes this
  /// app so its network cannot be seen.
  revoked,

  /// Android revoked the tunnel and a VPN network is the default. Another
  /// VPN app established its own.
  takenOver,
}

/// What Android's VPN consent dialog did.
///
/// Off Android there is no dialog, and [GlitchVpnCore.requestVpnPermission]
/// answers [granted].
enum VpnConsentAnswer {
  /// Accepted, or already held so no dialog was shown.
  granted,

  /// The user cancelled the dialog.
  refused,

  /// Finished cancelled within 500 ms of opening. Android does that when
  /// another app is the always-on VPN.
  closedAtOnce;

  /// Null unless [raw] is `granted`, `refused` or `closedAtOnce`.
  static VpnConsentAnswer? tryParse(Object? raw) {
    switch (raw) {
      case 'granted':
        return VpnConsentAnswer.granted;
      case 'refused':
        return VpnConsentAnswer.refused;
      case 'closedAtOnce':
        return VpnConsentAnswer.closedAtOnce;
      default:
        return null;
    }
  }
}

/// How Android is limiting this app in the background.
///
/// Off Android there is no such limit, and [GlitchVpnCore.batteryState]
/// answers [unrestricted].
enum VpnBatteryState {
  /// Exempt from battery optimizations.
  unrestricted,

  /// Held in the background (Android 9 and later).
  restricted,

  /// Subject to the usual battery optimizations.
  optimized;

  /// Null unless [raw] is `unrestricted`, `restricted` or `optimized`.
  static VpnBatteryState? tryParse(Object? raw) {
    switch (raw) {
      case 'unrestricted':
        return VpnBatteryState.unrestricted;
      case 'restricted':
        return VpnBatteryState.restricted;
      case 'optimized':
        return VpnBatteryState.optimized;
      default:
        return null;
    }
  }
}

/// Android's always-on VPN setting for this app (Android 10 and later).
/// [lockdown] blocks the device's traffic whenever the tunnel is down.
class VpnAlwaysOn {
  final bool enabled;
  final bool lockdown;

  const VpnAlwaysOn({required this.enabled, required this.lockdown});

  /// Null for anything but `{alwaysOn: bool, lockdown: bool}`.
  static VpnAlwaysOn? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final enabled = raw['alwaysOn'];
    final lockdown = raw['lockdown'];
    if (enabled is! bool || lockdown is! bool) return null;
    return VpnAlwaysOn(enabled: enabled, lockdown: lockdown);
  }
}

enum SplitTunnelingType { whitelist, blacklist }

enum MemoryLimit {
  unlimited(0),
  mb64(64 * 1024 * 1024),
  mb128(128 * 1024 * 1024),
  mb256(256 * 1024 * 1024),
  mb512(512 * 1024 * 1024);

  const MemoryLimit(this.bytes);
  final int bytes;
}

/// One ordered rule group; within a tier block beats direct beats [routes] (in
/// list order) beats proxy.
/// Matchers use prefixes (`geoip:`, `geosite:`, `domain:`, `full:`,
/// `keyword:`, `regexp:`, `process:`) or bare IP/CIDR/host. `domain:`/`full:`
/// match on label boundaries, so `domain:ru` covers `ru` and every `*.ru`;
/// dots around the zone are stripped (`.ru` ≡ `ru`). `keyword:` is a
/// substring and keeps its dots.
///
/// [routes] send matched flows to a named target of [VpnRouting.targets]. A
/// route takes no `process:` matcher. Needs
/// [GlitchVpnCore.routeTargetsSupported].
class VpnRoutingTier {
  final List<String> block;
  final List<String> direct;
  final List<VpnRoute> routes;
  final List<String> proxy;

  const VpnRoutingTier({
    this.block = const [],
    this.direct = const [],
    this.routes = const [],
    this.proxy = const [],
  });
}

/// Flows matching any of [match] leave through the target [to] names: a
/// server, a group or a chain of [VpnRouteTargets].
class VpnRoute {
  final String to;
  final List<String> match;

  const VpnRoute({required this.to, required this.match});
}

/// A server a route, a group or a chain can name. [id] is the caller's,
/// 1-16 characters of a-z and 0-9, unique across servers, groups and chains.
class VpnRouteServer {
  final String id;
  final String link;

  const VpnRouteServer({required this.id, required this.link});
}

/// Balances over [servers] (ids of [VpnRouteServer]) with the session's
/// balancer strategy.
class VpnRouteGroup {
  final String id;
  final List<String> servers;

  const VpnRouteGroup({required this.id, required this.servers});
}

/// The first hop is dialled directly and each later hop through the one
/// before it; the last exits. [hops] are ids of [VpnRouteServer], 2 to 4,
/// none twice.
class VpnRouteChain {
  final String id;
  final List<String> hops;

  const VpnRouteChain({required this.id, required this.hops});
}

/// The named outcomes the routes of [VpnRouting.tiers] can send to.
class VpnRouteTargets {
  static const int maxServers = 64;
  static const int maxGroups = 16;
  static const int maxChains = 16;
  static const int minChainHops = 2;
  static const int maxChainHops = 4;
  static final RegExp _idPattern = RegExp(r'^[a-z0-9]{1,16}$');

  final List<VpnRouteServer> servers;
  final List<VpnRouteGroup> groups;
  final List<VpnRouteChain> chains;

  const VpnRouteTargets({
    this.servers = const [],
    this.groups = const [],
    this.chains = const [],
  });

  bool get isEmpty => servers.isEmpty && groups.isEmpty && chains.isEmpty;

  /// What the core would refuse, or null. Mirrors the core's targets
  /// validation, so a bad set fails before a start rather than in it.
  String? validationError() {
    if (servers.length > maxServers) return 'more than $maxServers servers';
    if (groups.length > maxGroups) return 'more than $maxGroups groups';
    if (chains.length > maxChains) return 'more than $maxChains chains';
    final seen = <String>{};
    String? claim(String id) {
      if (!_idPattern.hasMatch(id)) {
        return 'id "$id" must be 1-16 characters of a-z and 0-9';
      }
      if (!seen.add(id)) return 'duplicate id "$id"';
      return null;
    }

    final serverIds = <String>{};
    for (final s in servers) {
      final error = claim(s.id);
      if (error != null) return error;
      if (s.link.trim().isEmpty) return 'server "${s.id}" has no link';
      serverIds.add(s.id);
    }
    for (final g in groups) {
      final error = claim(g.id);
      if (error != null) return error;
      if (g.servers.isEmpty) return 'group "${g.id}" is empty';
      for (final m in g.servers) {
        if (!serverIds.contains(m)) {
          return 'group "${g.id}" names unknown server "$m"';
        }
      }
    }
    for (final c in chains) {
      final error = claim(c.id);
      if (error != null) return error;
      if (c.hops.length < minChainHops || c.hops.length > maxChainHops) {
        return 'chain "${c.id}" has ${c.hops.length} hops, '
            'want $minChainHops..$maxChainHops';
      }
      final hopsSeen = <String>{};
      for (final h in c.hops) {
        if (!serverIds.contains(h)) {
          return 'chain "${c.id}" names unknown server "$h"';
        }
        if (!hopsSeen.add(h)) return 'chain "${c.id}" names server "$h" twice';
      }
    }
    return null;
  }

  bool containsId(String id) =>
      servers.any((s) => s.id == id) ||
      groups.any((g) => g.id == id) ||
      chains.any((c) => c.id == id);

  Map<String, dynamic> toJson() => {
    'version': 1,
    'servers': [
      for (final s in servers) {'id': s.id, 'link': s.link},
    ],
    'groups': [
      for (final g in groups) {'id': g.id, 'servers': g.servers},
    ],
    'chains': [
      for (final c in chains) {'id': c.id, 'hops': c.hops},
    ],
  };
}

/// Routing rules. Tiers are
/// evaluated in list order, first match wins across the whole sequence; then
/// LAN bypass and the mode catch-all.
/// `process:` rules are the exception wherever the desktop tun2socks bridge
/// owns the per-process split: there they keep the global priority
/// block > direct > proxy regardless of tier order.
class VpnRouting {
  /// '', 'proxy-all', or 'direct-all'.
  final String mode;

  /// Ordered rule groups, first evaluated first.
  final List<VpnRoutingTier> tiers;

  /// What the routes of [tiers] name; any route needs it.
  final VpnRouteTargets? targets;

  /// RFC1918/CGNAT/loopback → direct.
  final bool localNetworksDirect;

  /// Reject ::/0 and suppress AAAA. On Android, for every
  /// engine, it also keeps IPv6 out of the tunnel, where Android then blocks
  /// it; off, IPv6 is tunnelled.
  final bool disableIPv6;

  /// Reject UDP except :53.
  final bool disableUDP;

  const VpnRouting({
    this.mode = '',
    this.tiers = const [],
    this.targets,
    this.localNetworksDirect = false,
    this.disableIPv6 = false,
    this.disableUDP = false,
  });

  static List<String> _clean(List<String> v) =>
      v.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  /// True when a route or a target is set.
  bool get usesTargets =>
      !(targets?.isEmpty ?? true) || tiers.any((t) => t.routes.isNotEmpty);

  /// What the core would refuse in the targets and the routes, or null.
  /// [GlitchVpnCore.connect] refuses with `INVALID_ROUTING` on it and
  /// [toOpts] throws [ArgumentError].
  String? validationError() {
    final targetsError = targets?.validationError();
    if (targetsError != null) return 'targets: $targetsError';
    for (var i = 0; i < tiers.length; i++) {
      for (final r in tiers[i].routes) {
        if (!(targets?.containsId(r.to) ?? false)) {
          return 'tier ${i + 1}: route names undefined id "${r.to}"';
        }
        final match = _clean(r.match);
        if (match.isEmpty) {
          return 'tier ${i + 1}: route to "${r.to}" matches nothing';
        }
        for (final m in match) {
          if (m.length > 'process:'.length &&
              m.toLowerCase().startsWith('process:')) {
            return 'tier ${i + 1}: "$m": a route cannot match a process';
          }
        }
      }
    }
    return null;
  }

  /// With a route or a target set the core must report
  /// [GlitchVpnCore.routeTargetsSupported]; an older core refuses the fields.
  Map<String, String> toOpts() {
    final error = validationError();
    if (error != null) throw ArgumentError(error);
    final opts = <String, String>{};
    final cleaned = tiers
        .map(
          (t) => (
            block: _clean(t.block),
            direct: _clean(t.direct),
            routes: [
              for (final r in t.routes) (to: r.to, match: _clean(r.match)),
            ],
            proxy: _clean(t.proxy),
          ),
        )
        .where(
          (t) =>
              t.block.isNotEmpty ||
              t.direct.isNotEmpty ||
              t.routes.isNotEmpty ||
              t.proxy.isNotEmpty,
        )
        .toList();

    if (mode.isNotEmpty) opts['routingMode'] = mode;
    if (cleaned.isNotEmpty) {
      opts['routingTiers'] = jsonEncode([
        for (final t in cleaned)
          {
            if (t.block.isNotEmpty) 'block': t.block,
            if (t.direct.isNotEmpty) 'direct': t.direct,
            if (t.routes.isNotEmpty)
              'routes': [
                for (final r in t.routes) {'to': r.to, 'match': r.match},
              ],
            if (t.proxy.isNotEmpty) 'proxy': t.proxy,
          },
      ]);
    }
    final t = targets;
    if (t != null && !t.isEmpty) {
      opts['routingTargets'] = jsonEncode(t.toJson());
    }
    if (localNetworksDirect) opts['localNetworksDirect'] = '1';
    if (disableIPv6) opts['disableIPv6'] = '1';
    if (disableUDP) opts['disableUDP'] = '1';
    return opts;
  }
}

/// Balancer strategies for [engine] ('' = engine default).
List<String> balancerStrategiesFor(VpnEngine engine) {
  switch (engine) {
    case VpnEngine.xray:
      return const ['leastping', 'random', 'roundrobin'];
    case VpnEngine.mihomo:
      return const [
        'url-test',
        'fallback',
        'load-balance',
        'load-balance-hash',
      ];
  }
}

/// xray router domain strategies (whether the router resolves domain-form
/// requests to match IP rules); other engines have no equivalent → empty.
List<String> domainStrategiesFor(VpnEngine engine) {
  switch (engine) {
    case VpnEngine.xray:
      return const ['asis', 'ipifnonmatch', 'ipondemand'];
    case VpnEngine.mihomo:
      return const [];
  }
}

/// uTLS fingerprints for [engine] (the sets differ).
List<String> fingerprintsFor(VpnEngine engine) {
  switch (engine) {
    case VpnEngine.xray:
      return const [
        'chrome',
        'firefox',
        'safari',
        'ios',
        'android',
        'edge',
        '360',
        'qq',
        'random',
        'randomized',
        'randomizednoalpn',
        'unsafe',
      ];
    case VpnEngine.mihomo:
      return const [
        'chrome',
        'firefox',
        'safari',
        'ios',
        'android',
        'edge',
        '360',
        'qq',
        'random',
        'randomized',
        'chrome120',
        'firefox120',
        'safari16',
      ];
  }
}

enum VpnDnsMode { fakeIp, normal }

/// DNS for xray/mihomo.
/// Schemes: plain / `tls://` / `https://` / `quic://` / `tcp://`; a plain
/// server may carry a port (`10.0.0.1:5353`).
class VpnDns {
  final VpnDnsMode mode;
  final List<String> servers;
  final List<String> fakeIpFilter;

  /// Static name → addresses; keys take xray matcher prefixes verbatim. An
  /// entry with several values keeps only IPs — an alias name is single-valued.
  final Map<String, List<String>> hosts;

  /// Resolvers for direct-routed names. fake-ip covers every direct dial on
  /// both engines; xray's normal mode falls back to the direct domain rules,
  /// and direct-all inverts the split (README).
  final List<String> directServers;

  const VpnDns({
    this.mode = VpnDnsMode.fakeIp,
    this.servers = const [],
    this.fakeIpFilter = const [],
    this.hosts = const {},
    this.directServers = const [],
  });

  Map<String, dynamic> toJson() => {
    'mode': mode == VpnDnsMode.fakeIp ? 'fake-ip' : 'normal',
    if (servers.isNotEmpty) 'servers': servers,
    if (fakeIpFilter.isNotEmpty) 'fakeIpFilter': fakeIpFilter,
    if (hosts.isNotEmpty) 'hosts': hosts,
    if (directServers.isNotEmpty) 'directServers': directServers,
  };
}

/// Names the running session to the core, which gives every start, switch and
/// return to the previous session another one. Opaque: only equality counts,
/// and only [GlitchVpnCore.sessionMark] gives one that is worth sending.
@immutable
class VpnSessionMark {
  final String value;

  const VpnSessionMark(this.value);

  @override
  bool operator ==(Object other) =>
      other is VpnSessionMark && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

/// Reads [GlitchVpnCore.sessionMark] and holds only what it told last, so there
/// is no mark here to write.
class _SessionMarkListenable extends ChangeNotifier
    implements ValueListenable<VpnSessionMark?> {
  _SessionMarkListenable() {
    VpnStatusChannel.instance.listenable.addListener(update);
  }

  final _controller = StreamController<VpnSessionMark>.broadcast(sync: true);
  VpnSessionMark? _told;

  @override
  VpnSessionMark? get value => GlitchVpnCore.instance.sessionMark;

  void update() {
    // A stop that is refused leaves the session as it was.
    if (VpnStatusChannel.instance.value.status
        case VpnStatus.disconnected ||
            VpnStatus.connecting ||
            VpnStatus.error) {
      GlitchVpnCore._mark = null;
    }
    final mark = value;
    if (mark == _told) return;
    _told = mark;
    notifyListeners();
    if (mark != null) _controller.add(mark);
  }
}

class GlitchVpnCore {
  GlitchVpnCore._();
  static final GlitchVpnCore instance = GlitchVpnCore._();
  static const MethodChannel _ch = MethodChannel('glitch_vpn_core');

  static final _AsyncMutex _transitionMutex = _AsyncMutex();
  static Future<T> _withTransitionLock<T>(Future<T> Function() action) async =>
      _transitionMutex.runExclusive(() async {
        try {
          return await action();
        } finally {
          _starting = false;
        }
      });

  // `connecting` is a start of this isolate's own, not one read from the
  // events of another's.
  static bool _starting = false;

  static void _showStarting() {
    _starting = true;
    VpnStatusChannel.instance.emit(VpnStatus.connecting);
  }

  // From the old engine's stop until the new engine's start is asked, or, with
  // that stop still unreported, until the new engine's first event. The core
  // names no session in its events, and every one that arrives in between is
  // the old session's.
  static bool _replacing = false;

  // The new engine's start is asked: an event that says it starts is its own.
  static bool _startAsked = false;

  // Completes with the old engine's own report of its stop.
  static Completer<void>? _replacedStop;

  // An engine had not ended within [stopReportLimit] while a start went ahead.
  // Its `disconnected` can still come, with no `disconnecting` before it, and so
  // can an error.
  static bool _stopReportOwed = false;

  // The replaced engine's stop reported with its TUN reader possibly left.
  static bool _replacedTunOpen = false;

  static int _errorsHeard = 0;

  // The Windows service holds the traffic until the new session is up. The
  // engine's start ends that hold, up or failed.
  static bool _trafficHeld = false;

  static int _disconnectsAsked = 0;

  // The session the Android service gave this isolate's last start. The
  // service takes the one it holds for null, and for an isolate that hears the
  // core when another has opened a session since.
  static int? _serviceSession;

  // This isolate was started to disconnect [_serviceSession]. Another session
  // can have begun since, so it ends none but the one it names.
  static bool _endsNamedSessionOnly = false;

  /// How long a connect waits for a stop in progress to report its end.
  static const stopReportLimit = Duration(seconds: 15);

  /// Waits while the status reads `disconnecting`, up to [limit]. The core
  /// stops in the background and reports `disconnected` only once the adapter
  /// is closed; a connect that went ahead before then would take that late
  /// report as the end of its own session.
  @visibleForTesting
  static Future<void> awaitStopReported({Duration limit = stopReportLimit}) {
    final status = VpnStatusChannel.instance.listenable;
    if (status.value.status != VpnStatus.disconnecting) return Future.value();
    final reported = Completer<void>();
    void settle() {
      if (status.value.status != VpnStatus.disconnecting &&
          !reported.isCompleted) {
        reported.complete();
      }
    }

    status.addListener(settle);
    return reported.future
        .timeout(limit, onTimeout: () {})
        .whenComplete(() => status.removeListener(settle));
  }

  Stream<VpnStatusUpdate> get onStatusChanged =>
      VpnStatusChannel.instance.stream;

  ValueListenable<VpnStatusUpdate> get statusListenable =>
      VpnStatusChannel.instance.listenable;

  /// Unlike the server and IP streams, it emits a zeroed [VpnStats] at a
  /// session's end and at a connect, so a listener never keeps the last tick
  /// of a finished session.
  Stream<VpnStats> get onStatsChanged => VpnStatsChannel.instance.stream;

  Stream<VpnLog> get onLogsChanged => VpnLogsChannel.instance.stream;

  /// Emits while [setConnectionInspector] is on.
  Stream<VpnConnEvent> get onConnEvent => VpnConnChannel.instance.stream;

  /// The connected server (the balancer's pick for multi-link pools);
  /// leastping/url-test can switch it mid-session. The stream stays silent on
  /// session end - pair it with [onStatusChanged], or use the listenable,
  /// which nulls on reset.
  Stream<VpnServerSelection> get onServerSelectionChanged =>
      VpnServerChannel.instance.stream;

  ValueListenable<VpnServerSelection?> get serverSelectionListenable =>
      VpnServerChannel.instance.listenable;

  /// Null until the core reports one.
  VpnServerSelection? get serverSelection => VpnServerChannel.instance.value;

  /// The geo lists the session runs without, after every start, change and
  /// replay. Silent on session end - see [onServerSelectionChanged].
  Stream<Set<String>> get onUnreadGeoListsChanged =>
      VpnGeoListsChannel.instance.stream;

  /// Null with no session, and under a core that does not say.
  Set<String>? get unreadGeoLists => VpnGeoListsChannel.instance.value;

  /// External IPv4/IPv6 fetched through the tunnel; refreshed on link
  /// recovery and on server change. Silent on session end - see
  /// [onServerSelectionChanged].
  Stream<VpnExternalIp> get onExternalIpChanged => VpnIpChannel.instance.stream;

  ValueListenable<VpnExternalIp?> get externalIpListenable =>
      VpnIpChannel.instance.listenable;

  /// Null until the first in-tunnel fetch completes.
  VpnExternalIp? get externalIp => VpnIpChannel.instance.value;

  /// Identified changes under the standing tunnel, including recovered results.
  Stream<VpnSessionChange> get onSessionChange =>
      VpnSessionChangeChannel.instance.stream;

  ValueListenable<VpnSessionChange?> get sessionChangeListenable =>
      VpnSessionChangeChannel.instance.listenable;

  /// Null until the first 510 of the session.
  VpnSessionChange? get sessionChange => VpnSessionChangeChannel.instance.value;

  /// The mark of the running session, for `inPlaceOf` of [connect]. The core
  /// tells it just after `connected`, and no status follows it. Silent when the
  /// mark goes - see [onServerSelectionChanged].
  Stream<VpnSessionMark> get onSessionMarkChanged =>
      _markListenable._controller.stream;

  ValueListenable<VpnSessionMark?> get sessionMarkListenable => _markListenable;

  /// Null unless a session is connected and the core says that it can be changed
  /// in place: also while a change is open, for a proxy, and with a core that
  /// takes no mark.
  VpnSessionMark? get sessionMark =>
      VpnStatusChannel.instance.value.status == VpnStatus.connected
      ? _mark
      : null;

  /// Event 601, a repeat of the same state included, and the replay when a
  /// status port is registered. A disconnect does not end it: the block
  /// outlives the session, so [trafficBlock] is not cleared with it.
  Stream<TrafficBlockEvent> get onTrafficBlockChanged =>
      VpnTrafficBlockChannel.instance.stream;

  ValueListenable<TrafficBlockEvent?> get trafficBlockListenable =>
      VpnTrafficBlockChannel.instance.listenable;

  /// Null until the first 601.
  TrafficBlockEvent? get trafficBlock => VpnTrafficBlockChannel.instance.value;

  int _maxLogLines = 500;
  int _maxConnEvents = 100;
  bool _fileLogging = false;
  final List<VpnLog> _logRing = <VpnLog>[];
  final List<VpnConnEvent> _connRing = <VpnConnEvent>[];
  StreamSubscription<VpnLog>? _logRetentionSub;
  StreamSubscription<VpnConnEvent>? _connRetentionSub;
  IOSink? _logSink;
  String? _logFilePath;

  List<VpnLog> get recentLogs => List.unmodifiable(_logRing);

  List<VpnConnEvent> get recentConns => List.unmodifiable(_connRing);

  bool get fileLoggingEnabled => _fileLogging;

  /// Ring caps (<=0 ignored). [toFile] mirrors logs to a temp file, one line
  /// each, stamped with the core's time in UTC.
  Future<void> configureLogging({
    int? maxLogLines,
    int? maxConnEvents,
    bool? toFile,
  }) async {
    if (maxLogLines != null && maxLogLines > 0) {
      _maxLogLines = maxLogLines;
      _trimRing(_logRing, _maxLogLines);
    }
    if (maxConnEvents != null && maxConnEvents > 0) {
      _maxConnEvents = maxConnEvents;
      _trimRing(_connRing, _maxConnEvents);
    }
    if (toFile != null && toFile != _fileLogging) {
      _fileLogging = toFile;
      if (toFile) {
        await _openLogFile();
      } else {
        await _closeLogFile();
      }
    }
  }

  Future<String?> getLogFilePath() async => _logFilePath;

  Future<void> clearLogFile() async {
    _logRing.clear();
    _connRing.clear();
    if (_logFilePath != null) {
      // Reopen truncated so the sink keeps writing.
      final wasOn = _fileLogging;
      await _closeLogFile();
      try {
        await File(_logFilePath!).writeAsString('');
      } catch (_) {}
      if (wasOn) await _openLogFile();
    }
  }

  static void _trimRing(List<Object?> ring, int cap) {
    if (ring.length > cap) {
      ring.removeRange(0, ring.length - cap);
    }
  }

  Future<void> _openLogFile() async {
    try {
      _logFilePath ??=
          '${Directory.systemTemp.path}${Platform.pathSeparator}glitch_vpn_core.log';
      _logSink = File(_logFilePath!).openWrite(mode: FileMode.writeOnlyAppend);
    } catch (_) {
      _logSink = null;
    }
  }

  Future<void> _closeLogFile() async {
    final s = _logSink;
    _logSink = null;
    if (s != null) {
      try {
        await s.flush();
        await s.close();
      } catch (_) {}
    }
  }

  void _startLogRetention() {
    _logRetentionSub ??= onLogsChanged.listen((log) {
      _logRing.add(log);
      _trimRing(_logRing, _maxLogLines);
      final sink = _logSink;
      if (_fileLogging && sink != null) {
        try {
          final source = log.component.isEmpty ? '' : '${log.component}: ';
          sink.writeln(
            '${log.at.toIso8601String()} ${log.level.name} $source${log.message}',
          );
        } catch (_) {}
      }
    });
    _connRetentionSub ??= onConnEvent.listen((c) {
      _connRing.add(c);
      _trimRing(_connRing, _maxConnEvents);
    });
  }

  VpnStatusUpdate get status => VpnStatusChannel.instance.value;

  GlitchVpnCoreConfig _config = const GlitchVpnCoreConfig();

  GlitchVpnCoreConfig get config => _config;

  void configure({
    int? logLevel,
    String? dnsAddress,
    int? tunMtu,
    int? tunUdpTimeoutSeconds,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
  }) {
    _config = GlitchVpnCoreConfig(
      logLevel: logLevel ?? _config.logLevel,
      dnsAddress: dnsAddress ?? _config.dnsAddress,
      tunMtu: tunMtu ?? _config.tunMtu,
      tunUdpTimeoutSeconds:
          tunUdpTimeoutSeconds ?? _config.tunUdpTimeoutSeconds,
      splitTunnelingType: splitTunnelingType ?? _config.splitTunnelingType,
      splitTunnelingApps: splitTunnelingApps ?? _config.splitTunnelingApps,
    );
  }

  static bool _handlerInstalled = false;
  static String? _activeTunnel;
  static Future<void>? _ffiInitialization;
  static bool _coreUsesService = false;
  static bool _proxySession = false;
  static Future<void> Function(VpnDisconnectSource)?
  _onDisconnectPressedHandler;

  static String _activeProxyUser = '';
  static String _activeProxyPass = '';

  /// Active proxy-mode SOCKS creds, or null. Random unless [proxyUser]/[proxyPass] set.
  ({String user, String pass})? get proxyCredentials => _activeProxyUser.isEmpty
      ? null
      : (user: _activeProxyUser, pass: _activeProxyPass);

  (String, String) _resolveProxyCreds(String? user, String? pass) {
    final u = (user != null && user.trim().isNotEmpty)
        ? user.trim()
        : 'glitch-${_randomCred(6)}';
    final p = (pass != null && pass.trim().isNotEmpty)
        ? pass.trim()
        : _randomCred(24);
    _activeProxyUser = u;
    _activeProxyPass = p;
    return (u, p);
  }

  static const _credAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  static String _randomCred(int n) {
    final r = Random.secure();
    return String.fromCharCodes(
      List.generate(
        n,
        (_) => _credAlphabet.codeUnitAt(r.nextInt(_credAlphabet.length)),
      ),
    );
  }

  /// Android: [handler] runs when the system starts the service with no app
  /// session behind it — always-on, boot after unlock, a replaced package, a
  /// restart after a proxy session's process died, or a quick action of the
  /// app's native code. It runs after [initialize], in the UI's
  /// isolate when one is up and otherwise in a fresh background isolate with
  /// none of the UI's state: it calls [configure] and
  /// [registerDisconnectPressedHandler] itself if it needs them. It awaits
  /// [connect] (with the last selection, say); a handler that returns with no
  /// engine running declines the start, and the service stops. [handler] must
  /// be a top-level or static function marked `@pragma('vm:entry-point')`.
  /// Null unregisters. Registration persists across launches; with none, a
  /// system start stops at once. A quick action over a session that is being
  /// disconnected waits for its end. Boot, update, restart and a quick action may
  /// connect a tunnel or a proxy. For [VpnSystemStart.alwaysOn], connect a tunnel or return to
  /// decline if the app's chosen mode is proxy.
  static Future<void> registerSystemStartHandler(
    Future<void> Function(VpnSystemStart start)? handler,
  ) async {
    if (!Platform.isAndroid) return;
    final int? handle;
    if (handler == null) {
      handle = null;
    } else {
      handle = PluginUtilities.getCallbackHandle(handler)?.toRawHandle();
      if (handle == null) {
        throw ArgumentError.value(
          handler,
          'handler',
          'must be a top-level or static function',
        );
      }
    }
    await _ch.invokeMethod('registerSystemStartHandler', {'handle': handle});
  }

  /// Enables or disables the boot and package-replace receivers together.
  /// Off Android there are none, so this does nothing. The receivers stay
  /// disabled until an app turns them on. On Android a failure throws.
  static Future<void> setStartWithSystem(bool enabled) async {
    if (!Platform.isAndroid) return;
    await _ch.invokeMethod('setStartWithSystem', {'enabled': enabled});
  }

  /// Whether boot and package-replace starts are enabled. Off Android, false.
  /// A failed read is false.
  static Future<bool> startWithSystem() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('startWithSystem') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Android's always-on setting for this app, read from the running tunnel
  /// service: null when no tunnel runs, below Android 10, or off Android.
  static Future<VpnAlwaysOn?> alwaysOn() async {
    if (!Platform.isAndroid) return null;
    try {
      return VpnAlwaysOn.tryParse(await _ch.invokeMethod('alwaysOn'));
    } catch (_) {
      return null;
    }
  }

  /// The session the Android foreground service holds, including while
  /// connecting or disconnecting. Can be read after reattaching. Returns
  /// null off Android, while no session is held, or if the read fails.
  static Future<VpnSessionKind?> sessionKind() async {
    if (!_isAndroid) return null;
    try {
      return switch (await _ch.invokeMethod<String>('sessionKind')) {
        'tunnel' => VpnSessionKind.tunnel,
        'proxy' => VpnSessionKind.proxy,
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  static final _androidNetworkBlocked = const EventChannel(
    'glitch_vpn_core/network_blocked',
  ).receiveBroadcastStream().where((value) => value is bool).cast<bool>();
  static final _unblockedNetwork = Stream<bool>.multi((events) {
    events.add(false);
    events.close();
  }, isBroadcast: true);

  /// Whether Android blocks this app's access to its default network.
  /// Android 10 and later report the state through the network callback
  /// while there are listeners. Earlier Android versions and other platforms
  /// report false once per observation.
  static Stream<bool> get onNetworkBlocked =>
      _isAndroid ? _androidNetworkBlocked : _unblockedNetwork;

  // An unknown reason is treated as always-on: the handler must not throw
  // on a reason this version does not name, or the service stays up with
  // no decision.
  static VpnSystemStart _systemStartFromReason(Object? reason) {
    switch (reason) {
      case 'restart':
        return VpnSystemStart.restart;
      case 'boot':
        return VpnSystemStart.boot;
      case 'update':
        return VpnSystemStart.update;
      case 'quickAction':
        return VpnSystemStart.quickAction;
      default:
        return VpnSystemStart.alwaysOn;
    }
  }

  // An unknown source is the notification's Disconnect. A name this version
  // does not know must not look like another VPN app taking the tunnel.
  static VpnDisconnectSource _disconnectSourceFrom(Object? raw) {
    switch (raw) {
      case 'revoked':
        return VpnDisconnectSource.revoked;
      case 'takenOver':
        return VpnDisconnectSource.takenOver;
      default:
        return VpnDisconnectSource.notification;
    }
  }

  static final _systemStartAttemptKey = Object();
  static int? get _systemStartAttempt =>
      Zone.current[_systemStartAttemptKey] as int?;
  static const _systemStartCancelled = 'SYSTEM_START_CANCELLED';

  static Future<void> _checkSystemStart() async {
    final attempt = _systemStartAttempt;
    if (attempt != null) {
      await _ch.invokeMethod<void>('checkSystemStart', attempt);
    }
  }

  /// Whether the Android system start whose handler asks still stands: false
  /// once a Disconnect or another VPN has cancelled it, or its session is over.
  /// True outside such a handler and on the other platforms.
  ///
  /// A handler asks after it has prepared, before it stores anything that says
  /// a session is wanted: [connect] refuses a cancelled start with
  /// `SYSTEM_START_CANCELLED`, but only after that. The answer holds for the
  /// moment it is given, so store without another wait in between.
  static Future<bool> systemStartStands() async {
    try {
      await _checkSystemStart();
      return true;
    } on PlatformException catch (e) {
      if (e.code != _systemStartCancelled) rethrow;
      return false;
    }
  }

  // Runs the handler the app registered; a start it leaves without a running
  // engine is declined, so the service does not stay up on its own.
  static Future<void> _runSystemStart([int? attempt]) async {
    final initializeEngine = debugSystemStartInitialize ?? initialize;
    final engineRunning = debugSystemStartEngineRunning ?? isRunning;
    Map<Object?, Object?>? info;
    try {
      info = await _ch.invokeMapMethod<Object?, Object?>(
        'systemStart',
        attempt,
      );
    } catch (_) {}
    if (attempt != null && info?['reason'] == null) return;
    final handle = info?['handle'];
    final handler = handle is int
        ? PluginUtilities.getCallbackFromHandle(
            CallbackHandle.fromRawHandle(handle),
          )
        : null;
    final start = _systemStartFromReason(info?['reason']);
    var cancelled = false;
    if (handler is Future<void> Function(VpnSystemStart)) {
      try {
        await initializeEngine();
        await runZoned(
          () => handler(start),
          zoneValues: {_systemStartAttemptKey: attempt},
        );
      } on PlatformException catch (e) {
        cancelled = e.code == _systemStartCancelled;
        if (!cancelled) {
          debugPrint(
            'GlitchVpnCore: system-start handler failed: ${e.runtimeType}',
          );
        }
      } catch (e) {
        debugPrint(
          'GlitchVpnCore: system-start handler failed: ${e.runtimeType}',
        );
      }
    }
    if (cancelled) return;
    var running = false;
    try {
      running = engineRunning();
    } catch (_) {}
    if (!running) {
      try {
        await _ch.invokeMethod('declineSystemStart', attempt);
      } catch (_) {}
    }
  }

  static Future<void> _runNativeSystemStart(int attempt) async {
    try {
      await _runSystemStart(attempt);
    } finally {
      await _reportSystemStartDone('systemStartDone', attempt);
    }
  }

  static Future<void> _reportSystemStartDone(String method, int attempt) async {
    try {
      await _ch.invokeMethod<void>(method, attempt);
    } catch (_) {}
  }

  /// Stand-ins for [initialize] and [isRunning] so the system-start path runs
  /// without the native library.
  @visibleForTesting
  static Future<void> Function()? debugSystemStartInitialize;

  @visibleForTesting
  static bool Function()? debugSystemStartEngineRunning;

  @visibleForTesting
  static Future<void> debugRunSystemStart([int? attempt]) =>
      _runSystemStart(attempt);

  /// Notification Disconnect, and Android revoking a tunnel. [handler] is told
  /// which, as a [VpnDisconnectSource]. A revoke is delivered within two
  /// seconds, once it is clear whether a VPN network is the default. It runs
  /// in the isolate that registered it. A stored handler is a top-level or
  /// static function marked
  /// `@pragma('vm:entry-point')`. That runs when no isolate is up, and in a
  /// system-start isolate that registered none. Without the pragma a release
  /// build finds nothing and disconnects on its own. Registering a closure
  /// clears a stored handle; the closure runs only in that isolate. Null
  /// clears the stored handle. The handler should disconnect. If it returns
  /// with the session still up, throws, or runs longer than 8 seconds, the
  /// plugin disconnects itself.
  static Future<void> registerDisconnectPressedHandler(
    Future<void> Function(VpnDisconnectSource source)? handler,
  ) async {
    _onDisconnectPressedHandler = handler;
    if (!Platform.isAndroid && !debugPersistDisconnectHandler) return;
    final int? handle = handler == null
        ? null
        : PluginUtilities.getCallbackHandle(handler)?.toRawHandle();
    await _ch.invokeMethod('registerDisconnectPressedHandler', {
      'handle': handle,
    });
  }

  /// Desktop tests set this so [registerDisconnectPressedHandler] writes the
  /// handle the Android service would keep.
  @visibleForTesting
  static bool debugPersistDisconnectHandler = false;

  // Shorter than the service's 30 s backstop, so the fallback still runs
  // on a live engine. The engine stays until the entry reports done.
  static const _disconnectHandlerLimit = Duration(seconds: 8);

  /// Tests shorten the wait so a hanging handler does not hold the suite.
  @visibleForTesting
  static Duration? debugDisconnectHandlerLimit;

  // The status channel starts at disconnected, and [disconnect] treats that
  // as already done. initialize() reads the live engine first, so a handler
  // that then disconnects actually stops it.
  static Future<void> _runBackgroundDisconnect({
    int? cancelledSystemStart,
    int? session,
  }) async {
    if (session != null) {
      _serviceSession = session;
      _endsNamedSessionOnly = true;
    }
    final initializeEngine = debugBackgroundDisconnectInitialize ?? initialize;
    try {
      await initializeEngine();
    } catch (_) {}
    final handler = await _storedDisconnectPressedHandler();
    final source = await _readDisconnectSource(session);
    if (source == null) return;
    await _finishDisconnect(
      handler,
      source,
      cancelledSystemStart: cancelledSystemStart,
    );
  }

  // How the handler ended does not decide the stop. A return that left the
  // session up, a throw, and a timeout all disconnect, unless a stop is
  // already in progress.
  static Future<void> _finishDisconnect(
    Future<void> Function(VpnDisconnectSource)? handler,
    VpnDisconnectSource source, {
    int? cancelledSystemStart,
  }) async {
    if (handler != null) {
      try {
        await runZoned(
          () => handler(source),
          zoneValues: {_systemStartAttemptKey: ?cancelledSystemStart},
        ).timeout(debugDisconnectHandlerLimit ?? _disconnectHandlerLimit);
      } on TimeoutException {
        debugPrint('GlitchVpnCore: disconnect handler timed out');
      } catch (e) {
        debugPrint(
          'GlitchVpnCore: disconnect handler failed: ${e.runtimeType}',
        );
      }
    }
    if (cancelledSystemStart != null) return;
    if (_disconnectInProgress() && !await _endedSessionIsHeld()) return;
    try {
      await (debugBackgroundDisconnect ?? instance.disconnect)();
    } catch (_) {}
  }

  static bool _disconnectInProgress() {
    final status = VpnStatusChannel.instance.value.status;
    return status == VpnStatus.disconnecting ||
        status == VpnStatus.disconnected;
  }

  // With no engine behind it, the session this isolate was started to end reads
  // as disconnected while the service still holds it.
  static Future<bool> _endedSessionIsHeld() async {
    final session = _endsNamedSessionOnly ? _serviceSession : null;
    return session != null &&
        VpnStatusChannel.instance.value.status == VpnStatus.disconnected &&
        await _serviceHolds(session) != false;
  }

  // Null when the service did not answer.
  static Future<bool?> _serviceHolds(int session) async {
    try {
      return await _ch.invokeMethod<bool>('holdsSession', session);
    } catch (_) {
      return null;
    }
  }

  static Future<Future<void> Function(VpnDisconnectSource)?>
  _storedDisconnectPressedHandler() async {
    final Object? handle;
    try {
      handle = await _ch.invokeMethod('disconnectPressedHandler');
    } catch (_) {
      return null;
    }
    if (handle is! int) return null;
    try {
      final callback = PluginUtilities.getCallbackFromHandle(
        CallbackHandle.fromRawHandle(handle),
      );
      if (callback is Future<void> Function(VpnDisconnectSource)) {
        return callback;
      }
    } catch (_) {}
    return null;
  }

  // Null when [session] is over and another has begun: the handler would write
  // over what the app has recorded of that one. A failed read is the
  // notification's Disconnect, and the handler still runs.
  static Future<VpnDisconnectSource?> _readDisconnectSource(
    int? session,
  ) async {
    try {
      final source = await _ch.invokeMethod('disconnectPressedSource', session);
      return source == 'over' ? null : _disconnectSourceFrom(source);
    } catch (_) {
      return VpnDisconnectSource.notification;
    }
  }

  /// Stand-ins for [initialize] and [disconnect] so the headless path runs
  /// without the native library. Null calls the real function.
  @visibleForTesting
  static Future<void> Function()? debugBackgroundDisconnectInitialize;

  @visibleForTesting
  static Future<void> Function()? debugBackgroundDisconnect;

  @visibleForTesting
  static Future<void> debugRunBackgroundDisconnect([
    int? cancelledSystemStart,
    int? session,
  ]) => _runBackgroundDisconnect(
    cancelledSystemStart: cancelledSystemStart,
    session: session,
  );

  static Future<void> _reportHeadlessDisconnectDone() async {
    try {
      await _ch.invokeMethod('headlessDisconnectDone');
    } catch (_) {}
  }

  /// A system-start isolate has no handler of its own. Tests drop the one
  /// this isolate registered so [onDisconnectPressed] reads the stored handle.
  @visibleForTesting
  static void debugForgetLocalDisconnectHandler() {
    _onDisconnectPressedHandler = null;
  }

  /// Preload native lib off the UI isolate.
  static Future<void> preloadNativeLibrary() async {
    try {
      await GlitchVpnCoreFfi.preloadInBackground();
    } catch (e) {
      debugPrint('GlitchVpnCore: preloadNativeLibrary failed: $e');
    }
  }

  /// Windows MSI service present.
  static Future<bool> isServiceAvailable() => _isWindowsCoreServiceAvailable();

  /// Re-register after UI restore / process death, and tell the hotspot the
  /// core may be a new one.
  static void _attachCoreEvents() {
    (debugRegisterStatus ?? _statusPort.open)(_onCoreEvent);
    VpnHotspotChannel.instance.coreReattached();
  }

  /// Stand-ins for the native registration and reclaim of the core's events,
  /// so the wiring that follows them runs without the native library.
  @visibleForTesting
  static void Function(void Function(int, String))? debugRegisterStatus;

  /// Stands in for the port the native registration opens.
  @visibleForTesting
  static CoreStatusPort? debugStatusPort;

  static CoreStatusPort get _statusPort =>
      debugStatusPort ?? GlitchVpnCoreFfi.instance.statusPort;

  @visibleForTesting
  static void Function()? debugReclaimStatus;

  @visibleForTesting
  static void debugAttachCoreEvents() => _attachCoreEvents();

  @visibleForTesting
  static Future<void> debugOnCoreEvent(int code, Object? msg) =>
      _onCoreEvent(code, msg);

  @visibleForTesting
  static Future<void> debugOnNativeCall(MethodCall call) => _onNativeCall(call);

  /// Idempotent. Call on UI restore. The first successful core initialization
  /// decides whether the Windows service may be used. Pass [useWindowsService]
  /// as `false` to run the core in-process on Windows, as debug builds always do.
  static Future<void> initialize({bool useWindowsService = true}) async {
    final initialization = _ffiInitialization ??= _initializeFfi(
      useWindowsService,
    );
    try {
      await initialization;
    } catch (_) {
      if (identical(_ffiInitialization, initialization)) {
        _ffiInitialization = null;
      }
      rethrow;
    }

    _installNativeHandler();

    _attachCoreEvents();

    instance._startLogRetention();
    if (_isAndroid && debugRegisterStatus == null) {
      // Read later, it would overwrite what the core has said since.
      await _statusPort.beforeEvents(_readRunningEngine);
    } else {
      _readRunningEngine();
    }
  }

  static void _readRunningEngine() {
    if (_replacing || (_sessionChanges.isNotEmpty && _sessionHeld)) return;

    try {
      final active =
          (debugActiveEngine ?? GlitchVpnCoreFfi.instance.activeEngine)();
      if (active.isNotEmpty) {
        // A session change calls initialize again while this engine is the
        // one already attached. Listening again would load the library for
        // a session the plugin is already in.
        final tracked = _activeTunnel == active;
        _letEndedProxyGo();
        _activeTunnel = active;
        // An engine that is starting or stopping counts as running too. How
        // that ends is the core's to report.
        final status = VpnStatusChannel.instance.value.status;
        if (status != VpnStatus.connecting &&
            status != VpnStatus.disconnecting) {
          VpnStatusChannel.instance.emit(VpnStatus.connected);
        }
        // Android's replay starts them, and the call can wait there for the
        // stats loop on the main thread.
        if (!tracked && !_isAndroid) {
          GlitchVpnCoreFfi.instance.listenStats(1000);
        }
      } else if (!_serviceStopped && !(_sessionHeld && _sessionInService)) {
        // A service that does not answer reads as no engine too, so a session
        // it carries ends in _reconcileSession only.
        VpnStatusChannel.instance.emit(VpnStatus.disconnected);
      }
    } catch (_) {}
  }

  static void _installNativeHandler() {
    if (_handlerInstalled) return;
    _ch.setMethodCallHandler(_onNativeCall);
    _handlerInstalled = true;
  }

  @visibleForTesting
  static bool debugShouldUseWindowsService({
    required bool useWindowsService,
    required bool isDebug,
  }) => useWindowsService && !isDebug;

  /// Simulates Windows initialization without loading the native library.
  @visibleForTesting
  static ({
    bool isDebug,
    void Function(bool) setUseServiceIPC,
    Future<void> Function() initialize,
  })?
  debugWindowsInitialization;

  @visibleForTesting
  static void debugResetInitialization() {
    _ffiInitialization = null;
    _androidEngineHome = null;
    _endsNamedSessionOnly = false;
    _coreUsesService = false;
    _proxySession = false;
    _coreSettings.clear();
    _sessionChanges.clear();
    _unansweredChange = null;
    _latestChangeId = null;
    _openSessionChange = null;
    _inheritedPreviousIp = null;
    _swapInstance = null;
    _swapRevision = -1;
    _retiredInstance = null;
    _forgetMark();
    _replayPending = false;
    _sessionChangeStopped = false;
    _inheritedDeadline?.cancel();
    sessionChangeAnswerLimit = const Duration(seconds: 3);
    sessionChangeCompletionLimit = const Duration(seconds: 30);
  }

  static bool get _isWindows =>
      debugWindowsInitialization != null || Platform.isWindows;

  @visibleForTesting
  static bool debugAndroid = false;

  static bool get _isAndroid => Platform.isAndroid || debugAndroid;

  static Future<void> _initializeFfi(bool useWindowsService) async {
    final override = debugWindowsInitialization;
    final isWindows = _isWindows;
    final usesService =
        isWindows &&
        debugShouldUseWindowsService(
          useWindowsService: useWindowsService,
          isDebug: override?.isDebug ?? kDebugMode,
        );
    if (isWindows) {
      (override?.setUseServiceIPC ??
          GlitchVpnCoreFfi.instance.setUseServiceIPC)(usesService);
    }
    // Before InitializeController (reads GLITCH_PPROF_ADDR).
    const profilerAddress = String.fromEnvironment('GLITCH_PPROF_ADDR');
    if (profilerAddress.isNotEmpty) {
      GlitchVpnCoreFfi.setEnvVar('GLITCH_PPROF_ADDR', profilerAddress);
    }
    await (override?.initialize ?? GlitchVpnCoreFfi.instance.initialize)();
    if (_isAndroid) await _readAndroidEngineHome();
    _coreUsesService = usesService;
  }

  // Android has no directory the core could default to, and mihomo refuses a
  // start without a writable home. With no answer here, the core's own refusal
  // says what is missing.
  static Future<void> _readAndroidEngineHome() async {
    try {
      _androidEngineHome = await _ch.invokeMethod<String>('engineHomeDir');
    } catch (_) {}
  }

  static String? _androidEngineHome;

  // Named in the start itself, never through `xray.location.asset`: the core
  // keeps the folder of a session under way there, and one environment serves
  // every isolate of the process.
  static String _sessionFolder(String geoAssetsDir) =>
      geoAssetsDir.isEmpty ? _androidEngineHome ?? '' : geoAssetsDir;

  static bool isRunning() =>
      GlitchVpnCoreFfi.instance.activeEngine().isNotEmpty;

  static void registerStatus(void Function(int, String) cb) {
    GlitchVpnCoreFfi.instance.registerStatus(cb);
  }

  static Future<String?> getPlatformVersion() =>
      _ch.invokeMethod<String>('getPlatformVersion');

  static Future<bool> _isWindowsCoreServiceAvailable() async {
    if (!_isWindows) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('serviceAvailable');
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isAnyVpnActive() async {
    if (!Platform.isAndroid) return false;
    try {
      final result = await _ch.invokeMethod<bool>('isAnyVpnActive');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// This app's battery limit.
  ///
  /// Off Android, [VpnBatteryState.unrestricted]. Null when Android's answer
  /// is missing or not one of the three states.
  static Future<VpnBatteryState?> batteryState() async {
    if (!Platform.isAndroid) return VpnBatteryState.unrestricted;
    try {
      return VpnBatteryState.tryParse(await _ch.invokeMethod('batteryState'));
    } catch (_) {
      return null;
    }
  }

  static Future<bool> requestIgnoreBatteryOptimization() async {
    if (!Platform.isAndroid) return true;
    try {
      final result = await _ch.invokeMethod<bool>(
        'requestIgnoreBatteryOptimization',
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// True when this app may open a VPN tunnel without asking.
  ///
  /// On Android, the app op `android:activate_vpn` is allowed for this
  /// package; any other mode, a refused read's `MODE_ERRORED` included, is
  /// false. Off Android there is no such consent, so this is true. Null when
  /// the system does not know the op.
  static Future<bool?> vpnPermissionGranted() async {
    if (!Platform.isAndroid) return true;
    try {
      return parseVpnPermissionGranted(
        await _ch.invokeMethod('vpnPermissionGranted'),
      );
    } catch (_) {
      return null;
    }
  }

  /// Null unless [raw] is a bool.
  @visibleForTesting
  static bool? parseVpnPermissionGranted(Object? raw) =>
      raw is bool ? raw : null;

  /// Shows Android's VPN consent dialog.
  ///
  /// [VpnConsentAnswer.granted] when it is accepted or already held.
  /// [VpnConsentAnswer.refused] when the user cancels, when no activity is
  /// attached or it closes before the answer, when the answer is not one of
  /// the three, or when the call fails. A second call is
  /// [VpnConsentAnswer.refused] only while a dialog this method opened is
  /// still up; the first call still receives that dialog's result. A consent dialog [connect] opened does not refuse this
  /// call.
  /// [VpnConsentAnswer.closedAtOnce] when Android closes the dialog at once.
  /// Off Android, [VpnConsentAnswer.granted].
  static Future<VpnConsentAnswer> requestVpnPermission() async {
    if (!Platform.isAndroid) return VpnConsentAnswer.granted;
    try {
      return parseVpnConsentAnswer(
        await _ch.invokeMethod('requestVpnPermission'),
      );
    } catch (_) {
      return VpnConsentAnswer.refused;
    }
  }

  /// [VpnConsentAnswer.refused] unless [raw] is `granted`, `refused` or
  /// `closedAtOnce`.
  @visibleForTesting
  static VpnConsentAnswer parseVpnConsentAnswer(Object? raw) =>
      VpnConsentAnswer.tryParse(raw) ?? VpnConsentAnswer.refused;

  static Future<bool> isAdmin() async {
    if (!_isWindows) return true;
    final ok = await _ch.invokeMethod<bool>('checkAdmin');
    return ok ?? false;
  }

  /// True when elevation launched a new process (this one will exit).
  static Future<bool> requestAdmin() async {
    if (!_isWindows) return true;
    final launched = await _ch.invokeMethod<bool>('requestAdmin');
    return launched ?? false;
  }

  /// False if UAC was triggered and this process is about to exit.
  static Future<bool> ensureAdmin() async {
    if (!_isWindows) return true;

    // In-process cores need elevation even when the service is installed.
    if (_coreUsesService && await _isWindowsCoreServiceAvailable()) {
      return true;
    }

    final admin = await isAdmin();
    if (admin) return true;
    await requestAdmin();
    // If requestAdmin launched an elevated process, this one exits shortly.
    return false;
  }

  /// Android 13+ POST_NOTIFICATIONS. false = prompt shown (VPN connects anyway).
  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _ch.invokeMethod<bool>('requestNotificationPermission') ??
          true;
    } catch (_) {
      return true;
    }
  }

  // The core's tunnel network. The resolver is the next address, not the
  // interface's own, and outside the private ranges: Android's automatic
  // Private DNS then falls back to plain DNS, which the tunnel answers.
  static const _tunAddressV4 = '198.18.0.1/30';
  static const _tunAddressV6 = 'fdfe:dcba:9876::1/126';
  static const _tunResolverV4 = '198.18.0.2';
  static const _tunResolverV6 = 'fdfe:dcba:9876::2';

  /// The TUN's addresses, routes and resolvers on Android. IPv6 is routed
  /// into the tunnel when the tunnel has a v6 address and [disableIPv6] is
  /// off; otherwise Android blocks it, so it never leaks around the tunnel.
  /// The advertised resolver has a route of its own. Prefer IPv4 when
  /// available, since it answers both A and AAAA queries.
  @visibleForTesting
  static ({
    List<String> addresses,
    List<String> routes,
    List<String> dnsServers,
  })
  debugTunnelFamilies(List<String> addresses, {required bool disableIPv6}) {
    bool isV6(String a) => a.contains(':');
    final kept = [
      for (final a in addresses)
        if (!disableIPv6 || !isV6(a)) a,
    ];
    final v4 = kept.any((a) => !isV6(a));
    final v6 = kept.any(isV6);
    final useV6Resolver = v6 && !v4;
    return (
      addresses: kept,
      routes: [
        if (v4) '0.0.0.0/0',
        if (v4) '$_tunResolverV4/32',
        if (v6) '::/0',
        if (useV6Resolver) '$_tunResolverV6/128',
      ],
      dnsServers: [if (v4) _tunResolverV4, if (useV6Resolver) _tunResolverV6],
    );
  }

  static _TunnelSpec _tunnelSpec({
    required bool disableIPv6,
    required int mtu,
    required SplitTunnelingType splitType,
    required List<String> apps,
  }) {
    final tunnel = debugTunnelFamilies(const [
      _tunAddressV4,
      _tunAddressV6,
    ], disableIPv6: disableIPv6);
    return _TunnelSpec(
      addresses: tunnel.addresses,
      routes: tunnel.routes,
      dns: tunnel.dnsServers,
      mtu: mtu,
      splitType: splitType.name,
      apps: apps,
    );
  }

  static Future<bool> _armSessionGuard(String id, _TunnelSpec wanted) async {
    try {
      return await _ch.invokeMethod<bool>('armSessionGuard', {
            'swapId': id,
            'addresses': wanted.addresses,
            'routes': wanted.routes,
            'dns': wanted.dns,
            'mtu': wanted.mtu,
            'splitType': wanted.splitType,
            'splitApps': wanted.apps,
          }) ==
          true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _dropSessionGuard(String id) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<void>('dropSessionGuard', {'swapId': id});
    } catch (_) {}
  }

  static Future<int?> _openServiceSession(
    String method,
    Map<String, Object?> args,
  ) async {
    try {
      final opened = await _ch.invokeMapMethod<String, Object?>(method, {
        ...args,
        'systemStartAttempt': ?_systemStartAttempt,
        if (_disconnectsAsked != 0) 'disconnectAsked': true,
      });
      _serviceSession = opened?['session'] as int?;
      return opened?['fd'] as int?;
    } on Object catch (e) {
      _emitAndroidStartRefusal(method, e);
      rethrow;
    }
  }

  // By this name the core tells the service that its session is over.
  static Map<String, String> _withServiceSession(Map<String, String> opts) => {
    ...opts,
    'platformSession': ?_serviceSession?.toString(),
  };

  static Future<int> _prepareTunnel(Map<String, Object?> args) async {
    final fd = await _openServiceSession('prepareTunnel', {
      ...args,
      // An engine still stopping reads the held interface, so the next one
      // cannot take it over.
      'engineEnded': !_stopReportOwed && !_replacedTunOpen,
    });
    if (fd == null || fd == -1) {
      throw _refuse('PREPARE_TUNNEL_FAILED', 'prepareTunnel failed');
    }
    return fd;
  }

  static void _emitAndroidStartRefusal(String method, Object error) {
    final code = error is PlatformException ? error.code : error.runtimeType;
    if (code == _systemStartCancelled) {
      VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    } else {
      VpnStatusChannel.instance.emit(
        VpnStatus.error,
        reason: '$method error: $code',
      );
    }
  }

  /// Finalizes the Android foreground service for either session kind.
  /// Use [disconnect] to stop the engine and finalize its service.
  static Future<void> stopTunnel() =>
      _ch.invokeMethod('stopTunnel', {'session': ?_serviceSession});

  static Future<void> _stopSessionSilently() async {
    _activeProxyUser = '';
    _activeProxyPass = '';
    try {
      await stopTunnel();
    } catch (_) {}
  }

  // For an end the core has reported: it tells Android's service itself.
  static Future<void> _releaseEndedSession() async {
    if (!_isAndroid) return _stopSessionSilently();
    _activeProxyUser = '';
    _activeProxyPass = '';
  }

  static Future<void> _startProxyService(
    VpnNotificationTexts notification,
  ) async {
    try {
      await _openServiceSession('startProxySession', {
        'notification': notification.toMap(),
      });
    } on Object {
      _activeProxyUser = '';
      _activeProxyPass = '';
      rethrow;
    }
  }

  /// Android only. A null argument keeps what the notification shows;
  /// [texts] replaces the words [connect] was given (a change of language).
  /// [countryLine] heads the connected notification, above the traffic
  /// counter the plugin keeps itself.
  Future<void> updateNotification({
    VpnNotificationTexts? texts,
    String? countryLine,
  }) async {
    if (!Platform.isAndroid) return;
    await _ch.invokeMethod('updateNotification', {
      'notification': ?texts?.toMap(),
      'countryLine': ?countryLine,
    });
  }

  // Best-effort: the notification follows the session, it never decides it.
  static Future<void> _showNotificationPhase(
    String phase, {
    int? swapRevision,
    bool? clearCountry,
  }) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod('showNotificationPhase', {
        'phase': phase,
        'session': ?_serviceSession,
        'swapRevision': ?swapRevision,
        'clearCountry': ?clearCountry,
      });
    } catch (_) {}
  }

  static const _replaceCancelled = 'REPLACE_CANCELLED';

  /// Stops the running engine before the Android service establishes a fresh
  /// interface. The service stays in the foreground.
  static Future<void> _stopReplacedEngine() async {
    _replacing = true;
    _replacedTunOpen = false;
    _cancelSessionChanges();
    _showStarting();
    _resetSessionChannels();
    await _showNotificationPhase('replacing');
    if (_sessionInService) await _holdTraffic();

    final stopped = _replacedStop = Completer<void>();
    // Once only: the core takes a second stop for a disconnect, and ends the
    // hold with it.
    if (await _askEngineStop()) {
      await stopped.future.timeout(
        stopReportLimit,
        onTimeout: () => _stopReportOwed = true,
      );
      // A start the stop caught can fail after the stop has reported. The core
      // counts its engine as running until that failure is on its way here.
      for (var i = 0; i < 50 && _runningEngine().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      _stopReportOwed |= _runningEngine().isNotEmpty;
    }
    _replacedStop = null;
    _activeTunnel = null;
    _giveUpReplaceIfDisconnectAsked();
  }

  static void _giveUpReplaceIfDisconnectAsked() {
    if (_disconnectsAsked == 0) return;
    throw PlatformException(
      code: _replaceCancelled,
      message: 'disconnect() during the replace',
    );
  }

  /// Has the Windows service hold the traffic outside the tunnel until the next
  /// session is up, by the traffic block's rules. Any answer but `applied`
  /// holds nothing, an older core's among them, and the replace goes on. The
  /// local networks stay reachable: a hold counts only while the block is off,
  /// and then nothing else keeps them from the person, whatever the block was
  /// last set to.
  static Future<void> _holdTraffic() async {
    try {
      _trafficHeld =
          await _askTrafficBlock('{"holdSeconds":30,"localNetworks":true}') ==
          TrafficBlockResult.applied;
    } catch (_) {}
  }

  /// For a replace that gives up before its engine's start.
  static Future<void> _letTrafficGo() async {
    _trafficHeld = false;
    try {
      await _askTrafficBlock('{"holdSeconds":0}');
    } catch (_) {}
  }

  static void _endReplacedStop() {
    final stop = _replacedStop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  static const _swapFailed = 'SWAP_FAILED';
  static const _swapRestoreFailed = 'SWAP_RESTORE_FAILED';
  static const _swapSuperseded = 'SWAP_SUPERSEDED';
  static const _swapUnanswered = 'SWAP_UNANSWERED';

  /// How long a change the service did not answer is given to send its 510.
  @visibleForTesting
  static Duration sessionChangeAnswerLimit = const Duration(seconds: 3);

  /// How long a change the core answered is given to send its final 510.
  @visibleForTesting
  static Duration sessionChangeCompletionLimit = const Duration(seconds: 30);

  static final _sessionChanges = <String, _SessionChange>{};
  static VpnSessionChange? _openSessionChange;
  static VpnExternalIp? _inheritedPreviousIp;
  static _SessionChange? _unansweredChange;
  static String? _latestChangeId;
  static String? _swapInstance;
  static String? _retiredInstance;
  static int _swapRevision = -1;
  static const _androidTerminalSwapStatus = '{"androidTerminalSwap":true}';
  static bool _sessionChangeStopped = false;
  static bool _replayPending = false;
  static Timer? _inheritedDeadline;
  static final _swapRandom = Random.secure();

  static PlatformException _swapNotPossible() => PlatformException(
    code: 'SWAP_NOT_POSSIBLE',
    message: 'the session cannot be changed in place',
  );

  /// Throws unless the session of [mark] runs and no [disconnect] waits. A
  /// change that is open and not heard of yet is the core's to refuse.
  static void _checkStillRuns(VpnSessionMark mark) {
    if (instance.sessionMark != mark || _disconnectsAsked != 0) {
      throw _swapNotPossible();
    }
  }

  // `swapOf` of the last 510 or 511, which the core sends only while that
  // session can be changed in place.
  static VpnSessionMark? _mark;
  static final _markListenable = _SessionMarkListenable();

  static void _forgetMark() {
    _mark = null;
    _markListenable.update();
  }

  static bool _isOfAnotherCore(String instance) =>
      instance == _retiredInstance ||
      (_swapInstance != null && instance != _swapInstance);

  /// Reads the mark of the 510 or 511 [raw], ahead of its handler.
  static void _hearMark(String raw, String instance, int revision) {
    _letEndedProxyGo();
    // The Windows service can tell of its own session while a proxy runs here.
    if (_proxySession) return;
    if (_isOfAnotherCore(instance) || revision < _swapRevision) return;
    final swapOf = (jsonDecode(raw) as Map)['swapOf'];
    _mark = swapOf is String ? VpnSessionMark(swapOf) : null;
  }

  /// Null means the caller must replace the session with a stop and start.
  static Future<_SessionChange?> _trySessionChange({
    required String engine,
    required VpnSessionMark? inPlaceOf,
    required Set<String>? mayLack,
    required bool proxy,
    required _TunnelSpec wanted,
    required Future<int> Function(String id) ask,
  }) async {
    if (proxy || _proxySession) return null;
    final features = (await _capabilities()).features;
    if (!features.contains('sessionSwapId') ||
        (mayLack != null && !features.contains('sessionSwapMayLack')) ||
        (_isAndroid && !features.contains('androidSessionGuard'))) {
      return null;
    }
    if (inPlaceOf != null) {
      if (_sessionInService && !await _isWindowsCoreServiceAvailable()) {
        return null;
      }
      _checkStillRuns(inPlaceOf);
    }
    _giveUpReplaceIfDisconnectAsked();
    final id = base64Url.encode(
      List.generate(15, (_) => _swapRandom.nextInt(256)),
    );
    if (_isAndroid && !await _armSessionGuard(id, wanted)) return null;
    try {
      if (inPlaceOf != null) _checkStillRuns(inPlaceOf);
      _giveUpReplaceIfDisconnectAsked();
    } catch (_) {
      unawaited(_dropSessionGuard(id));
      rethrow;
    }
    final change = _SessionChange(id, engine);
    _sessionChangeStopped = false;
    _sessionChanges[id] = change;
    final int result;
    try {
      result = await ask(id);
    } catch (_) {
      _sessionChanges.remove(id);
      unawaited(_dropSessionGuard(id));
      if (inPlaceOf != null) throw _swapNotPossible();
      rethrow;
    }
    final accepted =
        result == 0 ||
        result == 1 ||
        result == GlitchVpnCoreFfi.serviceUnavailable;
    if (accepted && !_sessionChangeStopped) {
      _unansweredChange = null;
      _latestChangeId = id;
    }
    // An end of the session meanwhile completes a change the core never took.
    final neverTaken = inPlaceOf != null && !accepted;
    if (change.done.isCompleted && !neverTaken) return change;
    if (accepted) {
      change.serviceUnanswered = result == GlitchVpnCoreFfi.serviceUnavailable;
      return change;
    }
    _sessionChanges.remove(id);
    unawaited(_dropSessionGuard(id));
    if (result == GlitchVpnCoreFfi.sessionChangeReplace || inPlaceOf != null) {
      return null;
    }
    throw PlatformException(
      code: '${engine.toUpperCase()}_START_FAILED',
      message: 'EngineStart($engine)=$result',
    );
  }

  static void _requestSessionReplay() {
    _replayPending = true;
    try {
      (debugReclaimStatus ?? _statusPort.offerAgain)();
    } catch (_) {}
  }

  static Future<void> _finishSessionChange(_SessionChange change) async {
    if (!change.serviceUnanswered && !change.done.isCompleted) {
      await change.done.future.timeout(
        sessionChangeCompletionLimit,
        onTimeout: () {},
      );
    }
    if (!change.done.isCompleted) {
      _requestSessionReplay();
      final limit = sessionChangeAnswerLimit < sessionChangeCompletionLimit
          ? sessionChangeAnswerLimit
          : sessionChangeCompletionLimit;
      await change.done.future.timeout(
        limit,
        onTimeout: () {
          if (_sessionChanges.remove(change.id) == null) return;
          if (_latestChangeId == change.id) _unansweredChange = change;
          if (_openSessionChange?.id == change.id) _clearSwitching();
          change.unanswered = true;
          change.done.complete();
        },
      );
    }
    if (change.unanswered) {
      throw PlatformException(
        code: _swapUnanswered,
        message: 'the core did not report the end of the change',
        details: change.id,
      );
    }
    if (change.serviceGone) {
      throw PlatformException(
        code: 'SERVICE_NOT_RUNNING',
        message: _serviceStoppedReason,
      );
    }
    if (change.cancelled) {
      final status = VpnStatusChannel.instance.value.status;
      if (status == VpnStatus.disconnecting ||
          status == VpnStatus.disconnected ||
          _disconnectsAsked > 0) {
        throw PlatformException(
          code: _replaceCancelled,
          message: 'disconnect() during the replace',
        );
      }
      throw PlatformException(
        code: _swapSuperseded,
        message: 'another change took its place',
      );
    }
    if (change.superseded) {
      throw PlatformException(
        code: _swapSuperseded,
        message: 'another change took its place',
      );
    }
    final failure = change.failureText;
    if (failure != null) {
      await change.cleanup;
      throw PlatformException(
        code: change.interfaceRejected
            ? 'SWAP_INTERFACE_CHANGED'
            : change.cleanup != null
            ? _swapRestoreFailed
            : change.losesRules
            ? 'SWAP_LOSES_RULES'
            : _swapFailed,
        message: failure,
      );
    }
  }

  static void _cancelSessionChanges({
    bool serviceGone = false,
    String? failureText,
    Future<void>? cleanup,
    bool interfaceRejected = false,
  }) {
    _sessionChangeStopped = true;
    _unansweredChange = null;
    _latestChangeId = null;
    if (_openSessionChange != null) _clearSwitching();
    _replayPending = false;
    for (final change in _sessionChanges.values) {
      change.cancelled = !serviceGone && failureText == null;
      change.serviceGone = serviceGone;
      change.failureText = failureText;
      change.cleanup = cleanup;
      change.interfaceRejected = interfaceRejected;
      change.done.complete();
    }
    _sessionChanges.clear();
  }

  static void _clearSwitching({VpnSessionChange? confirmed}) {
    _inheritedDeadline?.cancel();
    _openSessionChange = null;
    _inheritedPreviousIp = null;
    unawaited(
      _showNotificationPhase(
        confirmed == null ? 'switchEnded' : 'switched',
        swapRevision: confirmed?.revision,
        clearCountry: confirmed == null
            ? null
            : VpnIpChannel.instance.value == null,
      ),
    );
    final status = VpnStatusChannel.instance;
    if (status.value.switching != null) {
      status.emit(VpnStatus.connected, clearSwitching: true);
    }
  }

  static void _settleSessionChange(VpnSessionChange event) {
    final change = _sessionChanges.remove(event.id);
    if (change == null) return;
    if (_sessionChanges.isEmpty) _replayPending = false;
    switch (event) {
      case VpnSessionChangeSwitching():
        throw StateError('Cannot settle an open session change');
      case VpnSessionChangeSwitched():
        break;
      case VpnSessionChangeFailed(:final reason, :final text):
        switch (reason) {
          case VpnSessionChangeReason.superseded:
            change.superseded = true;
          case VpnSessionChangeReason.start || VpnSessionChangeReason.rules:
            change.failureText = text ?? reason.name;
            change.losesRules = reason == VpnSessionChangeReason.rules;
          case VpnSessionChangeReason.restore ||
              VpnSessionChangeReason.interface:
            throw StateError('Terminal failures end the session');
        }
    }
    change.done.complete();
  }

  static Future<void> _failSession(
    String reason, {
    bool interfaceRejected = false,
    bool endedByCore = false,
  }) async {
    _clearStopPending();
    _activeTunnel = null;
    VpnStatusChannel.instance.emit(VpnStatus.error, reason: reason);
    final cleanup = endedByCore
        ? _releaseEndedSession()
        : _stopSessionSilently();
    _cancelSessionChanges(
      failureText: reason,
      cleanup: cleanup,
      interfaceRejected: interfaceRejected,
    );
    _resetSessionChannels();
    await cleanup;
  }

  static VpnSessionChangeFailed? _terminalFailure(VpnSessionChange event) =>
      switch (event) {
        VpnSessionChangeFailed(:final reason) =>
          reason.endsSession ? event : null,
        VpnSessionChangeSwitching() || VpnSessionChangeSwitched() => null,
      };

  static Future<void> _endFailedSession(VpnSessionChangeFailed failure) {
    VpnSessionChangeChannel.instance.emit(failure);
    return _failSession(
      failure.text ?? failure.reason.name,
      interfaceRejected: switch (failure.reason) {
        VpnSessionChangeReason.interface => true,
        VpnSessionChangeReason.start ||
        VpnSessionChangeReason.rules ||
        VpnSessionChangeReason.superseded ||
        VpnSessionChangeReason.restore => false,
      },
      endedByCore: true,
    );
  }

  static Future<void> _applySessionChange(
    VpnSessionChange event, {
    bool replay = false,
  }) async {
    final opening = switch (event) {
      VpnSessionChangeSwitching() => true,
      VpnSessionChangeSwitched() || VpnSessionChangeFailed() => false,
    };
    final terminal = _terminalFailure(event);
    if (!opening && terminal == null) {
      unawaited(_dropSessionGuard(event.id));
    }
    if (_sessionChangeStopped ||
        !_sessionHeld ||
        _isOfAnotherCore(event.instance)) {
      return;
    }
    final requestedChange = _sessionChanges[event.id];
    if (requestedChange != null && requestedChange.engine != event.engine) {
      return;
    }
    final unanswered = _unansweredChange;
    final recovered = (!opening || replay) && unanswered?.id == event.id
        ? unanswered
        : null;
    if (recovered != null && recovered.engine != event.engine) return;
    final change = requestedChange ?? recovered;
    final tracked = change != null || _openSessionChange?.id == event.id;
    if (!tracked && !(opening && replay)) {
      // A reattached Android owner needs the settled snapshot to identify its session.
      if (_isAndroid &&
          terminal != null &&
          event.revision > _swapRevision &&
          !_replayPending &&
          !_replacing &&
          !_startAsked) {
        _requestSessionReplay();
      }
      // Another isolate's change. Its opening keeps its revision in a replay.
      if (!opening && terminal == null && event.revision > _swapRevision) {
        _swapInstance = event.instance;
        _swapRevision = event.revision;
      }
      return;
    }
    if (event.revision <= _swapRevision) {
      // A later request may already own the UI when an older result arrives.
      if (!opening && requestedChange != null && terminal == null) {
        _settleSessionChange(event);
      } else if (opening &&
          replay &&
          change == null &&
          event.revision == _swapRevision &&
          _openSessionChange?.id == event.id) {
        // Replay can publish the previous session's IP again before its opening.
        _inheritedPreviousIp = VpnIpChannel.instance.value;
      }
      return;
    }
    _swapInstance = event.instance;
    _swapRevision = event.revision;
    if (opening) {
      _inheritedDeadline?.cancel();
      _openSessionChange = event;
      _inheritedPreviousIp = change == null
          ? VpnIpChannel.instance.value
          : null;
      if (requestedChange == null) {
        _inheritedDeadline = Timer(sessionChangeCompletionLimit, () {
          if (_openSessionChange?.id != event.id) return;
          _clearSwitching();
          _requestSessionReplay();
        });
      }
      VpnSessionChangeChannel.instance.emit(event);
      unawaited(_showNotificationPhase('switching'));
      VpnStatusChannel.instance.emit(
        VpnStatus.connected,
        switching: event.engine,
      );
      return;
    }
    if (terminal != null) {
      await _endFailedSession(terminal);
      return;
    }
    if (change != null && identical(_unansweredChange, change)) {
      _unansweredChange = null;
      _replayPending = false;
    }
    final switched = switch (event) {
      VpnSessionChangeSwitched() => true,
      VpnSessionChangeFailed() || VpnSessionChangeSwitching() => false,
    };
    if (switched) {
      _activeTunnel = event.engine;
      final ip = VpnIpChannel.instance;
      final previousIp = change != null
          ? change.previousIp
          : _inheritedPreviousIp;
      if (!replay || identical(ip.value, previousIp)) {
        ip.reset();
      }
      final selection = VpnServerChannel.instance;
      if (identical(selection.value, change?.previousSelection)) {
        selection.reset();
      }
    }
    if (event.leftOut case final leftOut?) {
      VpnGeoListsChannel.instance.emit(leftOut);
    }
    VpnSessionChangeChannel.instance.emit(event);
    if (_openSessionChange != null || switched) {
      _clearSwitching(confirmed: switched ? event : null);
    }
    _settleSessionChange(event);
  }

  static Future<void> _applySessionSnapshot(_SessionSnapshot snapshot) async {
    if (snapshot.isLegacy) {
      if (_sessionInService && _replayPending && _swapInstance == null) {
        _replayPending = false;
        await _reconcileStop();
        await _reconcileSession(replayConnected: true);
      }
      return;
    }
    if (_isOfAnotherCore(snapshot.instance) ||
        snapshot.revision < _swapRevision) {
      return;
    }
    if (snapshot.engine.isEmpty) {
      final status = VpnStatusChannel.instance.value.status;
      final newer = snapshot.revision > _swapRevision;
      final replayPending = _replayPending;
      if (_isAndroid) {
        // Registration can replay the previous failure while a fresh tunnel
        // is being prepared. Remember it even before we own a session.
        _swapInstance = snapshot.instance;
        _swapRevision = snapshot.revision;
        _replayPending = false;
      }
      if (_replacedStop != null && replayPending) {
        _endReplacedStop();
      } else if (status == VpnStatus.disconnecting) {
        await _finalizeStuckStop();
      } else if (_sessionHeld && !_sessionChangeStopped) {
        final last = snapshot.last;
        final terminalForOwner = _isAndroid
            ? status == VpnStatus.connected &&
                  newer &&
                  !_replacing &&
                  !_startAsked
            : replayPending ||
                  _sessionChanges.containsKey(last?.id) ||
                  _openSessionChange != null;
        final terminal = last == null ? null : _terminalFailure(last);
        if (terminal != null && terminalForOwner) {
          if (!_isAndroid) {
            _swapInstance = snapshot.instance;
            _swapRevision = snapshot.revision;
          }
          await _endFailedSession(terminal);
        } else if (replayPending && _sessionInService) {
          await _endSessionOfStoppedService();
        }
      }
      return;
    }
    final recoveringService = _serviceStopped && _replayPending;
    if (recoveringService) {
      _sessionChangeStopped = false;
      VpnStatusChannel.instance.emit(VpnStatus.connected);
    }
    if (_sessionChangeStopped || !_sessionHeld || _replacing) return;
    _swapInstance = snapshot.instance;
    _replayPending = false;
    final last = snapshot.last;
    if (last != null) {
      await _applySessionChange(last, replay: true);
    }
    if (_sessionChangeStopped || snapshot.revision < _swapRevision) return;
    _activeTunnel = snapshot.engine;
    if (snapshot.leftOut case final leftOut?) {
      VpnGeoListsChannel.instance.emit(leftOut);
    }
    final open = snapshot.open;
    if (open != null) {
      await _applySessionChange(open, replay: true);
    } else if (_openSessionChange != null) {
      _clearSwitching();
    }
    _swapRevision = max(_swapRevision, snapshot.revision);
    if (recoveringService) {
      // The service's 302 and 303 were suppressed while its identity was unknown.
      _requestSessionReplay();
    }
  }

  /// Runs a start under the transition lock. One that replaces a session and
  /// ends before its own engine was asked to start ends the replaced one too:
  /// its engine has stopped, and nobody else lets its interface go.
  static Future<T> _runStart<T>(Future<T> Function() start) =>
      _withTransitionLock(() async {
        try {
          return await start();
        } on Object catch (e) {
          if (_trafficHeld) await _letTrafficGo();
          if (_replacing) await _endReplacedSession(e);
          rethrow;
        } finally {
          _replacing = false;
          _replacedStop = null;
        }
      });

  static Future<void> _endReplacedSession(Object failure) async {
    final cancelled =
        failure is PlatformException && failure.code == _replaceCancelled;
    // Most refusals have said why already.
    if (!cancelled &&
        VpnStatusChannel.instance.value.status == VpnStatus.connecting) {
      _emitStepFailure('connect', failure);
    }
    _cancelSessionChanges();
    await _stopSessionSilently();
    _activeTunnel = null;
    _resetSessionChannels();
    if (cancelled) VpnStatusChannel.instance.emit(VpnStatus.disconnected);
  }

  /// With [replace], puts this session in the place of the running one. Where
  /// the core can change it under the standing tunnel, the status stays
  /// `connected`. [onSessionChange] emits [VpnSessionChangeSwitching], then
  /// [VpnSessionChangeSwitched] or [VpnSessionChangeFailed]. During the
  /// change [VpnStatusUpdate.switching] names the requested engine. A failure
  /// carries a [VpnSessionChangeReason]. Where the tunnel cannot be kept, or the core
  /// lacks `sessionSwapId`, the status goes from `connected` to
  /// `connecting` and back, never through `disconnected`, and on Android the
  /// tunnel's interface stays when the new session needs the same one. A
  /// replace refused before anything starts leaves the running session and its
  /// status as they are. The core closes all previous connections before
  /// starting the new engine. If it restores the previous configuration,
  /// the call throws `SWAP_FAILED`. If recovery fails, both sessions end.
  /// With no session running it is a plain connect.
  ///
  /// [inPlaceOf], which needs [replace], is the [sessionMark] of the session to
  /// change. The change is then made under that session's standing tunnel or not
  /// at all: `SWAP_NOT_POSSIBLE`. The call never starts a session that is not
  /// running, never stops one to start the next and never asks for
  /// administrator rights, and what it refuses before the core has taken the
  /// change sends no status. Meant for a change nobody pressed for.
  ///
  /// [mayLack], which needs [inPlaceOf], keeps such a change from costing the
  /// user a rule: the geo lists the new session may go without, named as
  /// [unreadGeoLists] names them and as this call's [routing] does. Where it
  /// would go without another one the call throws `SWAP_LOSES_RULES`, and the
  /// running session and its connections go on.
  ///
  /// Throws [PlatformException] when the start is refused, and every refusal
  /// except `BUSY`, `SYSTEM_START_CANCELLED`, `REPLACE_CANCELLED` and one that
  /// leaves a running session as it is sets [onStatusChanged] to error.
  /// A start the core accepts
  /// and that fails afterwards (a bad link, missing geo files, a failed
  /// handshake) does not throw: it arrives on [onStatusChanged] only.
  ///
  /// The exception's message is the status reason, word for word:
  /// - `ENGINE_NOT_IN_BUILD`, `UNSUPPORTED_STRATEGY` ([balancerStrategiesFor]),
  ///   `UNSUPPORTED_DOMAIN_STRATEGY` ([domainStrategiesFor]),
  ///   `RELATIVE_GEO_PATH`, `INVALID_ROUTING`, `ROUTE_TARGETS_NOT_IN_BUILD`:
  ///   refused before anything starts.
  /// - `ELEVATION_REQUIRED`: Windows without admin rights; [ensureAdmin] may
  ///   already be relaunching the app elevated.
  /// - `SERVICE_NOT_RUNNING`: Windows with [allowElevation] false, and the
  ///   service does not run or went away during the start. There was no
  ///   administrator prompt and no engine was started or stopped in this
  ///   process. The reason is `service stopped`.
  /// - `PREPARE_TUNNEL_FAILED`: Android gave no TUN fd.
  /// - `INVALID_PROXY_PORT`: Android proxy ports must be in 1–65535. Refused
  ///   before anything starts.
  ///
  /// The exception carries its source's own message:
  /// - `BUSY`: a session is connecting or connected and keeps its status. Not
  ///   with [replace].
  /// - `REPLACE_CANCELLED`: [disconnect] was called before the engine of the
  ///   new session was asked to start, or while a change under the standing
  ///   tunnel was still open. Both sessions are over and the status is
  ///   `disconnected`.
  /// - `SWAP_NOT_POSSIBLE`: only with [inPlaceOf], before the core has taken
  ///   the change. Another session runs or none does, [disconnect] was called,
  ///   another change is open, either session is a proxy, the core cannot change
  ///   this one in place or could not be asked, Android's interface would be
  ///   another or its system start was cancelled, or the Windows service that
  ///   has the session does not run. A running session goes on as it is. It
  ///   stands in for `SYSTEM_START_CANCELLED`, `XRAY_START_FAILED` and
  ///   `MIHOMO_START_FAILED`; only a refused argument keeps its own code.
  /// - `SWAP_FAILED`: the new engine did not start. The old session is still
  ///   up, the status stays `connected`, and the message uses the core's text
  ///   when it was reported.
  /// - `SWAP_LOSES_RULES`: only with [mayLack]. The message names the lists.
  /// - `SWAP_SUPERSEDED`: another [connect] with [replace] took this one's
  ///   place before it ended. The later call's result is the session's.
  /// - `SWAP_UNANSWERED`: the core did not report the change's outcome.
  ///   The status stays `connected` while the tunnel is up.
  /// - `SWAP_RESTORE_FAILED`: neither session could start. The status is
  ///   `error` and the tunnel has ended.
  /// - Android's code from preparing the tunnel (`DENIED`,
  ///   `CONSENT_CLOSED_AT_ONCE`, `NOTIFICATIONS_DENIED`, `TUN_ERROR`, ...);
  ///   the status reason names it. `CONSENT_CLOSED_AT_ONCE` is the consent
  ///   activity finishing cancelled within 500 ms, which is another app
  ///   set as always-on VPN. A later cancel stays `DENIED`, and so does a
  ///   connect from another engine while one waits for the consent dialog.
  /// - `FOREGROUND_SERVICE_START_NOT_ALLOWED`: Android refused to start or
  ///   promote the foreground service.
  /// - `ALWAYS_ON_REQUIRES_VPN`: a proxy was requested for Android's
  ///   always-on VPN start, or in place of a tunnel Android keeps always on.
  ///   With [replace] it is refused before anything starts.
  /// - `SYSTEM_START_CANCELLED`: Disconnect cancelled the Android system
  ///   start whose handler called `connect()`.
  /// - `ANOTHER_VPN_ACTIVE`: a VPN network is up, and the handler of a
  ///   [VpnSystemStart.restart] asked for a tunnel. Other starts take over.
  /// - `XRAY_START_FAILED`, `MIHOMO_START_FAILED`: the
  ///   core refused the start; the status reason is its result code, or
  ///   `service stopped` when the Windows service went away during it.
  ///
  /// A [proxyPort] runs a loopback proxy. On Android it uses the same
  /// foreground service as a tunnel and needs no VPN consent.
  /// [notification] is shown on Android and ignored elsewhere.
  Future<void> connect({
    required VpnEngine engine,
    required String config,
    required VpnNotificationTexts notification,
    String? dnsAddress,
    int? logLevel,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
    String balancerStrategy = '',
    VpnRouting? routing,
    VpnDns? dns,
    // Absolute dir with geoip.dat/geosite.dat; xray/mihomo only, and mihomo's
    // home for the session. Empty falls back to the engine default: beside the
    // core binary on Windows, a private directory with no geo files on
    // Android, none on Linux. Failure modes are in the wiki's Bottlenecks.
    String geoAssetsDir = '',
    // xray only: one of [domainStrategiesFor]; empty → engine default (asis).
    // Non-asis leaks lookups to the direct outbound under fake-ip — README.
    String domainStrategy = '',
    int? proxyPort,
    bool proxyAuth = true, // false → open loopback SOCKS (proxy mode only)
    String? proxyUser, // null → random; read back via [proxyCredentials]
    String? proxyPass,
    // Off kills domain routing in normal DNS mode; fake-ip→domain stays on.
    bool sniffing = true,
    String probeUrl = '', // empty → engine default
    // Liveness timings. The core judges the link by the tunnel's own traffic
    // and probes only in silence. Null sends nothing and the core's default
    // stands; a value outside its range is ignored by the core, not clamped here.
    //  livenessIntervalSec: idle tunnel probe period, 10..300, default 30
    //  livenessProbeTimeoutSec: one probe's timeout, 2..30, default 8
    //  livenessQuickIntervalSec: retry after a failed probe and probe spacing
    //    while down, 1..30, default 2
    //  livenessSilenceSec: window of sent-but-nothing-back, 1..30, default 3
    //  livenessStallSec: wait before a second probe starts beside a stalled
    //    one, 1..30, default 3
    int? livenessIntervalSec,
    int? livenessProbeTimeoutSec,
    int? livenessQuickIntervalSec,
    int? livenessSilenceSec,
    int? livenessStallSec,
    // xray only: null/0 off; >0 TCP mux N; <0 mux-capable, TCP off. Vision always off.
    int? muxConcurrency,
    int? xudpConcurrency,
    String fingerprint = '', // one of [fingerprintsFor]; empty keeps link's
    // External-IP resolution through the tunnel → [onExternalIpChanged].
    bool resolveExternalIp = true,
    // Windows, not in proxy mode: false connects through the running service
    // or throws SERVICE_NOT_RUNNING.
    bool allowElevation = true,
    bool replace = false,
    VpnSessionMark? inPlaceOf,
    Set<String>? mayLack,
  }) async {
    if (inPlaceOf != null) {
      if (!replace) {
        throw ArgumentError.value(inPlaceOf, 'inPlaceOf', 'needs replace');
      }
      if (proxyPort != null) throw _swapNotPossible();
      _checkStillRuns(inPlaceOf);
    } else if (mayLack != null) {
      throw ArgumentError.value(mayLack, 'mayLack', 'needs inPlaceOf');
    }
    PlatformException refuseStart(String code, String reason) =>
        inPlaceOf == null
        ? _refuseStart(code, reason)
        : PlatformException(code: code, message: reason);

    final ticket = await _runStart(() async {
      try {
        await _checkSystemStart();
      } catch (_) {
        if (inPlaceOf != null) throw _swapNotPossible();
        rethrow;
      }
      // Before the wait for a stop in progress, which is no wait of this call.
      if (inPlaceOf != null) _checkStillRuns(inPlaceOf);
      await awaitStopReported();
      if (_isAndroid &&
          proxyPort != null &&
          (proxyPort < 1 || proxyPort > 65535)) {
        throw refuseStart(
          'INVALID_PROXY_PORT',
          'Proxy port must be in 1–65535',
        );
      }

      if (_isAndroid &&
          proxyPort != null &&
          _sessionHeld &&
          await _ch.invokeMethod<bool>('proxyMayReplace') == false) {
        throw refuseStart(
          'ALWAYS_ON_REQUIRES_VPN',
          'Android always-on requires a VPN tunnel',
        );
      }

      final engines = await engineIds();
      if (engines.isNotEmpty && !engines.contains(engine.name)) {
        throw refuseStart(
          'ENGINE_NOT_IN_BUILD',
          'Engine "${engine.name}" is not in this build (available: ${engines.join(', ')})',
        );
      }

      if (balancerStrategy.isNotEmpty &&
          !balancerStrategiesFor(engine).contains(balancerStrategy)) {
        throw refuseStart(
          'UNSUPPORTED_STRATEGY',
          'Balancer "$balancerStrategy" not supported by ${engine.name}',
        );
      }

      final routingError = routing?.validationError();
      if (routingError != null) {
        throw refuseStart('INVALID_ROUTING', routingError);
      }
      if ((routing?.usesTargets ?? false) && !await routeTargetsSupported()) {
        throw refuseStart(
          'ROUTE_TARGETS_NOT_IN_BUILD',
          'This core build does not carry named route targets',
        );
      }

      final effectiveDomainStrategy = domainStrategy.trim();
      if (effectiveDomainStrategy.isNotEmpty &&
          !domainStrategiesFor(engine).contains(effectiveDomainStrategy)) {
        throw refuseStart(
          'UNSUPPORTED_DOMAIN_STRATEGY',
          'domainStrategy "$domainStrategy" not supported by ${engine.name}',
        );
      }

      // The engine may run in the service process whose working directory the
      // caller cannot know - a relative dir would silently fall back to the
      // default and evaluate geo rules against the wrong database.
      final effectiveGeoAssetsDir = geoAssetsDir.trim();
      if (effectiveGeoAssetsDir.isNotEmpty &&
          !debugIsAbsolutePath(effectiveGeoAssetsDir)) {
        throw refuseStart(
          'RELATIVE_GEO_PATH',
          'geoAssetsDir "$geoAssetsDir" must be an absolute path',
        );
      }

      // After the checks, whose waits a session can end in.
      if (inPlaceOf != null) _checkStillRuns(inPlaceOf);
      final currentStatus = VpnStatusChannel.instance.value.status;

      if (currentStatus == VpnStatus.disconnecting ||
          currentStatus == VpnStatus.error) {
        debugPrint(
          'GlitchVpnCore.connect: force cleanup from stale status $currentStatus',
        );
        _stopReportOwed |= currentStatus == VpnStatus.disconnecting;
        _replacing = _stopReportOwed;
        _cancelSessionChanges();
        await _stopSessionSilently();
        _activeTunnel = null;
        _clearStopPending();
        VpnStatusChannel.instance.emit(VpnStatus.disconnected);
        // Let listeners react to the forced disconnected state.
        await Future.delayed(const Duration(milliseconds: 100));
      } else if (currentStatus != VpnStatus.disconnected && replace) {
        final changing = await _trySessionChange(
          engine: engine.name,
          inPlaceOf: inPlaceOf,
          mayLack: mayLack,
          proxy: proxyPort != null,
          wanted: _tunnelSpec(
            disableIPv6: routing?.disableIPv6 ?? false,
            mtu: _config.tunMtu,
            splitType: splitTunnelingType ?? _config.splitTunnelingType,
            apps: splitTunnelingApps ?? _config.splitTunnelingApps,
          ),
          ask: (id) => _askSessionChange(
            id: id,
            engine: engine,
            config: config,
            notification: notification,
            dnsAddress: dnsAddress,
            logLevel: logLevel,
            splitTunnelingType: splitTunnelingType,
            splitTunnelingApps: splitTunnelingApps,
            balancerStrategy: balancerStrategy,
            routing: routing,
            dns: dns,
            geoAssetsDir: effectiveGeoAssetsDir,
            domainStrategy: effectiveDomainStrategy,
            proxyPort: proxyPort,
            proxyAuth: proxyAuth,
            proxyUser: proxyUser,
            proxyPass: proxyPass,
            sniffing: sniffing,
            probeUrl: probeUrl,
            livenessIntervalSec: livenessIntervalSec,
            livenessProbeTimeoutSec: livenessProbeTimeoutSec,
            livenessQuickIntervalSec: livenessQuickIntervalSec,
            livenessSilenceSec: livenessSilenceSec,
            livenessStallSec: livenessStallSec,
            muxConcurrency: muxConcurrency,
            xudpConcurrency: xudpConcurrency,
            fingerprint: fingerprint,
            resolveExternalIp: resolveExternalIp,
            allowElevation: allowElevation,
            inPlaceOf: inPlaceOf,
            mayLack: mayLack,
          ),
        );
        if (changing != null) return changing;
        if (inPlaceOf != null) throw _swapNotPossible();
        _giveUpReplaceIfDisconnectAsked();
        await _stopReplacedEngine();
      } else if (currentStatus != VpnStatus.disconnected) {
        // No status: the session in progress keeps its own.
        throw PlatformException(
          code: 'BUSY',
          message: 'connect() while ${currentStatus.name}',
        );
      }

      // Whatever led here, from now on it is a start.
      if (inPlaceOf != null) throw _swapNotPossible();

      _activeProxyUser = '';
      _activeProxyPass = '';

      switch (engine) {
        case VpnEngine.xray:
          await _connectXrayCore(
            config,
            notification: notification,
            dnsAddress: dnsAddress,
            logLevel: logLevel,
            splitTunnelingType: splitTunnelingType,
            splitTunnelingApps: splitTunnelingApps,
            balancerStrategy: balancerStrategy,
            routing: routing,
            dns: dns,
            geoAssetsDir: effectiveGeoAssetsDir,
            domainStrategy: effectiveDomainStrategy,
            proxyPort: proxyPort,
            proxyAuth: proxyAuth,
            proxyUser: proxyUser,
            proxyPass: proxyPass,
            sniffing: sniffing,
            probeUrl: probeUrl,
            livenessIntervalSec: livenessIntervalSec,
            livenessProbeTimeoutSec: livenessProbeTimeoutSec,
            livenessQuickIntervalSec: livenessQuickIntervalSec,
            livenessSilenceSec: livenessSilenceSec,
            livenessStallSec: livenessStallSec,
            muxConcurrency: muxConcurrency,
            xudpConcurrency: xudpConcurrency,
            fingerprint: fingerprint,
            resolveExternalIp: resolveExternalIp,
            allowElevation: allowElevation,
          );
          break;
        case VpnEngine.mihomo:
          await _connectMihomoCore(
            config,
            notification: notification,
            dnsAddress: dnsAddress,
            logLevel: logLevel,
            splitTunnelingType: splitTunnelingType,
            splitTunnelingApps: splitTunnelingApps,
            dns: dns,
            balancerStrategy: balancerStrategy,
            routing: routing,
            geoAssetsDir: effectiveGeoAssetsDir,
            proxyPort: proxyPort,
            proxyAuth: proxyAuth,
            proxyUser: proxyUser,
            proxyPass: proxyPass,
            sniffing: sniffing,
            probeUrl: probeUrl,
            livenessIntervalSec: livenessIntervalSec,
            livenessProbeTimeoutSec: livenessProbeTimeoutSec,
            livenessQuickIntervalSec: livenessQuickIntervalSec,
            livenessSilenceSec: livenessSilenceSec,
            livenessStallSec: livenessStallSec,
            fingerprint: fingerprint,
            resolveExternalIp: resolveExternalIp,
            allowElevation: allowElevation,
          );
          break;
      }
      return null;
    });
    if (ticket != null) await _finishSessionChange(ticket);
  }

  /// Skips [connect]'s checks. Throws `ELEVATION_REQUIRED` on Windows without
  /// admin rights, and otherwise the codes [connect] lists from preparing the
  /// tunnel on.
  Future<void> connectXray(
    String config, {
    required VpnNotificationTexts notification,
    String? dnsAddress,
    int? logLevel,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
    String balancerStrategy = '',
    VpnRouting? routing,
  }) async {
    await _withTransitionLock(() async {
      await _checkSystemStart();
      await _connectXrayCore(
        config,
        notification: notification,
        dnsAddress: dnsAddress,
        logLevel: logLevel,
        splitTunnelingType: splitTunnelingType,
        splitTunnelingApps: splitTunnelingApps,
        balancerStrategy: balancerStrategy,
        routing: routing,
      );
    });
  }

  static PlatformException _refuse(String code, String reason) {
    VpnStatusChannel.instance.emit(VpnStatus.error, reason: reason);
    return PlatformException(code: code, message: reason);
  }

  /// A refusal of [connect]'s own checks, before it has touched anything: a
  /// session in progress goes on, and its status with it.
  static PlatformException _refuseStart(String code, String reason) =>
      _sessionHeld
      ? PlatformException(code: code, message: reason)
      : _refuse(code, reason);

  // ensureAdmin() returning false may mean a UAC relaunch is under way and
  // this process is about to exit; the caller decides whether to say so.
  static PlatformException _refuseNotElevated() =>
      _refuse('ELEVATION_REQUIRED', 'Admin rights are required');

  // A throw after the connecting status must not leave it there: the next
  // connect() would read it as busy. Only the type goes into the reason, since
  // an FFI error may quote what it was handed.
  static T _withErrorStatus<T>(String step, T Function() call) {
    try {
      return call();
    } on Object catch (e) {
      _emitStepFailure(step, e);
      rethrow;
    }
  }

  static Future<T> _awaitWithErrorStatus<T>(
    String step,
    Future<T> Function() call,
  ) async {
    try {
      return await call();
    } on Object catch (e) {
      _emitStepFailure(step, e);
      rethrow;
    }
  }

  static void _emitStepFailure(String step, Object e) {
    VpnStatusChannel.instance.emit(
      VpnStatus.error,
      reason: '$step failed: ${e.runtimeType}',
    );
  }

  static const _serviceStoppedReason = 'service stopped';
  static const _serviceAskInterval = Duration(milliseconds: 250);

  // The core says an engine's own failure, or that the process is gone, well
  // within this.
  static const _startCheckLimit = Duration(seconds: 3);

  /// How many service processes the core has said are gone.
  static int _goneServices = 0;

  static bool get _sessionInService => _coreUsesService && !_proxySession;

  static bool get _sessionHeld {
    final status = VpnStatusChannel.instance.value.status;
    return status == VpnStatus.connecting || status == VpnStatus.connected;
  }

  static bool get _serviceStopped {
    final last = VpnStatusChannel.instance.value;
    return last.status == VpnStatus.error &&
        last.reason == _serviceStoppedReason;
  }

  static Future<void> _endSessionOfStoppedService() async {
    _cancelSessionChanges(serviceGone: true);
    _clearStopPending();
    _activeTunnel = null;
    VpnStatusChannel.instance.emit(
      VpnStatus.error,
      reason: _serviceStoppedReason,
    );
    _resetSessionChannels();
    await _stopSessionSilently();
  }

  static Future<String?> _askRunningEngine() async {
    try {
      return await (debugAskRunningEngine ?? GlitchVpnCoreFfi.askRunningEngine)(
        [for (final engine in VpnEngine.values) engine.name],
      );
    } catch (_) {
      return null;
    }
  }

  /// Compares the status with what the service runs, after any connect or
  /// disconnect under way. Without an answer it asks again, with the lock
  /// released in between; with [processGone] no answer is the session's end.
  static Future<void> _reconcileSession({
    bool processGone = false,
    bool replayConnected = false,
  }) async {
    while (true) {
      final settled = await _withTransitionLock(() async {
        if (!_sessionInService || !(_sessionHeld || _serviceStopped)) {
          return true;
        }
        final engine = await _askRunningEngine();
        if (engine == null && !processGone) return !_sessionHeld;
        if (engine == null || engine.isEmpty) {
          if (_sessionHeld) await _endSessionOfStoppedService();
        } else {
          final connecting =
              VpnStatusChannel.instance.value.status == VpnStatus.connecting;
          if (_serviceStopped) {
            _activeTunnel = engine;
            VpnStatusChannel.instance.emit(VpnStatus.connected);
          } else if (!connecting &&
              !(replayConnected &&
                  (_openSessionChange != null ||
                      _sessionChanges.isNotEmpty ||
                      _replayPending))) {
            return true;
          }
          // The core replays the session to a port it registers: its events
          // can have passed before the client was attached.
          (debugReclaimStatus ?? GlitchVpnCoreFfi.instance.reclaimStatus)();
        }
        return true;
      });
      if (settled) return;
      await Future<void>.delayed(_serviceAskInterval);
    }
  }

  /// Ends a stop whose report passed before the client was attached. Outside
  /// the lock, as a connect may hold it waiting for this end. The service says
  /// that no engine runs only once the adapter is closed.
  static Future<void> _reconcileStop() async {
    bool stopping() =>
        _sessionInService &&
        (_replacedStop != null ||
            VpnStatusChannel.instance.value.status == VpnStatus.disconnecting);
    while (stopping()) {
      final engine = await _askRunningEngine();
      if (engine != null) {
        if (engine.isNotEmpty || !stopping()) return;
        if (_replacedStop != null) {
          _endReplacedStop();
        } else {
          await _finalizeStuckStop();
        }
        return;
      }
      await Future<void>.delayed(_serviceAskInterval);
    }
  }

  static bool _reattaching = false;
  static bool _reattachedAgain = false;

  static Future<void> _onServiceReattached() async {
    _reattachedAgain = true;
    if (_reattaching) return;
    _reattaching = true;
    try {
      while (_reattachedAgain) {
        _reattachedAgain = false;
        for (final setting in CoreSetting.values) {
          await _restoreSetting(setting);
        }
        if (_sessionInService &&
            (await _capabilities()).features.contains('sessionSwapId')) {
          _requestSessionReplay();
        } else {
          await _reconcileStop();
          await _reconcileSession(replayConnected: true);
        }
        VpnHotspotChannel.instance.coreReattached();
      }
    } finally {
      _reattaching = false;
    }
  }

  // The caller may set a newer value while this one is on its way.
  static Future<void> _restoreSetting(CoreSetting setting) async {
    int? sent;
    while (_coreSettings[setting] != sent) {
      sent = _coreSettings[setting];
      try {
        await (debugApplySetting ?? GlitchVpnCoreFfi.applySettingInBackground)(
          setting,
          sent!,
        );
      } catch (_) {}
    }
  }

  static void _setSessionHost({required bool proxyMode}) {
    if (_coreUsesService && _proxySession != proxyMode) {
      _swapInstance = null;
      _swapRevision = -1;
    }
    _proxySession = proxyMode;
  }

  // A session met with none of this isolate's own running is another's.
  static void _letEndedProxyGo() {
    if (_activeTunnel == null && !_starting) _setSessionHost(proxyMode: false);
  }

  static Future<void> _claimSessionHost({
    required bool proxyMode,
    required bool allowElevation,
  }) async {
    _setSessionHost(proxyMode: proxyMode);
    if (proxyMode) return;
    if (allowElevation || !_isWindows) {
      if (!await ensureAdmin()) throw _refuseNotElevated();
      return;
    }
    if (_coreUsesService && await _isWindowsCoreServiceAvailable()) return;
    await _endSessionOfStoppedService();
    throw PlatformException(
      code: 'SERVICE_NOT_RUNNING',
      message: _serviceStoppedReason,
    );
  }

  static Future<void> _startEngine(
    String engine, {
    required bool allowElevation,
    required Future<int> Function() start,
    VpnNotificationTexts? proxyNotification,
  }) async {
    final notification = _isAndroid ? proxyNotification : null;
    if (notification != null) await _startProxyService(notification);
    if (_replacing) _giveUpReplaceIfDisconnectAsked();

    final goneServices = _goneServices;
    final int res;
    // An engine whose stop has reported has nothing more to say.
    _replacing &= _stopReportOwed;
    _startAsked = true;
    try {
      res = await _awaitWithErrorStatus('EngineStart', start);
      _trafficHeld = false;
    } catch (_) {
      if (_isAndroid) await _stopSessionSilently();
      rethrow;
    } finally {
      _startAsked = false;
      _replacing = false;
    }
    if (res == 0) _activeTunnel = engine;
    final failed = '${engine.toUpperCase()}_START_FAILED';
    if (_sessionInService &&
        (res == GlitchVpnCoreFfi.serviceUnavailable ||
            res == 0 && !await _startedSessionStands(goneServices))) {
      await _endSessionOfStoppedService();
      throw PlatformException(
        code: allowElevation ? failed : 'SERVICE_NOT_RUNNING',
        message: _serviceStoppedReason,
      );
    }
    if (res != 0) {
      VpnStatusChannel.instance.emit(
        VpnStatus.error,
        reason: 'EngineStart=$res',
      );
      if (_isAndroid) await _stopSessionSilently();
      throw PlatformException(
        code: failed,
        message: 'EngineStart($engine)=$res',
      );
    }
    await _endStartWithoutService();
  }

  // The service can let the session go before the core has the start: another
  // took its place, or a disconnect came first, which the core refused as it did
  // not know the session yet. Nothing more is reported of the start then.
  static Future<void> _endStartWithoutService() async {
    final session = _isAndroid ? _serviceSession : null;
    if (session == null) return;
    if (await _serviceHolds(session) != false) return;
    await _stopNamedSession(session);
    await _releaseEndedSession();
    _activeTunnel = null;
    // An end the core has reported keeps its reason.
    if (VpnStatusChannel.instance.value.status == VpnStatus.connecting) {
      VpnStatusChannel.instance.emit(VpnStatus.disconnected);
    }
  }

  /// Whether an error that arrives while an older engine's end is owed is the
  /// session's own. The core does not say whose it is, but counts an engine as
  /// running from the request of its start until just after its failure is
  /// reported.
  static Future<bool> _sessionFailed() async {
    final heard = ++_errorsHeard;
    for (var asked = 0; await _askRunningEngine() != ''; asked++) {
      final connecting =
          VpnStatusChannel.instance.value.status == VpnStatus.connecting;
      if (!connecting && asked >= 5) return false;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // A later error speaks for the session, and so does its end.
      if (heard != _errorsHeard || !_sessionHeld) return false;
    }
    return _sessionHeld && !_replacing;
  }

  // A start the service accepted can have no engine behind it for two reasons:
  // the engine failed, which its own event says, or the process ended.
  static Future<bool> _startedSessionStands(int goneServices) async {
    final limit = _now().add(_startCheckLimit);
    while (true) {
      final running = await _askRunningEngine();
      if (running != null && running.isNotEmpty) return true;
      if (_goneServices != goneServices) return false;
      if (!_sessionHeld) return true;
      if (_now().isAfter(limit)) return running == null;
      await Future<void>.delayed(_serviceAskInterval);
    }
  }

  // Listeners must not show the previous session's data while a new tunnel
  // is coming up.
  static void _resetSessionChannels() {
    VpnServerChannel.instance.reset();
    VpnGeoListsChannel.instance.reset();
    VpnIpChannel.instance.reset();
    VpnStatsChannel.instance.reset();
    VpnSessionChangeChannel.instance.reset();
  }

  /// Mirrors Go's `filepath.IsAbs` for the running platform.
  @visibleForTesting
  static bool debugIsAbsolutePath(String p, {bool? windows}) =>
      (windows ?? Platform.isWindows)
      ? RegExp(r'^([A-Za-z]:[\\/]|\\\\)').hasMatch(p)
      : p.startsWith('/');

  /// Sets the core's liveness opts for the values given; null sets nothing.
  @visibleForTesting
  static void applyLivenessOpts(
    Map<String, String> opts, {
    int? intervalSec,
    int? probeTimeoutSec,
    int? quickIntervalSec,
    int? silenceSec,
    int? stallSec,
  }) {
    if (intervalSec != null) opts['livenessIntervalSec'] = '$intervalSec';
    if (probeTimeoutSec != null) {
      opts['livenessProbeTimeoutSec'] = '$probeTimeoutSec';
    }
    if (quickIntervalSec != null) {
      opts['livenessQuickIntervalSec'] = '$quickIntervalSec';
    }
    if (silenceSec != null) opts['livenessSilenceSec'] = '$silenceSec';
    if (stallSec != null) opts['livenessStallSec'] = '$stallSec';
  }

  static void _applyIpResolveOpts(
    Map<String, String> opts, {
    required bool resolveExternalIp,
  }) {
    if (!resolveExternalIp) opts['resolveExternalIp'] = '0';
  }

  Future<int> _askSessionChange({
    required String id,
    required VpnEngine engine,
    required String config,
    required VpnNotificationTexts notification,
    required String? dnsAddress,
    required int? logLevel,
    required SplitTunnelingType? splitTunnelingType,
    required List<String>? splitTunnelingApps,
    required String balancerStrategy,
    required VpnRouting? routing,
    required VpnDns? dns,
    required String geoAssetsDir,
    required String domainStrategy,
    required int? proxyPort,
    required bool proxyAuth,
    required String? proxyUser,
    required String? proxyPass,
    required bool sniffing,
    required String probeUrl,
    required int? livenessIntervalSec,
    required int? livenessProbeTimeoutSec,
    required int? livenessQuickIntervalSec,
    required int? livenessSilenceSec,
    required int? livenessStallSec,
    required int? muxConcurrency,
    required int? xudpConcurrency,
    required String fingerprint,
    required bool resolveExternalIp,
    required bool allowElevation,
    required VpnSessionMark? inPlaceOf,
    required Set<String>? mayLack,
  }) async {
    switch (engine) {
      case VpnEngine.xray:
        return (await _connectXrayCore(
          config,
          notification: notification,
          dnsAddress: dnsAddress,
          logLevel: logLevel,
          splitTunnelingType: splitTunnelingType,
          splitTunnelingApps: splitTunnelingApps,
          balancerStrategy: balancerStrategy,
          routing: routing,
          dns: dns,
          geoAssetsDir: geoAssetsDir,
          domainStrategy: domainStrategy,
          proxyPort: proxyPort,
          proxyAuth: proxyAuth,
          proxyUser: proxyUser,
          proxyPass: proxyPass,
          sniffing: sniffing,
          probeUrl: probeUrl,
          livenessIntervalSec: livenessIntervalSec,
          livenessProbeTimeoutSec: livenessProbeTimeoutSec,
          livenessQuickIntervalSec: livenessQuickIntervalSec,
          livenessSilenceSec: livenessSilenceSec,
          livenessStallSec: livenessStallSec,
          muxConcurrency: muxConcurrency,
          xudpConcurrency: xudpConcurrency,
          fingerprint: fingerprint,
          resolveExternalIp: resolveExternalIp,
          allowElevation: allowElevation,
          swapId: id,
          inPlaceOf: inPlaceOf,
          mayLack: mayLack,
        ))!;
      case VpnEngine.mihomo:
        return (await _connectMihomoCore(
          config,
          notification: notification,
          dnsAddress: dnsAddress,
          logLevel: logLevel,
          splitTunnelingType: splitTunnelingType,
          splitTunnelingApps: splitTunnelingApps,
          dns: dns,
          balancerStrategy: balancerStrategy,
          routing: routing,
          geoAssetsDir: geoAssetsDir,
          proxyPort: proxyPort,
          proxyAuth: proxyAuth,
          proxyUser: proxyUser,
          proxyPass: proxyPass,
          sniffing: sniffing,
          probeUrl: probeUrl,
          livenessIntervalSec: livenessIntervalSec,
          livenessProbeTimeoutSec: livenessProbeTimeoutSec,
          livenessQuickIntervalSec: livenessQuickIntervalSec,
          livenessSilenceSec: livenessSilenceSec,
          livenessStallSec: livenessStallSec,
          fingerprint: fingerprint,
          resolveExternalIp: resolveExternalIp,
          allowElevation: allowElevation,
          swapId: id,
          inPlaceOf: inPlaceOf,
          mayLack: mayLack,
        ))!;
    }
  }

  Future<int?> _connectXrayCore(
    String config, {
    required VpnNotificationTexts notification,
    String? dnsAddress,
    int? logLevel,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
    String balancerStrategy = '',
    VpnRouting? routing,
    VpnDns? dns,
    String geoAssetsDir = '',
    String domainStrategy = '',
    int? proxyPort,
    bool proxyAuth = true,
    String? proxyUser,
    String? proxyPass,
    bool sniffing = true,
    String probeUrl = '',
    int? livenessIntervalSec,
    int? livenessProbeTimeoutSec,
    int? livenessQuickIntervalSec,
    int? livenessSilenceSec,
    int? livenessStallSec,
    int? muxConcurrency,
    int? xudpConcurrency,
    String fingerprint = '',
    bool resolveExternalIp = true,
    bool allowElevation = true,
    String? swapId,
    VpnSessionMark? inPlaceOf,
    Set<String>? mayLack,
  }) async {
    final changeSession = swapId != null;
    // Proxy mode exposes a loopback SOCKS - no TUN, so no admin/prepareTunnel.
    final proxyMode = proxyPort != null;
    // The session that stands has both already, and claiming its host can ask
    // for administrator rights or end it.
    if (inPlaceOf == null) {
      await initialize();
      await _claimSessionHost(
        proxyMode: proxyMode,
        allowElevation: allowElevation,
      );
    }

    final effectiveDns = (dnsAddress ?? _config.dnsAddress).trim();
    final effectiveLog = logLevel ?? _config.logLevel;
    final effectiveTunMtu = _config.tunMtu;
    final effectiveTunUdpTimeoutSeconds = _config.tunUdpTimeoutSeconds;
    final effectiveSplitType = splitTunnelingType ?? _config.splitTunnelingType;
    final effectiveSplitApps = splitTunnelingApps ?? _config.splitTunnelingApps;

    if (!changeSession) {
      _showStarting();
      _resetSessionChannels();
    }

    void setPacketSize() =>
        (debugSetTun2SocksConfig ??
        GlitchVpnCoreFfi.instance.setTun2SocksConfig)(
          mtu: effectiveTunMtu,
          udpTimeoutSeconds: effectiveTunUdpTimeoutSeconds,
        );
    if (changeSession) {
      setPacketSize();
    } else {
      _withErrorStatus('SetTun2SocksConfig', setPacketSize);
    }

    final opts = <String, String>{...?routing?.toOpts()};
    if (balancerStrategy.isNotEmpty) {
      opts['balancerStrategy'] = balancerStrategy;
    }
    // connect() already trimmed and validated both.
    final sessionFolder = _sessionFolder(geoAssetsDir);
    if (sessionFolder.isNotEmpty) opts['geoAssetsDir'] = sessionFolder;
    if (domainStrategy.isNotEmpty) opts['domainStrategy'] = domainStrategy;
    if (proxyMode) {
      opts['proxyPort'] = '$proxyPort';
      if (proxyAuth) {
        final (u, p) = _resolveProxyCreds(proxyUser, proxyPass);
        opts['proxyUser'] = u;
        opts['proxyPass'] = p;
      }
    }
    if (!sniffing) opts['sniffing'] = '0';
    if (probeUrl.trim().isNotEmpty) opts['probeUrl'] = probeUrl.trim();
    applyLivenessOpts(
      opts,
      intervalSec: livenessIntervalSec,
      probeTimeoutSec: livenessProbeTimeoutSec,
      quickIntervalSec: livenessQuickIntervalSec,
      silenceSec: livenessSilenceSec,
      stallSec: livenessStallSec,
    );
    if (muxConcurrency != null) opts['muxConcurrency'] = '$muxConcurrency';
    if (xudpConcurrency != null) opts['xudpConcurrency'] = '$xudpConcurrency';
    if (fingerprint.trim().isNotEmpty) opts['fingerprint'] = fingerprint.trim();
    _applyIpResolveOpts(opts, resolveExternalIp: resolveExternalIp);
    if (swapId != null) {
      opts['swap'] = '1';
      opts['swapId'] = swapId;
      if (inPlaceOf != null) opts['swapOf'] = inPlaceOf.value;
      if (mayLack != null) opts['swapMayLack'] = mayLack.join(',');
    }

    // Last before the start: a step that throws here leaves no interface up.
    // A change under the standing tunnel sends no descriptor.
    final spec = _tunnelSpec(
      disableIPv6: routing?.disableIPv6 ?? false,
      mtu: effectiveTunMtu,
      splitType: effectiveSplitType,
      apps: effectiveSplitApps,
    );
    var fd = changeSession ? 0 : -1;
    if (!changeSession && _isAndroid && !proxyMode) {
      fd = await _prepareTunnel({
        'notification': notification.toMap(),
        'addresses': spec.addresses,
        'routes': spec.routes,
        'dns': spec.dns,
        'mtu': spec.mtu,
        'splitType': spec.splitType,
        'splitApps': spec.apps,
      });
    }

    Future<int> start() =>
        (debugEngineStart ?? GlitchVpnCoreFfi.instance.engineStart)(
          'xray',
          config: config,
          tunFd: fd,
          dns: effectiveDns,
          logLevel: effectiveLog,
          opts: _withServiceSession(opts),
          dnsConfig: dns?.toJson(),
        );
    if (changeSession) return start();
    await _startEngine(
      'xray',
      allowElevation: allowElevation,
      proxyNotification: proxyMode ? notification : null,
      start: start,
    );
    return null;
  }

  Future<int?> _connectMihomoCore(
    String config, {
    required VpnNotificationTexts notification,
    String? dnsAddress,
    int? logLevel,
    SplitTunnelingType? splitTunnelingType,
    List<String>? splitTunnelingApps,
    VpnDns? dns,
    String balancerStrategy = '',
    VpnRouting? routing,
    String geoAssetsDir = '',
    int? proxyPort,
    bool proxyAuth = true,
    String? proxyUser,
    String? proxyPass,
    bool sniffing = true,
    String probeUrl = '',
    int? livenessIntervalSec,
    int? livenessProbeTimeoutSec,
    int? livenessQuickIntervalSec,
    int? livenessSilenceSec,
    int? livenessStallSec,
    String fingerprint = '',
    bool resolveExternalIp = true,
    bool allowElevation = true,
    String? swapId,
    VpnSessionMark? inPlaceOf,
    Set<String>? mayLack,
  }) async {
    final changeSession = swapId != null;
    // Proxy mode exposes a loopback mixed inbound - no TUN, so no admin/prepareTunnel.
    final proxyMode = proxyPort != null;
    // The session that stands has both already, and claiming its host can ask
    // for administrator rights or end it.
    if (inPlaceOf == null) {
      await initialize();
      await _claimSessionHost(
        proxyMode: proxyMode,
        allowElevation: allowElevation,
      );
    }

    final effectiveDns = (dnsAddress ?? _config.dnsAddress).trim();
    final effectiveLog = logLevel ?? _config.logLevel;
    final effectiveTunMtu = _config.tunMtu;
    final effectiveTunUdpTimeoutSeconds = _config.tunUdpTimeoutSeconds;
    final effectiveSplitType = splitTunnelingType ?? _config.splitTunnelingType;
    final effectiveSplitApps = splitTunnelingApps ?? _config.splitTunnelingApps;

    if (!changeSession) {
      _showStarting();
      _resetSessionChannels();
    }

    void setPacketSize() =>
        (debugSetTun2SocksConfig ??
        GlitchVpnCoreFfi.instance.setTun2SocksConfig)(
          mtu: effectiveTunMtu,
          udpTimeoutSeconds: effectiveTunUdpTimeoutSeconds,
        );
    if (changeSession) {
      setPacketSize();
    } else {
      _withErrorStatus('SetTun2SocksConfig', setPacketSize);
    }

    final opts = <String, String>{...?routing?.toOpts()};
    if (balancerStrategy.isNotEmpty) {
      opts['balancerStrategy'] = balancerStrategy;
    }
    // connect() already trimmed and validated it.
    final sessionFolder = _sessionFolder(geoAssetsDir);
    if (sessionFolder.isNotEmpty) opts['geoAssetsDir'] = sessionFolder;
    if (proxyMode) {
      opts['proxyPort'] = '$proxyPort';
      if (proxyAuth) {
        final (u, p) = _resolveProxyCreds(proxyUser, proxyPass);
        opts['proxyUser'] = u;
        opts['proxyPass'] = p;
      }
    }
    if (!sniffing) opts['sniffing'] = '0';
    if (probeUrl.trim().isNotEmpty) opts['probeUrl'] = probeUrl.trim();
    applyLivenessOpts(
      opts,
      intervalSec: livenessIntervalSec,
      probeTimeoutSec: livenessProbeTimeoutSec,
      quickIntervalSec: livenessQuickIntervalSec,
      silenceSec: livenessSilenceSec,
      stallSec: livenessStallSec,
    );
    if (fingerprint.trim().isNotEmpty) opts['fingerprint'] = fingerprint.trim();
    _applyIpResolveOpts(opts, resolveExternalIp: resolveExternalIp);
    if (swapId != null) {
      opts['swap'] = '1';
      opts['swapId'] = swapId;
      if (inPlaceOf != null) opts['swapOf'] = inPlaceOf.value;
      if (mayLack != null) opts['swapMayLack'] = mayLack.join(',');
    }

    // Last before the start: a step that throws here leaves no interface up.
    // A change under the standing tunnel sends no descriptor.
    final spec = _tunnelSpec(
      disableIPv6: routing?.disableIPv6 ?? false,
      mtu: effectiveTunMtu,
      splitType: effectiveSplitType,
      apps: effectiveSplitApps,
    );
    var fd = changeSession ? 0 : -1;
    if (!changeSession && _isAndroid && !proxyMode) {
      fd = await _prepareTunnel({
        'notification': notification.toMap(),
        'addresses': spec.addresses,
        'routes': spec.routes,
        'dns': spec.dns,
        'mtu': spec.mtu,
        'splitType': spec.splitType,
        'splitApps': spec.apps,
      });
    }

    Future<int> start() =>
        (debugEngineStart ?? GlitchVpnCoreFfi.instance.engineStart)(
          'mihomo',
          config: config,
          tunFd: fd,
          dns: effectiveDns,
          logLevel: effectiveLog,
          opts: _withServiceSession(opts),
          dnsConfig: dns?.toJson(),
        );
    if (changeSession) return start();
    await _startEngine(
      'mihomo',
      allowElevation: allowElevation,
      proxyNotification: proxyMode ? notification : null,
      start: start,
    );
    return null;
  }

  /// Stand-ins for the core's calls around a start, so a connect runs without
  /// the native library.
  @visibleForTesting
  static Future<int> Function(
    String engine, {
    required String config,
    required int tunFd,
    required String dns,
    required int logLevel,
    Map<String, String> opts,
    Map<String, dynamic>? dnsConfig,
  })?
  debugEngineStart;

  @visibleForTesting
  static void Function({required int mtu, required int udpTimeoutSeconds})?
  debugSetTun2SocksConfig;

  @visibleForTesting
  static Future<String?> Function(List<String> engineIds)?
  debugAskRunningEngine;

  @visibleForTesting
  static FutureOr<void> Function(CoreSetting setting, int value)?
  debugApplySetting;

  /// Stand-ins for the running engine and its stop, so a second stop is
  /// visible without the native library.
  @visibleForTesting
  static String Function()? debugActiveEngine;

  @visibleForTesting
  static int Function(String engine)? debugEngineStop;

  @visibleForTesting
  static FutureOr<int> Function(int session)? debugEngineStopSession;

  // A stop the core never ends leaves the UI on Disconnecting. Past the
  // limit a connect also stops waiting for it, another disconnect() asks the
  // service for the same finalize its stuck timer would, and does not send a
  // second engineStop.
  static const _stuckStopLimit = stopReportLimit;

  static DateTime? _stopPendingSince;

  @visibleForTesting
  static DateTime Function()? debugNow;

  @visibleForTesting
  static void debugResetStopClock() {
    _stopPendingSince = null;
    debugNow = null;
  }

  static DateTime _now() => (debugNow ?? DateTime.now)();

  static void _noteStopPending() {
    _stopPendingSince = _now();
  }

  static void _clearStopPending() {
    _stopPendingSince = null;
  }

  static bool _stopPendingTooLong() {
    final since = _stopPendingSince;
    if (since == null) return false;
    return _now().difference(since) > _stuckStopLimit;
  }

  static Future<void> _finalizeStuckStop() async {
    await _stopSessionSilently();
    // The stop's own report can have let a connect start meanwhile.
    if (VpnStatusChannel.instance.value.status != VpnStatus.disconnecting) {
      return;
    }
    _cancelSessionChanges();
    _activeTunnel = null;
    _resetSessionChannels();
    _clearStopPending();
    VpnStatusChannel.instance.emit(VpnStatus.disconnected);
  }

  /// Stops the session or cancels an Android system start that is still preparing.
  /// While a stop is already in progress, a later call
  /// leaves that stop as it is. Once the stop has been pending for longer than
  /// [stopReportLimit], the call finalizes the service so Disconnecting can
  /// clear. Called during a [connect] that replaces a session, it ends both.
  Future<void> disconnect() async {
    _disconnectsAsked++;
    try {
      await _disconnect();
    } finally {
      _disconnectsAsked--;
    }
  }

  // Android restarts the service of a process that died. From here on that
  // must not connect, however long the stop then waits for its turn. A session
  // this isolate was started to end was marked by whoever pressed Disconnect,
  // and one that is not there has nothing to mark.
  static Future<void> _tellDisconnectAsked() async {
    if (!_isAndroid ||
        _endsNamedSessionOnly ||
        VpnStatusChannel.instance.value.status == VpnStatus.disconnected) {
      return;
    }
    try {
      await _ch.invokeMethod<void>('disconnectAsked', _systemStartAttempt);
    } catch (_) {}
  }

  static Future<void> _disconnect() async {
    await _tellDisconnectAsked();
    // A start still pending is never the session this isolate was started for.
    if (!_endsNamedSessionOnly && (_isAndroid || _systemStartAttempt != null)) {
      try {
        final cancelled = await _ch.invokeMethod<bool>(
          'cancelSystemStart',
          _systemStartAttempt,
        );
        if (cancelled == true) return;
      } catch (_) {}
    }
    await _withTransitionLock(() async {
      final status = VpnStatusChannel.instance.value.status;
      // The service can hold a session no engine runs for. One this isolate
      // was started to end is ended by name.
      if (status == VpnStatus.disconnected && !_endsNamedSessionOnly) return;
      if (status == VpnStatus.disconnecting) {
        // A second engineStop can be refused and close the tunnel while the
        // first stop is still closing.
        if (_stopPendingTooLong()) await _finalizeStuckStop();
        return;
      }

      _stopPendingSince = _now();
      VpnStatusChannel.instance.emit(VpnStatus.disconnecting);
      await _showNotificationPhase('disconnecting');
      _cancelSessionChanges();

      // No report of the stop's end will arrive to do the cleanup.
      if (!await _askEngineStop()) {
        _cancelSessionChanges();
        _clearStopPending();
        await _stopSessionSilently();
        _activeTunnel = null;
        _resetSessionChannels();
        VpnStatusChannel.instance.emit(VpnStatus.disconnected);
      }
    });
  }

  static String _runningEngine() {
    try {
      return (debugActiveEngine ?? GlitchVpnCoreFfi.instance.activeEngine)();
    } catch (_) {
      return '';
    }
  }

  // A stop that could not be asked is a refused one.
  static Future<bool> _stopNamedSession(int session) async {
    try {
      final FutureOr<int> Function(int) stop =
          debugEngineStopSession ?? GlitchVpnCoreFfi.instance.engineStopSession;
      return await stop(session) == 0;
    } catch (_) {
      return false;
    }
  }

  /// False when no core runs, or it refused the stop: no report will follow.
  static Future<bool> _askEngineStop() async {
    final session = _serviceSession;
    if (_endsNamedSessionOnly && session != null) {
      return _stopNamedSession(session);
    }
    final active = _runningEngine();
    // `_activeTunnel` may be empty after UI restore.
    final engine = active.isNotEmpty ? active : _activeTunnel ?? '';
    final stop = debugEngineStop ?? GlitchVpnCoreFfi.instance.engineStop;
    return engine.isNotEmpty && stop(engine) == 0;
  }

  static Future<void> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      // The interface hears the core, and this isolate's start is up.
      case 'sessionConnected':
        if (VpnStatusChannel.instance.value.status == VpnStatus.connecting) {
          VpnStatusChannel.instance.emit(VpnStatus.connected);
        }
        break;
      // The service has let the session go, whichever isolate heard its end.
      case 'sessionEnded':
        // The core's own word of it says why it ended. That is in no order with
        // this one, but has mostly come and waits its turn.
        await Future<void>.delayed(Duration.zero);
        // A login just made is that of a start under way.
        if (!_starting) await _releaseEndedSession();
        final held = VpnStatusChannel.instance.value.status;
        if (_activeTunnel != null ||
            held == VpnStatus.connecting && !_starting ||
            held == VpnStatus.connected ||
            held == VpnStatus.disconnecting) {
          _cancelSessionChanges();
          _activeTunnel = null;
          _resetSessionChannels();
          _clearStopPending();
          VpnStatusChannel.instance.emit(VpnStatus.disconnected);
        }
        break;
      // A system start while this UI isolate holds the core's events.
      case 'runSystemStart':
        final attempt = call.arguments;
        if (attempt is int) unawaited(_runNativeSystemStart(attempt));
        break;
      case 'onDisconnectPressed':
        // This isolate may be the system start's, which never registered the
        // handler the UI stored. The stored handle is the same one the
        // headless entry runs.
        final args = call.arguments;
        final cancelled = args is Map
            ? args['cancelledSystemStart'] as int?
            : null;
        // Named to a system start's isolate, whose engine stays from now on for
        // the handler alone.
        final session = args is Map ? args['session'] as int? : null;
        if (session != null) {
          _serviceSession = session;
          _endsNamedSessionOnly = true;
        }
        try {
          final handler =
              _onDisconnectPressedHandler ??
              await _storedDisconnectPressedHandler();
          // The next session can have begun before this isolate got to it.
          if ((session ?? cancelled) != null &&
              await _readDisconnectSource(session) == null) {
            return;
          }
          await _finishDisconnect(
            handler,
            _disconnectSourceFrom(args is Map ? args['source'] : args),
            cancelledSystemStart: cancelled,
          );
          if (session != null) await awaitStopReported();
        } finally {
          if (session != null) await _reportHeadlessDisconnectDone();
          if (cancelled != null) {
            await _reportSystemStartDone(
              'cancelledSystemStartDisconnectDone',
              cancelled,
            );
          }
        }
        break;
      default:
        break;
    }
  }

  static const _startEvents = {
    GlitchVpnCoreFfiEventCode.engineConnecting,
    GlitchVpnCoreFfiEventCode.engineConnected,
    GlitchVpnCoreFfiEventCode.engineAlreadyRunning,
  };

  static const _sessionEvents = {
    GlitchVpnCoreFfiEventCode.engineConnecting,
    GlitchVpnCoreFfiEventCode.engineConnected,
    GlitchVpnCoreFfiEventCode.engineError,
    GlitchVpnCoreFfiEventCode.engineDisconnecting,
    GlitchVpnCoreFfiEventCode.engineDisconnected,
    GlitchVpnCoreFfiEventCode.engineAlreadyRunning,
    GlitchVpnCoreFfiEventCode.engineConflictOtherCore,
    GlitchVpnCoreFfiEventCode.statsEvent,
    GlitchVpnCoreFfiEventCode.serverEvent,
    GlitchVpnCoreFfiEventCode.ipEvent,
  };

  // The mark's ends that the status can miss.
  static const _unmarkingEvents = {
    ..._startEvents,
    GlitchVpnCoreFfiEventCode.engineError,
    GlitchVpnCoreFfiEventCode.serviceGone,
  };

  // How the core ends its `disconnected` when a stop did not wait for its TUN
  // to close.
  static const _tunStillOpen = ': TUN still open';

  static Future<void> _onCoreEvent(int code, Object? msg) async {
    final ev = GlitchVpnCoreFfiEventCode.fromCode(code);
    if (_unmarkingEvents.contains(ev)) _forgetMark();
    await _applyCoreEvent(ev, msg);
    _markListenable.update();
  }

  static Future<void> _applyCoreEvent(
    GlitchVpnCoreFfiEventCode ev,
    Object? msg,
  ) async {
    // Events of the ended process can still be on their way. One that says
    // connected may also be a live session's, so the service is asked.
    if (_serviceStopped && _sessionEvents.contains(ev)) {
      if (ev == GlitchVpnCoreFfiEventCode.engineConnected ||
          ev == GlitchVpnCoreFfiEventCode.engineAlreadyRunning) {
        if (!_replayPending) await _reconcileSession();
      }
      return;
    }
    if (_startAsked && _startEvents.contains(ev)) _replacing = false;
    if (_replacing && _sessionEvents.contains(ev)) {
      if (ev == GlitchVpnCoreFfiEventCode.engineDisconnected) {
        _stopReportOwed = false;
        _replacedTunOpen = '$msg'.endsWith(_tunStillOpen);
        _endReplacedStop();
        // The stop ended a change the core had already taken.
        _cancelSessionChanges();
      }
      return;
    }
    final curr = VpnStatusChannel.instance.value.status;
    final reason = (msg?.toString().trim().isEmpty ?? true)
        ? null
        : msg.toString();

    switch (ev) {
      case GlitchVpnCoreFfiEventCode.engineConnecting:
        VpnHotspotChannel.instance.coreSessionStarting();
        if (curr != VpnStatus.error) {
          VpnStatusChannel.instance.emit(VpnStatus.connecting);
        }
        break;

      case GlitchVpnCoreFfiEventCode.engineConnected:
      case GlitchVpnCoreFfiEventCode.engineAlreadyRunning:
        _sessionChangeStopped = false;
        final replay =
            reason?.endsWith(' Connected (already running)') ?? false;
        if (replay && curr == VpnStatus.disconnecting) break;
        if (!replay || _openSessionChange == null) {
          VpnStatusChannel.instance.emit(VpnStatus.connected);
          await _showNotificationPhase('connected');
        }
        break;

      case GlitchVpnCoreFfiEventCode.engineConflictOtherCore:
        await _failSession(reason ?? 'core conflict');
        break;

      case GlitchVpnCoreFfiEventCode.engineDisconnecting:
        _cancelSessionChanges();
        _stopReportOwed = false;
        if (curr != VpnStatus.error) {
          if (curr != VpnStatus.disconnecting) _noteStopPending();
          VpnStatusChannel.instance.emit(VpnStatus.disconnecting);
        }
        break;

      case GlitchVpnCoreFfiEventCode.engineDisconnected:
        _cancelSessionChanges();
        if (_stopReportOwed) {
          _stopReportOwed = false;
          break;
        }
        // Keep ERROR status while tearing down the session.
        _clearStopPending();
        if (VpnStatusChannel.instance.value.status == VpnStatus.error) {
          await _releaseEndedSession();
          _activeTunnel = null;
          _resetSessionChannels();
          break;
        }
        await _releaseEndedSession();
        _activeTunnel = null;
        _resetSessionChannels();
        VpnStatusChannel.instance.emit(VpnStatus.disconnected);
        break;

      case GlitchVpnCoreFfiEventCode.engineStopRejectedNotRunning:
        break;

      case GlitchVpnCoreFfiEventCode.serviceReattached:
        await _onServiceReattached();
        break;

      case GlitchVpnCoreFfiEventCode.serviceGone:
        _goneServices++;
        _retiredInstance = _swapInstance;
        _swapInstance = null;
        _swapRevision = -1;
        _cancelSessionChanges(serviceGone: true);
        if (_replacedStop != null && _sessionInService) {
          _endReplacedStop();
        } else if (curr == VpnStatus.disconnecting && _sessionInService) {
          // Outside the lock, as a connect may hold it waiting for this end.
          await _finalizeStuckStop();
        } else {
          await _reconcileSession(processGone: true);
        }
        break;

      case GlitchVpnCoreFfiEventCode.engineError:
        if (_isAndroid && reason == _androidTerminalSwapStatus) break;
        if (_stopReportOwed && !await _sessionFailed()) break;
        if (curr == VpnStatus.error &&
            VpnStatusChannel.instance.value.reason == reason) {
          break;
        }
        await _failSession(reason ?? 'engine error', endedByCore: true);
        break;

      case GlitchVpnCoreFfiEventCode.statsEvent:
        try {
          final stats = jsonDecode(msg as String);
          final rx = (stats is Map) ? stats['rx'] as int? ?? 0 : 0;
          final tx = (stats is Map) ? stats['tx'] as int? ?? 0 : 0;
          final durationMs = (stats is Map)
              ? stats['durationMs'] as int? ?? 0
              : 0;
          final rssBytes = (stats is Map) ? stats['rssBytes'] as int? ?? 0 : 0;
          final goMemBytes = (stats is Map)
              ? stats['goMemBytes'] as int? ?? 0
              : 0;
          final linkUp = (stats is Map) ? stats['linkUp'] as bool? : null;
          final probeMs = (stats is Map) ? stats['probeMs'] as int? ?? -1 : -1;
          VpnStatsChannel.instance.emit(
            rx,
            tx,
            durationMs,
            rssBytes: rssBytes,
            goMemBytes: goMemBytes,
            linkUp: linkUp,
            probeMs: probeMs,
          );
        } catch (_) {}
        break;
      case GlitchVpnCoreFfiEventCode.pingResultEvent:
        final event = PingResult._tryParseEvent(msg?.toString() ?? '');
        if (event != null) _pingRuns[event.runId]?.call(event.result);
        break;
      case GlitchVpnCoreFfiEventCode.connEvent:
        final conn = VpnConnEvent.tryParse(msg as String);
        if (conn != null) VpnConnChannel.instance.emit(conn);
        break;
      case GlitchVpnCoreFfiEventCode.serverEvent:
        final sel = VpnServerSelection.tryParse(msg as String);
        if (sel != null) VpnServerChannel.instance.emit(sel);
        break;
      case GlitchVpnCoreFfiEventCode.hotspotSharingEvent:
        VpnHotspotChannel.instance.handleCoreEvent(msg?.toString() ?? '');
        break;
      case GlitchVpnCoreFfiEventCode.trafficBlockEvent:
        final block = TrafficBlockEvent.tryParse(msg?.toString() ?? '');
        if (block != null) VpnTrafficBlockChannel.instance.emit(block);
        break;

      case GlitchVpnCoreFfiEventCode.ipEvent:
        final ip = VpnExternalIp.tryParse(msg as String);
        if (ip != null) VpnIpChannel.instance.emit(ip);
        break;
      case GlitchVpnCoreFfiEventCode.ownTrafficEvent:
        break;
      case GlitchVpnCoreFfiEventCode.sessionSwap:
        final change = VpnSessionChange.tryParse(msg?.toString() ?? '');
        if (change != null) {
          _hearMark(msg as String, change.instance, change.revision);
          await _applySessionChange(change);
        }
        break;
      case GlitchVpnCoreFfiEventCode.sessionSnapshot:
        final snapshot = _SessionSnapshot.tryParse(msg?.toString() ?? '');
        if (snapshot != null) {
          _hearMark(msg as String, snapshot.instance, snapshot.revision);
          await _applySessionSnapshot(snapshot);
        }
        break;
      case GlitchVpnCoreFfiEventCode.statsError:
      case GlitchVpnCoreFfiEventCode.logEvent:
      case GlitchVpnCoreFfiEventCode.logError:
        final log = VpnLog.tryParse(msg as String);
        if (log != null) VpnLogsChannel.instance.emit(log);
        break;
    }
  }

  static final _coreSettings = <CoreSetting, int>{};

  static FutureOr<void> _applySetting(CoreSetting setting, int value) {
    _coreSettings[setting] = value;
    final FutureOr<void> Function(CoreSetting, int) apply =
        debugApplySetting ?? GlitchVpnCoreFfi.applySetting;
    return apply(setting, value);
  }

  /// -1 OFF (default) · 0 error and fatal · 1 all but debug · 2 all.
  static Future<void> setLogsVerbosity(int level) async =>
      _applySetting(CoreSetting.logsVerbosity, level);

  /// Emit per-connection events on [onConnEvent]. Default off.
  static Future<void> setConnectionInspector(bool enabled) async {
    await initialize();
    await _applySetting(CoreSetting.connectionInspector, enabled ? 1 : 0);
  }

  /// Soft Go heap cap (not an OOM kill). Persists across connects.
  static Future<void> setMemoryLimit(MemoryLimit limit) async {
    await initialize();
    await _applySetting(CoreSetting.memoryLimit, limit.bytes);
  }

  static Future<String> getCapabilitiesJson() async {
    await initialize();
    return GlitchVpnCoreFfi.instance.coreCapabilitiesJson();
  }

  static ({Set<String> engines, Set<String> features})? _capabilitiesCache;

  /// Reads the capabilities JSON instead of [getCapabilitiesJson] when set,
  /// so the cache rule below is testable without the native library.
  @visibleForTesting
  static Future<String> Function()? debugCapabilitiesJsonProvider;

  @visibleForTesting
  static void debugResetCapabilitiesCache() => _capabilitiesCache = null;

  /// `{"engines": [...], "features": [...]}` → the string ids of each;
  /// anything malformed → empty sets, never a throw (the payload crosses the
  /// FFI boundary).
  static ({Set<String> engines, Set<String> features}) _parseCapabilities(
    String json,
  ) {
    Set<String> idsOf(Object? list) => {
      if (list is List)
        for (final e in list)
          if (e is String) e,
    };
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) {
        return (
          engines: idsOf(decoded['engines']),
          features: idsOf(decoded['features']),
        );
      }
    } catch (_) {}
    return (engines: const <String>{}, features: const <String>{});
  }

  /// An empty engine list (garbled or failed read) is returned but never
  /// cached, so a later call retries instead of reporting "no engines" for
  /// the process lifetime.
  static Future<({Set<String> engines, Set<String> features})>
  _capabilities() async {
    final cached = _capabilitiesCache;
    if (cached != null) return cached;
    var read = (engines: const <String>{}, features: const <String>{});
    try {
      final provider = debugCapabilitiesJsonProvider;
      // Again, initialize would send the status of what runs by now, which a
      // refused inPlaceOf must not.
      if (provider == null) await (_ffiInitialization ?? initialize());
      read = _parseCapabilities(
        provider == null
            ? GlitchVpnCoreFfi.instance.coreCapabilitiesJson()
            : await provider(),
      );
    } catch (_) {
      // empty; engines read as "unknown", features as "not supported"
    }
    if (read.engines.isNotEmpty) _capabilitiesCache = read;
    return read;
  }

  /// Engine ids linked in this binary; empty when unknown, and callers fall
  /// back permissively.
  static Future<Set<String>> engineIds() async =>
      (await _capabilities()).engines;

  /// Whether the core takes [VpnRoutingTier.routes] and [VpnRouting.targets].
  /// False for an older core, which refuses them.
  static Future<bool> routeTargetsSupported() async =>
      (await _capabilities()).features.contains('routeTargets');

  /// Whether this core installs the Windows traffic block. False for an
  /// older core and off Windows, where the core omits `trafficBlock`.
  static Future<bool> trafficBlockSupported() async =>
      (await _capabilities()).features.contains('trafficBlock');

  /// Windows kill switch, applied at once and kept across disconnect, quit
  /// and reboot. [localNetworks] defaults to true. [keepWithinSeconds], from
  /// 1 to 60, makes a turn-on wait; [keepTrial] set is the keep of that
  /// trial. Keep fields are sent only when [on] is true. [keepTrial] is an
  /// int: the core caps a trial at 2^53-1, so it fits.
  /// A keep sent together with [keepWithinSeconds] is
  /// [TrafficBlockResult.badRequest]. Off Windows the result is
  /// [TrafficBlockResult.unsupported] and the core is not called. A core
  /// without `SetTrafficBlock` answers the same.
  /// The result codes are [TrafficBlockResult].
  static Future<TrafficBlockResult> setTrafficBlock({
    required bool on,
    bool localNetworks = true,
    int? keepWithinSeconds,
    int? keepTrial,
  }) async {
    if (!_trafficBlockOnWindows) return TrafficBlockResult.unsupported;
    final request = _trafficBlockRequestJson(
      on: on,
      localNetworks: localNetworks,
      keepWithinSeconds: keepWithinSeconds,
      keepTrial: keepTrial,
    );
    return _askTrafficBlock(request);
  }

  static Future<TrafficBlockResult> _askTrafficBlock(String request) async {
    final int code;
    try {
      code = await (debugSetTrafficBlock ?? GlitchVpnCoreFfi.setTrafficBlock)(
        request,
      );
    } on ArgumentError {
      // The symbol lookup throws when this core has no SetTrafficBlock.
      return TrafficBlockResult.unsupported;
    }
    return TrafficBlockResult.fromCode(code);
  }

  static bool get _trafficBlockOnWindows =>
      (debugTrafficBlockPlatform ?? () => Platform.isWindows)();

  /// JSON of `SetTrafficBlock`. Keep fields go out only on a turn-on: the
  /// core checks `keepWithinSeconds` before it acts on the value of `on`, so
  /// one sent with a turn-off could refuse it.
  static String _trafficBlockRequestJson({
    required bool on,
    bool localNetworks = true,
    int? keepWithinSeconds,
    int? keepTrial,
  }) {
    final fields = <String>[
      '"on":$on',
      '"localNetworks":$localNetworks',
      if (on && keepWithinSeconds != null)
        '"keepWithinSeconds":$keepWithinSeconds',
      if (on && keepTrial != null) '"keep":true',
      if (on && keepTrial != null) '"trial":$keepTrial',
    ];
    return '{${fields.join(',')}}';
  }

  /// When set, replaces [Platform.isWindows] for [setTrafficBlock].
  @visibleForTesting
  static bool Function()? debugTrafficBlockPlatform;

  /// When set, answers every `SetTrafficBlock` request instead of the core.
  @visibleForTesting
  static Future<int> Function(String requestJson)? debugSetTrafficBlock;

  /// Whether the core opens [openFetchPass]. False for an older core and off
  /// Windows. An installed service older than the core's library is not seen
  /// here: a pass through it ends with [FetchPassReply.noService]. Like
  /// [linkRelaySupported], it does not initialize the core.
  static Future<bool> fetchPassSupported() =>
      _hasFeatureWithoutSession('fetchPass');

  /// Whether the core opens [openLinkRelay]; false for a core without the
  /// export. Read without the session path [getCapabilitiesJson] takes, so it
  /// is safe in an isolate other than the one holding the connection.
  static Future<bool> linkRelaySupported() =>
      _hasFeatureWithoutSession('linkRelay');

  static Future<bool> _hasFeatureWithoutSession(String feature) async {
    try {
      final json =
          await (debugCapabilitiesJsonProvider?.call() ??
              Future.sync(GlitchVpnCoreFfi.readCapabilitiesJson));
      return _parseCapabilities(json).features.contains(feature);
    } catch (_) {
      return false;
    }
  }

  static Future<List<VpnEngine>> availableEngines() async {
    final ids = await engineIds();
    return VpnEngine.values.where((e) => ids.contains(e.name)).toList();
  }

  static String activeEngine() => GlitchVpnCoreFfi.instance.activeEngine();

  /// Answers the ping request instead of the native library when set, so the
  /// result parsing is testable without it.
  @visibleForTesting
  static Future<String> Function(String requestJson)?
  debugMeasurePingsJsonProvider;

  static final _pingRuns = <String, void Function(PingResult)>{};

  @visibleForTesting
  static bool debugHasPingRun(String runId) => _pingRuns.containsKey(runId);

  /// Measures url-test latency through each link without connecting a tunnel.
  /// The single-subscription stream starts on listen, emits each index once
  /// and closes on the core's reply. Cancelling the subscription stops the run.
  /// A failed link carries [PingResult.error]. A refusal or an incomplete run
  /// emits a [PlatformException] with code `PING_FAILED`.
  /// [engine] pins the engine. With [timeoutMs] or [concurrency] omitted,
  /// the core uses a 5000 ms timeout or estimates concurrency from free memory.
  /// With [checkCut] a server that answered is also asked for some 20 KB over
  /// one connection, and fails when the network cuts its connections before
  /// that. This costs some 30 KB more for each good server and 12 to 20 seconds
  /// for a cut one, by its distance. Only `https://www.gstatic.com/generate_204`,
  /// the default, and `https://www.google.com/generate_204` are asked this way:
  /// with any other [probeUrl], or a core that does not know the option, the
  /// latency alone is measured.
  static Stream<PingResult> measurePings(
    List<String> links, {
    String? probeUrl,
    VpnEngine? engine,
    int? timeoutMs,
    int? concurrency,
    bool checkCut = false,
  }) {
    final requestedLinks = List<String>.of(links);
    late final StreamController<PingResult> controller;
    Future<void> Function()? cancelRun;
    controller = StreamController<PingResult>(
      onListen: () async {
        if (requestedLinks.isEmpty) {
          unawaited(controller.close());
          return;
        }
        final runId = _randomCred(16);
        final call =
            debugMeasurePingsJsonProvider ?? GlitchVpnCoreFfi.measurePings;
        final seen = <int>{};
        var finished = false;
        Timer? cancelRetry;
        bool inRange(PingResult result) =>
            result.index >= 0 && result.index < requestedLinks.length;
        void deliver(PingResult result) {
          if (inRange(result) && seen.add(result.index)) controller.add(result);
        }

        Future<void> requestCancel(String request) async {
          await call(request);
          // Cancellation can reach the core before the worker registers its run.
          if (!finished) {
            cancelRetry = Timer(const Duration(milliseconds: 100), () {
              requestCancel(request).ignore();
            });
          }
        }

        _pingRuns[runId] = deliver;
        cancelRun = () {
          _pingRuns.remove(runId);
          return requestCancel(jsonEncode({'cancel': runId}));
        };

        try {
          Object? decoded;
          try {
            final raw = await call(
              jsonEncode({
                'links': requestedLinks,
                'runId': runId,
                if (engine != null) 'engine': engine.name,
                if (probeUrl != null && probeUrl.trim().isNotEmpty)
                  'probeUrl': probeUrl,
                'timeoutMs': ?timeoutMs,
                'concurrency': ?concurrency,
                if (checkCut) 'checkCut': true,
              }),
            );
            if (!_pingRuns.containsKey(runId)) return;
            decoded = jsonDecode(raw);
          } on FormatException {
            decoded = null;
          }
          final results = decoded is List
              ? decoded.map(PingResult._tryFromMap).toList()
              : null;
          if (results == null || results.any((r) => r == null || !inRange(r))) {
            throw _coreRefusal(
              decoded,
              code: 'PING_FAILED',
              unreadable: 'unreadable ping results',
            );
          }
          // The worker's reply can arrive before events posted on the status port.
          results.cast<PingResult>().forEach(deliver);
          if (seen.length != requestedLinks.length) {
            throw PlatformException(
              code: 'PING_FAILED',
              message: 'incomplete ping results',
            );
          }
        } catch (error, stack) {
          if (_pingRuns.containsKey(runId)) controller.addError(error, stack);
        } finally {
          finished = true;
          cancelRetry?.cancel();
          cancelRun = null;
          _pingRuns.remove(runId);
          unawaited(controller.close());
        }
      },
      onCancel: () => cancelRun?.call(),
    );
    return controller.stream;
  }

  /// Answers the link check instead of the native library when set, so the
  /// result parsing is testable without it.
  @visibleForTesting
  static Future<String> Function(String requestJson)?
  debugCheckLinksJsonProvider;

  /// Per link, whether each engine can build it. Runs in this process on every
  /// platform, with no [initialize], dial or engine start. [fingerprint] is the
  /// pool's, and [LinkEngineVerdict.laterHop] is independent of
  /// [LinkEngineVerdict.carried]. One result per input, in order. A request the
  /// core refuses, or an answer that is not one complete verdict per link,
  /// throws [PlatformException] `LINK_CHECK_FAILED`.
  static Future<List<LinkCheckResult>> checkLinks(
    List<String> links, {
    String fingerprint = '',
  }) async {
    if (links.isEmpty) return const <LinkCheckResult>[];
    final fp = fingerprint.trim();
    final request = jsonEncode({
      'links': links,
      if (fp.isNotEmpty) 'fingerprint': fp,
    });
    final raw =
        await (debugCheckLinksJsonProvider?.call(request) ??
            GlitchVpnCoreFfi.checkLinks(request));
    final parsed = LinkCheckResult.tryParse(raw);
    if (parsed != null && parsed.length == links.length) return parsed;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {}
    throw _coreRefusal(
      decoded,
      code: 'LINK_CHECK_FAILED',
      unreadable: 'unreadable link check results',
    );
  }

  /// The core answered `{"error": ...}`, or something unreadable in its place.
  static PlatformException _coreRefusal(
    Object? decoded, {
    required String code,
    required String unreadable,
  }) {
    final coreError = decoded is Map ? decoded['error']?.toString() : null;
    return PlatformException(
      code: code,
      message: (coreError == null || coreError.isEmpty)
          ? unreadable
          : coreError,
    );
  }

  /// Answers the relay request instead of the native library when set, so the
  /// answer parsing is testable without it.
  @visibleForTesting
  static Future<String> Function(String requestJson)?
  debugOpenLinkRelayJsonProvider;

  @visibleForTesting
  static Future<void> Function(String id)? debugCloseLinkRelayProvider;

  /// Opens a loopback SOCKS5 listener whose connections leave through [link].
  /// It is no session: no VPN permission, TUN, notification or status change,
  /// and it runs beside a connection, a proxy-mode session or none. Its login
  /// is its own, never [proxyCredentials], and not for logs.
  ///
  /// The relay closes itself after [idleSec] (default 60) without a connection,
  /// counted from the open, and on [closeLinkRelay]; a connection to its port
  /// is refused from then on, with no event. [timeoutMs] bounds a dial on
  /// mihomo only: xray connects on the first byte, so there an unreachable
  /// server shows as a closed connection after the SOCKS reply. With [engine],
  /// the link is carried on that engine alone.
  ///
  /// While the Windows traffic block is on and kept and there is no session, the
  /// service carries the relay past the block where
  /// [TrafficBlockEvent.linkRelay] says that it can, and any later change of the
  /// block or a start ends it. It refuses a link whose server is reached without
  /// encryption, since the network would read what is asked for. Without such a
  /// service the block refuses the relay's connections.
  ///
  /// Throws [PlatformException] `LINK_RELAY_NOT_IN_BUILD` for a core without
  /// relays, and `LINK_RELAY_FAILED` with the core's reason (a link no engine
  /// carries, too many relays open) otherwise.
  static Future<LinkRelay> openLinkRelay(
    String link, {
    VpnEngine? engine,
    int? timeoutMs,
    int? idleSec,
  }) async {
    if (!await linkRelaySupported()) {
      throw PlatformException(
        code: 'LINK_RELAY_NOT_IN_BUILD',
        message: 'This core build does not open link relays',
      );
    }
    final request = jsonEncode({
      'link': link,
      if (engine != null) 'engine': engine.name,
      'timeoutMs': ?timeoutMs,
      'idleSec': ?idleSec,
    });
    final raw =
        await (debugOpenLinkRelayJsonProvider?.call(request) ??
            GlitchVpnCoreFfi.openLinkRelay(request));
    final relay = LinkRelay.tryParse(raw);
    if (relay != null) return relay;

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {}
    // A relay the core opened but whose answer cannot be used is closed here,
    // or it keeps one of the core's slots until it idles out.
    final openedId = decoded is Map ? decoded['id']?.toString() ?? '' : '';
    if (openedId.isNotEmpty) await closeLinkRelay(openedId);
    throw _coreRefusal(
      decoded,
      code: 'LINK_RELAY_FAILED',
      unreadable: 'unreadable relay answer',
    );
  }

  /// Ends the relay and its connections, and returns once its link is
  /// released. An id the core no longer holds, such as a relay that closed
  /// itself, is ignored.
  static Future<void> closeLinkRelay(String id) async {
    if (id.isEmpty || !await linkRelaySupported()) return;
    await (debugCloseLinkRelayProvider?.call(id) ??
        GlitchVpnCoreFfi.closeLinkRelay(id));
  }

  /// Answers the fetch pass request instead of the native library when set, so
  /// the answer parsing is testable without it.
  @visibleForTesting
  static Future<String> Function(String requestJson)?
  debugOpenFetchPassJsonProvider;

  /// Opens a loopback SOCKS5 listener for one TCP connection to [host] and
  /// [port], which the Windows service opens outside the tunnel while its
  /// traffic block stands. [host] is a name or an address, an IPv6 one without
  /// brackets, and the CONNECT has to name the same.
  ///
  /// [servers] are the DNS servers the user or a profile chose, the first eight
  /// of them. The service asks them for the host where the machine's own DNS
  /// gives no address. Pass an empty list when nobody chose any: Cloudflare and
  /// Google are then asked over HTTPS.
  ///
  /// Call [initialize] first: it settles whether the service is used.
  ///
  /// The listener lives 10 seconds and the first client with the login takes
  /// it. A client has 2 seconds from connecting to send the greeting, the
  /// login and the CONNECT. Whether the block and the session allow the pass is
  /// decided only at the CONNECT, and its reply says so ([FetchPassReply]).
  /// Send nothing before that reply: an early byte ends the pass. Closing the
  /// socket ends it too, and there is no other close. A connection lasts
  /// 2 minutes at most, and one the service ends looks like one the host
  /// closed.
  ///
  /// Throws [PlatformException] `FETCH_PASS_UNSUPPORTED` for a core without
  /// passes, `FETCH_PASS_NO_SERVICE` when the service does not run or is not
  /// used, `FETCH_PASS_BAD_REQUEST` for a host or a port the core cannot take,
  /// and `FETCH_PASS_FAILED` otherwise.
  static Future<FetchPass> openFetchPass(
    String host,
    int port, {
    required List<String> servers,
  }) async {
    if (!await fetchPassSupported()) {
      throw PlatformException(
        code: 'FETCH_PASS_UNSUPPORTED',
        message: 'This core build does not open fetch passes',
      );
    }
    final request = jsonEncode({
      'host': host,
      'port': port,
      'servers': servers,
    });
    final raw =
        await (debugOpenFetchPassJsonProvider?.call(request) ??
            GlitchVpnCoreFfi.openFetchPass(request));
    final pass = FetchPass.tryParse(raw);
    if (pass != null) return pass;

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {}
    // The core's own text stays out: it could name the host or the login.
    final (code, message) = switch (decoded is Map ? decoded['error'] : null) {
      'unsupported' => (
        'FETCH_PASS_UNSUPPORTED',
        'This core build does not open fetch passes',
      ),
      'pathUnavailable' => (
        'FETCH_PASS_NO_SERVICE',
        'The Windows service is not running or not used',
      ),
      'the request needs a host and a port' => (
        'FETCH_PASS_BAD_REQUEST',
        'The core cannot use this host or port',
      ),
      _ => ('FETCH_PASS_FAILED', 'The core did not open the fetch pass'),
    };
    throw PlatformException(code: code, message: message);
  }

  /// Reads the versions JSON instead of the native library when set, so the
  /// never-throws rule is testable without it.
  @visibleForTesting
  static Future<String> Function()? debugCoreVersionsJsonProvider;

  /// Never throws: a library that does not load reads as no versions at all.
  static Future<CoreVersions> getCoreVersions() async {
    try {
      final json =
          await (debugCoreVersionsJsonProvider?.call() ??
              _readCoreVersionsJson());
      return CoreVersions.tryParse(json) ?? const CoreVersions();
    } catch (_) {
      return const CoreVersions();
    }
  }

  static Future<String> _readCoreVersionsJson() async {
    await initialize();
    return GlitchVpnCoreFfi.instance.getCoreVersionsJson();
  }

  /// Installed apps, Android only; the app itself is never listed. With
  /// [launchableOnly] a system package is listed only when it has a launcher
  /// entry; without it every package is.
  Future<AndroidAppsPage> appsListing(
    void Function(AndroidAppsPage)? callback, {
    int offset = 0,
    int? limit,
    bool launchableOnly = true,
    String? query,
  }) async {
    if (!Platform.isAndroid) {
      final empty = AndroidAppsPage(items: const <AndroidAppInfo>[], total: 0);
      if (callback != null) callback(empty);
      return empty;
    }
    final args = <String, Object?>{
      'offset': offset,
      'launchableOnly': launchableOnly,
    };
    if (limit != null) args['limit'] = limit;
    if (query != null && query.trim().isNotEmpty) args['query'] = query.trim();
    final res = await _ch.invokeMethod('appsListing', args);
    final Map<dynamic, dynamic> map =
        (res as Map<dynamic, dynamic>? ?? const {});
    final List<dynamic> items = (map['items'] as List<dynamic>? ?? const []);
    final int total = (map['total'] as int?) ?? items.length;
    final list = <AndroidAppInfo>[];
    for (final it in items) {
      if (it is Map) {
        final pkg = it['package']?.toString() ?? '';
        final name = it['name']?.toString() ?? pkg;
        if (pkg.isNotEmpty) {
          list.add(AndroidAppInfo(packageName: pkg, appName: name));
        }
      }
    }
    final page = AndroidAppsPage(items: list, total: total);
    if (callback != null) callback(page);
    return page;
  }

  static final _androidPackageName = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$',
  );

  /// Whether [name] is a well-formed Android package name of at most 255
  /// characters; anything else is never sent to the system.
  @visibleForTesting
  static bool isAndroidPackageName(String name) =>
      name.length <= 255 && _androidPackageName.hasMatch(name);

  /// The subset of [packageNames] installed on this device, system apps
  /// included, without loading any label. Names that are not well-formed
  /// package names are dropped without asking the system. Empty off Android.
  ///
  /// Packages Android reports missing are omitted. If Android cannot check
  /// even one valid name, the whole call throws a [PlatformException].
  Future<Set<String>> appsInstalled(List<String> packageNames) async {
    final names = packageNames.where(isAndroidPackageName).toList();
    if (!_isAndroid || names.isEmpty) return const <String>{};
    final installed = await _ch.invokeListMethod<String>('appsInstalled', {
      'packages': names,
    });
    if (installed == null) {
      throw PlatformException(
        code: 'APPS_INSTALLED',
        message: 'No package list returned',
      );
    }
    return installed.toSet();
  }

  /// The labels of [packageNames] as `{package: label}`, reading only those
  /// packages. A name that is not a well-formed package name, is not installed
  /// or is this app itself is left out. Empty off Android.
  Future<Map<String, String>> appsLabel(List<String> packageNames) async {
    final names = packageNames.where(isAndroidPackageName).toList();
    if (!Platform.isAndroid || names.isEmpty) return const <String, String>{};
    final res = await _ch.invokeMethod<Map<dynamic, dynamic>>('appsLabel', {
      'packages': names,
    });
    return {
      for (final entry in (res ?? const {}).entries)
        entry.key.toString(): entry.value.toString(),
    };
  }

  Future<Map<String, Uint8List>> appsIcon(
    List<String> packageNames,
    void Function(Map<String, Uint8List>)? callback,
  ) async {
    if (!Platform.isAndroid) {
      final empty = const <String, Uint8List>{};
      if (callback != null) callback(empty);
      return empty;
    }
    final res = await _ch.invokeMethod('appsIcon', {'packages': packageNames});
    final Map<dynamic, dynamic> map =
        (res as Map<dynamic, dynamic>? ?? const {});
    final out = <String, Uint8List>{};
    map.forEach((k, v) {
      final pkg = k.toString();
      if (v is Uint8List) out[pkg] = v;
    });
    if (callback != null) callback(out);
    return out;
  }

  /// Windows Start Menu apps (empty elsewhere). [pickExecutable] for browse fallback.
  Future<List<InstalledApp>> listInstalledApps() async {
    if (!Platform.isWindows) return const [];
    try {
      final res = await _ch.invokeMethod('listInstalledApps');
      if (res is List) {
        return res
            .whereType<Map>()
            .map((m) {
              return InstalledApp(
                name: m['name']?.toString() ?? '',
                path: m['path']?.toString() ?? '',
                process: m['process']?.toString() ?? '',
              );
            })
            .where((a) => a.process.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  /// Windows `.exe` picker → basename for `process:` matcher, or null.
  Future<String?> pickExecutable() async {
    if (!Platform.isWindows) return null;
    try {
      final path = await _ch.invokeMethod<String>('pickExecutable');
      if (path == null || path.trim().isEmpty) return null;
      return path.replaceAll('/', '\\').split('\\').last;
    } catch (_) {
      return null;
    }
  }

  /// Windows folder picker → absolute path, or null (cancelled/other platform).
  /// For [connect]'s `geoAssetsDir`.
  Future<String?> pickDirectory() async {
    if (!Platform.isWindows) return null;
    try {
      final path = await _ch.invokeMethod<String>('pickDirectory');
      if (path == null || path.trim().isEmpty) return null;
      return path.trim();
    } catch (_) {
      return null;
    }
  }

  /// PNG icons by exe path (Windows).
  Future<Map<String, Uint8List>> appIcons(List<String> paths) async {
    if (!Platform.isWindows || paths.isEmpty) return const {};
    try {
      final res = await _ch.invokeMethod('appIcons', {'paths': paths});
      if (res is Map) {
        final out = <String, Uint8List>{};
        res.forEach((k, v) {
          if (v is Uint8List) out['$k'] = v;
        });
        return out;
      }
    } catch (_) {}
    return const {};
  }
}

class InstalledApp {
  final String name;
  final String path;
  final String process; // exe basename - the process: matcher value
  const InstalledApp({
    required this.name,
    required this.path,
    required this.process,
  });
}

/// The service's entry when the system starts it with no app session;
/// see [GlitchVpnCore.registerSystemStartHandler].
@pragma('vm:entry-point')
Future<void> glitchVpnCoreSystemStart(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  GlitchVpnCore._installNativeHandler();
  final attempt = args.isEmpty ? null : int.tryParse(args.first);
  if (attempt != null) await GlitchVpnCore._runNativeSystemStart(attempt);
}

/// Headless disconnect when no isolate is up. Runs the handler stored by
/// [GlitchVpnCore.registerDisconnectPressedHandler]. If that leaves the
/// session up, the plugin disconnects itself. The arguments are `session` and
/// the service's number of the one to disconnect, or `systemStart` and the
/// attempt the Disconnect has cancelled: there is no session to stop then. The
/// service destroys this engine when this function reports that it has returned.
@pragma('vm:entry-point')
Future<void> glitchVpnCoreBackgroundDisconnect(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // The handler reads the app's storage, so the app's plugins register here.
  // The core channel is registered by the engine: a failure still leaves the
  // stored handle readable, and the stop runs either way.
  try {
    DartPluginRegistrant.ensureInitialized();
  } catch (_) {}
  try {
    final number = args.length == 2 ? int.tryParse(args.last) : null;
    await GlitchVpnCore._runBackgroundDisconnect(
      cancelledSystemStart: args.firstOrNull == 'systemStart' ? number : null,
      session: args.firstOrNull == 'session' ? number : null,
    );
    // The stop ends in this isolate only when the core reports it.
    await GlitchVpnCore.awaitStopReported();
  } finally {
    await GlitchVpnCore._reportHeadlessDisconnectDone();
  }
}

class AndroidAppInfo {
  final String packageName;
  final String appName;
  const AndroidAppInfo({required this.packageName, required this.appName});
}

class AndroidAppsPage {
  final List<AndroidAppInfo> items;
  final int total;
  const AndroidAppsPage({required this.items, required this.total});
}

class PingResult {
  final int index;
  final String engine; // "xray" | "mihomo"; "" = none matched
  final bool alive;
  final int delayMs; // meaningful only when alive
  final String? error;
  const PingResult({
    required this.index,
    required this.engine,
    required this.alive,
    required this.delayMs,
    this.error,
  });

  factory PingResult.fromJson(Map<dynamic, dynamic> json) => PingResult(
    index: (json['index'] as num?)?.toInt() ?? 0,
    engine: json['engine']?.toString() ?? '',
    alive: json['alive'] == true,
    delayMs: (json['delayMs'] as num?)?.toInt() ?? -1,
    error: (json['error']?.toString().isNotEmpty ?? false)
        ? json['error'].toString()
        : null,
  );

  static PingResult? _tryFromMap(Object? value) {
    if (value is! Map) return null;
    final alive = value['alive'];
    final delayMs = value['delayMs'];
    final error = value['error'];
    if (value['index'] is! int ||
        value['engine'] is! String ||
        alive is! bool ||
        (delayMs is! int && (alive || delayMs != null)) ||
        (error != null && error is! String)) {
      return null;
    }
    return PingResult.fromJson(value);
  }

  static ({String runId, PingResult result})? _tryParseEvent(String json) {
    try {
      final value = jsonDecode(json);
      if (value is! Map) return null;
      final runId = value['runId'];
      if (runId is! String || runId.isEmpty) return null;
      final result = _tryFromMap(value);
      return result == null ? null : (runId: runId, result: result);
    } on FormatException {
      return null;
    }
  }
}

/// A pool-refusal code from [GlitchVpnCore.checkLinks]. [none] is an empty
/// code. [unknown] is a code this plugin does not name; the verdict's
/// [LinkEngineVerdict.wire] still holds the core's text.
enum LinkCheckCode {
  none,
  notInBuild,
  protocol,
  malformed,
  unsupported,
  unsafe,
  invalid,
  engine,
  unknown;

  static LinkCheckCode fromWire(String wire) => switch (wire) {
    '' => none,
    'not_in_build' => notInBuild,
    'protocol' => protocol,
    'malformed' => malformed,
    'unsupported' => unsupported,
    'unsafe' => unsafe,
    'invalid' => invalid,
    'engine' => engine,
    _ => unknown,
  };
}

/// One engine's answer for one link. [laterHop] is decided apart from
/// [carried]: a link refused for the pool can still be a valid later hop.
class LinkEngineVerdict {
  final bool carried;
  final bool laterHop;
  final LinkCheckCode code;

  /// The core's `code` string, including one this plugin does not name.
  final String wire;
  final String detail;

  const LinkEngineVerdict({
    required this.carried,
    required this.laterHop,
    required this.code,
    required this.wire,
    required this.detail,
  });

  /// Null unless `carried` and `laterHop` are bools and `code` and `detail`
  /// are strings.
  static LinkEngineVerdict? tryFromMap(Map<dynamic, dynamic> json) {
    final carried = json['carried'];
    final laterHop = json['laterHop'];
    final wire = json['code'];
    final detail = json['detail'];
    if (carried is! bool ||
        laterHop is! bool ||
        wire is! String ||
        detail is! String) {
      return null;
    }
    return LinkEngineVerdict(
      carried: carried,
      laterHop: laterHop,
      code: LinkCheckCode.fromWire(wire),
      wire: wire,
      detail: detail,
    );
  }
}

/// The two engines' verdicts for one input link, in the request's order.
class LinkCheckResult {
  final LinkEngineVerdict xray;
  final LinkEngineVerdict mihomo;

  const LinkCheckResult({required this.xray, required this.mihomo});

  /// Null when [json] is not a results answer, or an engine omits a field or
  /// gives it the wrong type. An unknown [LinkCheckCode] is read as
  /// [LinkCheckCode.unknown], not rejected.
  static List<LinkCheckResult>? tryParse(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map) return null;
      final results = decoded['results'];
      if (results is! List) return null;
      final out = <LinkCheckResult>[];
      for (final item in results) {
        if (item is! Map) return null;
        final xrayMap = item['xray'];
        final mihomoMap = item['mihomo'];
        if (xrayMap is! Map || mihomoMap is! Map) return null;
        final xray = LinkEngineVerdict.tryFromMap(xrayMap);
        final mihomo = LinkEngineVerdict.tryFromMap(mihomoMap);
        if (xray == null || mihomo == null) return null;
        out.add(LinkCheckResult(xray: xray, mihomo: mihomo));
      }
      return out;
    } catch (_) {
      return null;
    }
  }
}

/// A relay [GlitchVpnCore.openLinkRelay] opened. The login is the relay's own
/// and short-lived, and [toString] leaves it out.
class LinkRelay {
  /// The relay's own host: it listens on loopback only.
  static const host = '127.0.0.1';

  final String id;
  final int port;
  final String user;
  final String password;
  final String engine; // "xray" | "mihomo"; "" = not named

  const LinkRelay({
    required this.id,
    required this.port,
    required this.user,
    required this.password,
    required this.engine,
  });

  /// Null for an answer that cannot be used: no id, no port or no login.
  static LinkRelay? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      String s(String k) => (m[k] ?? '').toString();
      final relay = LinkRelay(
        id: s('id'),
        port: (m['port'] as num?)?.toInt() ?? 0,
        user: s('user'),
        password: s('pass'),
        engine: s('engine'),
      );
      if (relay.id.isEmpty ||
          relay.port <= 0 ||
          relay.user.isEmpty ||
          relay.password.isEmpty) {
        return null;
      }
      return relay;
    } catch (_) {
      return null;
    }
  }

  /// `socks5://user:password@127.0.0.1:port`, with the login in it.
  String get address => 'socks5://$user:$password@$host:$port';

  Future<void> close() => GlitchVpnCore.closeLinkRelay(id);

  @override
  String toString() => 'LinkRelay($engine, $host:$port)';
}

/// A pass [GlitchVpnCore.openFetchPass] opened. The login is the pass's own,
/// and [toString] leaves it out.
class FetchPass {
  /// The pass's own host: it listens on loopback only.
  static const host = '127.0.0.1';

  final int port;
  final String user;
  final String password;

  const FetchPass({
    required this.port,
    required this.user,
    required this.password,
  });

  /// Null unless `port` is a whole number from 1 to 65535 and `user` and `pass`
  /// are strings that are not empty.
  static FetchPass? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      final port = m['port'];
      final user = m['user'];
      final password = m['pass'];
      if (port is! int || port < 1 || port > 65535) return null;
      if (user is! String || user.isEmpty) return null;
      if (password is! String || password.isEmpty) return null;
      return FetchPass(port: port, user: user, password: password);
    } catch (_) {
      return null;
    }
  }

  /// `socks5://user:password@127.0.0.1:port`, with the login in it.
  String get address => 'socks5://$user:$password@$host:$port';

  @override
  String toString() => 'FetchPass($host:$port)';
}

/// What the reply code to a [FetchPass]'s CONNECT means.
enum FetchPassReply {
  /// The connection to the host stands.
  carried(0x00),

  /// The CONNECT named another host or port than the pass, an invalid host or
  /// port 0.
  wrongTarget(0x01),

  /// The machine has no network outside the tunnel.
  offline(0x80),

  /// The service is gone, did not answer, is older than passes or denied the
  /// caller.
  noService(0x81),

  /// The service gives no pass now: the traffic block is off or waits to be
  /// kept, a session starts, changes or has a link that is not known to be
  /// down, or another pass is open.
  refused(0x83),

  /// The host has only addresses that are not public.
  addressRejected(0x85),

  /// The pass ended before the host answered: a start, a change of the block or
  /// of the user, sleep, or a restart of the service.
  ended(0x87),

  /// The host has no address, or none of them answered.
  unreachable(0x88),

  /// A code this plugin does not name.
  unknown(-1);

  const FetchPassReply(this.code);
  final int code;

  static FetchPassReply fromCode(int code) {
    for (final reply in values) {
      if (reply.code == code) return reply;
    }
    return unknown;
  }
}

/// Versions of the loaded core and its engines. A field is null for an engine
/// not in this build, or one the build did not stamp with a version; [core] is
/// also null for a core older than the one that reports its own tag.
class CoreVersions {
  final String? core;
  final String? xrayCore;
  final String? mihomo;

  const CoreVersions({this.core, this.xrayCore, this.mihomo});

  static CoreVersions? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      // The core reports "unknown" for an engine linked without a version.
      String? version(String key) {
        final v = (m[key] ?? '').toString().trim();
        return (v.isEmpty || v == 'unknown') ? null : v;
      }

      return CoreVersions(
        core: version('core'),
        xrayCore: version('xray_core'),
        mihomo: version('mihomo'),
      );
    } catch (_) {
      return null;
    }
  }
}

class _SessionSnapshot {
  final String instance;
  final int revision;
  final String engine;
  final VpnSessionChange? open;
  final VpnSessionChange? last;
  final Set<String>? leftOut;

  const _SessionSnapshot(
    this.instance,
    this.revision,
    this.engine,
    this.open,
    this.last, [
    this.leftOut,
  ]);

  const _SessionSnapshot.legacy() : this('', 0, '', null, null);

  bool get isLegacy => instance.isEmpty;

  static _SessionSnapshot? tryParse(String raw) {
    try {
      final data = jsonDecode(raw) as Map;
      if (data.length == 1 && data['legacy'] == true) {
        return const _SessionSnapshot.legacy();
      }
      final instance = data['instance'] as String;
      final revision = data['revision'] as int;
      final engine = data['engine'] as String;
      if (!sessionChangeIdentifier.hasMatch(instance) ||
          revision < 0 ||
          (engine.isNotEmpty && !sessionEngineNames.contains(engine))) {
        return null;
      }
      VpnSessionChange? step(String key) {
        if (!data.containsKey(key)) return null;
        final event = VpnSessionChange.tryParse(
          jsonEncode(data[key]),
          replayed: key == 'last',
        );
        if (event == null ||
            event.instance != instance ||
            event.revision > revision) {
          throw const FormatException();
        }
        return event;
      }

      final open = step('open');
      final last = step('last');
      switch (open) {
        case VpnSessionChangeSwitching():
          if (open.from != engine ||
              open.revision != revision ||
              open.id == last?.id) {
            return null;
          }
        case VpnSessionChangeSwitched() || VpnSessionChangeFailed():
          return null;
        case null:
          break;
      }
      if (last != null) {
        if (open == null
            ? last.revision != revision
            : last.revision >= revision) {
          return null;
        }
        final matchesEngine = switch (last) {
          VpnSessionChangeSwitching() => false,
          VpnSessionChangeSwitched() => last.engine == engine,
          VpnSessionChangeFailed(:final reason) =>
            reason.endsSession ? engine.isEmpty : last.from == engine,
        };
        if (!matchesEngine) return null;
      }
      return _SessionSnapshot(
        instance,
        revision,
        engine,
        open,
        last,
        VpnGeoListsChannel.parse(data['leftOut']),
      );
    } catch (_) {
      return null;
    }
  }
}

class _SessionChange {
  _SessionChange(this.id, this.engine);
  final String id;
  final String engine;
  bool interfaceRejected = false;
  final previousIp = VpnIpChannel.instance.value;
  final previousSelection = VpnServerChannel.instance.value;
  final done = Completer<void>();
  bool cancelled = false;
  bool superseded = false;
  bool serviceGone = false;
  bool serviceUnanswered = false;
  Future<void>? cleanup;
  bool unanswered = false;
  String? failureText;
  bool losesRules = false;
}

class _TunnelSpec {
  final List<String> addresses;
  final List<String> routes;
  final List<String> dns;
  final int mtu;
  final String splitType;
  final List<String> apps;

  const _TunnelSpec({
    required this.addresses,
    required this.routes,
    required this.dns,
    required this.mtu,
    required this.splitType,
    required this.apps,
  });
}

class _AsyncMutex {
  Future<void>? _current;
  Completer<void>? _completer;

  Future<T> runExclusive<T>(Future<T> Function() action) async {
    while (_current != null) {
      try {
        await _current;
      } catch (_) {}
    }
    _completer = Completer<void>();
    _current = _completer!.future;
    try {
      return await action();
    } finally {
      final c = _completer;
      _completer = null;
      _current = null;
      c?.complete();
    }
  }
}
