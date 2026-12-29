# Getting Started

## Install

```yaml
dependencies:
  glitch_vpn_core:
    git:
      url: https://github.com/glitch-vpn/glitch_vpn_core_plugin.git
      ref: v0.2.61
```

Pin a release tag; a branch name moves under you. Each tag carries the core
release it was built against.

The native library is not in git. `flutter build` downloads the release pinned
in the plugin's `pubspec.yaml` and bundles it — nothing to install by hand.

## Connect

```dart
final core = GlitchVpnCore.instance;
await GlitchVpnCore.initialize();          // idempotent; call on every UI restore

core.onStatusChanged.listen((s) => setState(() => _status = s.status));
core.onStatsChanged.listen((s) => print('${s.downloadBytes}/${s.uploadBytes}'));
core.onServerSelectionChanged.listen((s) => print('via ${s.selected?.displayName}'));
core.onExternalIpChanged.listen((ip) => print('${ip.ipv4} / ${ip.ipv6}'));

// The Android notification's words, in your app's language.
const texts = VpnNotificationTexts(
  title: 'My VPN',
  channel: 'Connection status',
  connecting: 'Connecting…',
  reconnecting: 'Reconnecting…',   // optional: shown while the link is down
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

await core.connect(
  engine: VpnEngine.xray,
  config: 'vless://…',                     // a share link; AmneziaWG and WireGuard take INI or awg://
  notification: texts,
  routing: const VpnRouting(
    tiers: [
      VpnRoutingTier(
        direct: ['geoip:ru', 'speedtest.net'],
        block: ['geosite:category-ads-all'],
      ),
    ],
    localNetworksDirect: true,
  ),
  dns: const VpnDns(mode: VpnDnsMode.fakeIp, servers: ['1.1.1.1']),
);

await core.disconnect();
```

Several links in one `config` (newline-separated) make a balancer pool; pick a
strategy with `balancerStrategy` and let `onServerSelectionChanged` tell the UI
which server won.

`connect()` throws a `PlatformException` when the start is refused, and its
`code` says why; the method lists them all. `BUSY` leaves the session in
progress and its status alone, as does a replace refused before it begins.
[`inPlaceOf`](#only-in-place) sends no status with its refusals.
`REPLACE_CANCELLED` is a disconnect
([Replacing a session](#replacing-a-session)). Every other refusal also sets `onStatusChanged`
to error: for the plugin's own checks (`ENGINE_NOT_IN_BUILD`,
`UNSUPPORTED_STRATEGY`, `ELEVATION_REQUIRED`, `SERVICE_NOT_RUNNING`, ...) the
status reason is the exception's message. For Android's codes
(`DENIED`, `CONSENT_CLOSED_AT_ONCE`, `FOREGROUND_SERVICE_START_NOT_ALLOWED`,
...) and the engines'
`*_START_FAILED` the exception keeps its source's message, and the status
names the platform's code or the core's result. `CONSENT_CLOSED_AT_ONCE` is
the consent activity finishing cancelled within 500 ms, which is another
app set as always-on VPN. A later cancel stays `DENIED`. A start
the core accepts can still fail afterwards — a bad link, missing geo files,
a failed handshake — and that failure arrives on `onStatusChanged` only.

`configure(tunMtu:)` or `GlitchVpnCoreConfig.tunMtu` sets the tunnel's packet
size. The default is 1420.

`initialize()` does no network I/O and no work you have to sequence around. It
also restores state: called over a session that is still up — after a hot
restart, an app relaunch, or against the Windows service — it replays the
connected status, the server, the exit IP and the stats stream, so a fresh UI
comes back in sync without reconnecting.

### Replacing a session

```dart
await core.connect(engine: engine, config: otherLink, notification: texts, replace: true);
```

`replace: true` puts a session in the place of the running one: another server,
another engine, other routing, a tunnel instead of a proxy or a proxy instead of
a tunnel. Everything else about the call is `connect`. With no session running
it is a plain connect. Without `replace`, a `connect()` over a running session
throws `BUSY`.

Where the loaded core reports the `sessionSwapId` capability and the standing
tunnel can carry the new session, the core changes the session under that
tunnel. The status stays `connected`. `VpnStatusUpdate.switching` names the
engine being asked for, from the change's `switching` until its `switched` or
`failed`. `onSessionChange` (event 510) carries each step. The order when it
works is `switching`, then 304 where the app has paths of its own, then 302
for the new server, then `switched`, then 303 once the link is up. Stats (300)
keep arriving: until `switched` they are the old session's, and from
`switched` the counters and the duration start again from nothing. The
previous exit address is cleared at `switched`. The core closes the old engine and
all its connections, including direct ones, before starting the next one.
New connections
wait in the tunnel. Datagrams queue while there is room. On Android the service
keeps the interface, the foreground, the notification and the wake lock, and
its phase stays connected. Android requires the `androidSessionGuard`
capability. The service binds the request ID to its held interface and resolves
the effective app UIDs. The core asks the service to confirm the same request,
VPN permission, interface and app UIDs immediately before it lets traffic
through the new engine or a restored engine. When that confirmation fails,
the core tears down the session and reports `interface`. The status becomes
`error` and `connect()` throws `SWAP_INTERFACE_CHANGED`.

A new engine that does not start sends `switching`, then `failed` with reason
`start` and a `text`. `connect()` throws `SWAP_FAILED` and the message is that
text. The previous configuration is running again, keeping its counters,
duration and last exit address. Connections closed by the change stay closed.
If the previous configuration cannot start either, the change fails with
reason `restore`, the status becomes `error` and
`connect()` throws `SWAP_RESTORE_FAILED`.

Import `package:glitch_vpn_core/vpn_session_change_channel.dart` and switch on
the `VpnSessionChange` from `onSessionChange`. The steps are
`VpnSessionChangeSwitching`, `VpnSessionChangeSwitched` and
`VpnSessionChangeFailed`. Only the failed step carries a
`VpnSessionChangeReason` and optional `text`. Its `reason.endsSession` is true
for `restore` and `interface`. Only `start` and
`rules` make `reason.leavesPreviousSessionRunning` true. Both predicates are false for
`superseded` because the later request determines the outcome.

Each step carries a request ID. A replay reports the active engine, the open
change and the latest outcome together (event 511). If neither the events nor
the replay establish the outcome, the call throws `SWAP_UNANSWERED` with
the request ID in `details`. A later matching result can still arrive on
`onSessionChange` if the caller has not replaced or stopped the session.
`failed` with reason `superseded` means a later
`connect(replace: true)` took this call's place: this call throws
`SWAP_SUPERSEDED`, and the later call is the one whose end matters.
`disconnect()` while a change is open throws `REPLACE_CANCELLED` from the call
that was waiting, the status goes to `disconnected`, and no 510 follows the
stop.

The core answers that the tunnel cannot stand — no session is up, either
session is a proxy, the packet size, `disableIPv6` or `localNetworksDirect`
differs, the tun2socks build differs, or the Windows service is older than the
feature — with `EngineStart` result 3 and no event. The plugin then does the
stop and start below. A core whose capabilities omit `sessionSwapId` is not
asked. Android also uses this path when it cannot bind a guard for the requested
interface, or the core omits `androidSessionGuard`.

The plugin's own checks of the arguments come first, and on Android whether
always-on allows a proxy. A refusal there throws its code and changes nothing:
the running session goes on, and no status is sent.

With `inPlaceOf`, a change that cannot be made under the standing tunnel is
refused at this point instead ([Only in place](#only-in-place)).

When the change is not under the standing tunnel, the order is the one below,
all of it under the lock that serialises connects and disconnects. The status
goes `connected` to `connecting` to `connected`, never through `disconnected`,
and the previous session's server, exit IP and stats are cleared as it starts.

1. The status goes to `connecting`. On Android the service's phase does too; its
   foreground, notification, wake lock and interface stay.
2. On Windows, over a tunnel the service runs, the service is asked to hold the
   traffic outside the tunnel ([Traffic block](Traffic-Block#between-two-sessions)).
   The old engine stops and its stop is awaited, for 15 seconds at most. It
   closes its own copy of the TUN descriptor. The service's descriptor stays
   open with nobody reading it, so what enters the tunnel waits or is dropped.
3. After the old engine has released its copy, Android reuses an unchanged
   interface or establishes a fresh one before the service closes the old
   descriptor. If the old engine still holds its copy, or Android may keep
   stale UID ranges for the same app list, the replace ends with a tunnel
   error. For a proxy the old descriptor stays open.
4. The new engine starts. The core's events from step 1 to here are the old
   session's and are dropped. When the old engine has not ended in step 2, they
   are dropped until the new engine's first event, and an error after that ends
   the new session only if the core then runs no engine.
5. The new engine runs and the status goes to `connected`. If it is a proxy that
   took a tunnel's place, the service closes the tunnel's descriptor as soon as
   it sees the engine run.

Only the Android service closes a descriptor: in step 3, in step 5, and at the
end of the session that holds it. Such an end is a disconnect, an engine's
failure, a replace that failed, the notification's Disconnect or a revoke left
unanswered, or 30 seconds after step 1 with no new session. An end the service
makes because nobody else did also asks the core to stop the session's engine.
An end carries the number of its session, and the service ignores one that names
an earlier session.

A replace that fails at any of these steps ends as a connect that fails: the
status says `error`, once, and nothing is left running. `disconnect()` during a
replace ends both sessions. Until step 4 the new engine is not started and
`connect()` throws `REPLACE_CANCELLED` with the status `disconnected`; later,
the new session is stopped like any other.

#### Only in place

```dart
final mark = core.sessionMark;
if (mark != null) {
  await core.connect(engine: engine, config: config, notification: texts, replace: true, inPlaceOf: mark);
}
```

For a change nobody pressed for, such as taking up routing that became ready
while the session runs. The new session takes the place of the one `mark` names,
under its standing tunnel, or the call throws `SWAP_NOT_POSSIBLE` and nothing
happens. It never starts a session that is not running, never does the stop and
start above and never asks for administrator rights. What it refuses before the
core has taken the change sends no status.

`sessionMark` names the running session. Each start, each switch and each return
to the previous session gives it another. The core tells it just after
`connected` (event 511) with no status to follow, so listen to
`onSessionMarkChanged` or `sessionMarkListenable`. It is null while no session
is connected or a change is open, for a proxy, and with a core or a Windows
service that sends no `swapOf` in events 510 and 511. Take it when you decide that the running
session should change, not just before the call: the core compares it with the
session it runs, and refuses if another has begun since.

A new geo file can hold a list the engine cannot read, and the change would cost
the user the rules on it. `mayLack` names the lists the new session may go
without, as this call's rules name them (`geosite:ads`, `geoip:cn`): those that
`unreadGeoLists` says are out now, or none. The core then reads the new files
before it touches the running engine. Where another list would be out, the change
fails with reason `rules`, `connect()` throws `SWAP_LOSES_RULES`, and the session
and its connections go on.

`SWAP_NOT_POSSIBLE` also comes when `disconnect()` was called, another change is
open, either session is a proxy, the core answers that the tunnel cannot stand
or could not be asked, Android cannot bind a guard for the interface or has
cancelled the system start that makes the call, or the Windows service that has
the session does not run. It is the one code for all of these: only bad
arguments keep their own.

Once the core has taken the change, the call ends like any other change under
the standing tunnel: `SWAP_FAILED` with the previous session running again,
`SWAP_RESTORE_FAILED`, `SWAP_INTERFACE_CHANGED`, `SWAP_UNANSWERED`,
`SWAP_SUPERSEDED` or `REPLACE_CANCELLED`. The session's connections are closed
whether the new engine starts or not.

#### Which changes keep the Android interface

A guarded switch under the standing tunnel keeps the interface. Another server,
another engine and other routing rules keep it, and so does `dnsAddress`. The
core is told that address. Android is told the tunnel's own resolver,
`198.18.0.2` when IPv4 is available or `fdfe:dcba:9876::2` on an IPv6-only
interface. The resolver answers A and AAAA queries and has a dedicated
route. Under a standing tunnel, new connections wait while
the engine restarts. Applications reopen their previous connections.

Another interface is needed when one of these differs:

* the split tunnel: its kind, its apps, or one of those apps installed or
  installed again since the interface was established
* `disableIPv6`, which takes the IPv6 address and route off the interface
* `tunMtu`, which defaults to 1420
* `localNetworksDirect`, which the core refuses to change under the standing
  tunnel

When the interface changes, the old descriptor stays open while Android
moves the routes to the new interface.


## Routing

Rules are ordered tiers, evaluated first to last: a specific rule in tier 1
wins over a broad one in tier 2, whatever their outcomes. Within a tier a site
named on its own is an exception to a broader entry of another outcome (`full:`
before `domain:` before `keyword:`/`regexp:` before `geosite:`; an IP or CIDR
before `geoip:`), a block yields only to a more specific entry of its own kind,
and at equal rank block beats direct beats proxy.

```dart
routing: const VpnRouting(
  tiers: [
    VpnRoutingTier(proxy: ['domain:vk.ru']),   // this one wins…
    VpnRoutingTier(direct: ['domain:ru']),     // …over the whole .ru zone
  ],
),
```

Matchers: `geoip:cn`, `geosite:category-ads-all`, `domain:example.com` (the
zone and its subdomains), `full:exact.host`, `keyword:str`, `regexp:expr`,
`process:App.exe`, or a bare IP/CIDR. Plus `localNetworksDirect`,
`disableIPv6` and `disableUDP` as switches above every tier. On Android, IPv6
goes through the tunnel unless `disableIPv6` is set, and is then blocked rather
than let past it. A country that should bypass the tunnel is a
`geoip:<cc>` entry in a tier's `direct` list; there is no separate country
option.

### Named servers, groups and chains

A tier's `routes` send what they match to a named target instead of the
session's server. Targets live in `VpnRouting.targets`; an id is 1 to 16
characters of `a-z0-9`, unique across servers, groups and chains.

```dart
routing: const VpnRouting(
  targets: VpnRouteTargets(
    servers: [
      VpnRouteServer(id: 'de', link: 'vless://…'),
      VpnRouteServer(id: 'nl', link: 'vless://…'),
    ],
    groups: [VpnRouteGroup(id: 'eu', servers: ['de', 'nl'])],  // balanced
    chains: [VpnRouteChain(id: 'hop', hops: ['de', 'nl'])],    // de, then nl exits
  ),
  tiers: [
    VpnRoutingTier(
      routes: [
        VpnRoute(to: 'hop', match: ['domain:example.com']),
        VpnRoute(to: 'eu', match: ['geosite:netflix']),
      ],
    ),
  ],
),
```

Within a tier: block, then direct, then routes in list order, then proxy. A
route takes no `process:` matcher. A group balances with the session's
`balancerStrategy`; a chain is 2 to 4 servers, the first dialled directly and
each later one through the one before it, the last exiting.

Check `GlitchVpnCore.routeTargetsSupported()` first: an older core refuses the
fields. `connect()` validates the set as the core does and refuses with
`INVALID_ROUTING` (the message names the id or rule) or
`ROUTE_TARGETS_NOT_IN_BUILD`.

Geo matchers need geoip.dat/geosite.dat — you supply them, see below.

## Platform setup

**Android.** Both session kinds run in a foreground service with a live
notification and support headless Disconnect after the app is swiped away.
Ask for notification permission with `requestNotificationPermission`. Pass
the app's title, other texts and traffic units to
`connect(notification: VpnNotificationTexts(...))`.

If the launcher can hide the app name, call
`GlitchVpnService.setNeutralSessionName("VPN")` on Android's main thread
from `Application.onCreate` and when changing the launcher identity.
The notification uses the tunnel state immediately. Pass `null` to restore
the usual title. In VPN settings, the session keeps its name while the
interface stays open, even across changes of server, engine or rules.
The new name takes effect when Android opens the next tunnel. Disconnect
followed by Connect always opens a new tunnel.
Android still displays the installed app label. Use unbranded channel and
action text.

When a process dies with a tunnel or proxy up, Android normally restarts the
service about a second later with the reason `restart`. Android can drop this
start when it binds the app's quick settings tile first. On Android 11 and
later the plugin asks again if the next process starts within a minute and
Android identifies the death of the process that held the session. Opening
the app during that minute can trigger recovery even if automatic connection
on launch is off. A Disconnect, force stop, update or reboot ends that request.

Android 8 to 10 lack this check. Recovery also needs a new process. A device's
autostart restrictions can prevent one, leaving the tile unchanged. On Android
12 and later a background start can be refused, particularly for a proxy
without VPN consent. If the handler never starts, there is no callback.
Open the app to check the connection and reconnect if needed.

`updateNotification` changes the texts or the line under the title mid-session. The
counter shows this app's network traffic since the session started, including
proxied and direct engine traffic, protocol overhead and app fetches.
`onStatsChanged` counts the proxied traffic only. While the link is down the
notification shows `reconnecting`, or `connecting` when the app gives none.
Both engines follow network changes. A tunnel follows the network beneath the
VPN and a proxy follows the app's default network. The app package is excluded
from its own tunnel, so the engine resolves the exit IP.

`GlitchVpnCore.sessionKind()` reads the Android service's held session
(`VpnSessionKind.tunnel`, `VpnSessionKind.proxy`, or null), including after a
reattach. `GlitchVpnCore.onNetworkBlocked` observes whether Android blocks the
app's access to its default network, for example under another VPN's lockdown.
It registers a callback only while listened to on Android 10 and later. Earlier
versions and other platforms report false once per observation.

Native code of the app, a quick settings tile or a launcher shortcut among
them, reads the session's phase from any thread of the app's process with
`GlitchVpnService.phase`: `Idle`, `Connecting`, `Connected`, `LinkLost` or
`Disconnecting`. It starts `Connecting` with the service's start, and ends
`Idle` when the service has stopped, whatever ended the session: the app, the
notification, another VPN taking over, a proxy whose engine ended. A start Android refuses,
or the app declines, ends `Idle` too. `LinkLost` is the core reporting the
link down while the session is up. Each change, and the stop, is announced by
an explicit broadcast inside the app's package, `com.glitch_vpn.core.SESSION_PHASE`,
which is not exported and carries no extras: the receiver reads
`GlitchVpnService.phase`. A running session is polled once a second while the
screen is on and every 15 seconds while it is off, which also reads
`LinkLost`; a screen turning on polls at once.

`registerDisconnectPressedHandler` runs for the notification's Disconnect
and when Android revokes a tunnel. A proxy stays up if another VPN starts.
The handler takes a `VpnDisconnectSource`:
`notification` is the notification's Disconnect, `takenOver` is a VPN
network that is the default after the revoke (another VPN app established
its own), and `revoked` is the wait ending with no VPN network as the
default: none within two seconds, or one on the first look that then
dropped. That is the user turning the VPN off, and also another VPN that
excludes this app, so its network cannot be seen. A source this version
does not name is `notification`. The stored handler is a top-level or
static function marked
`@pragma('vm:entry-point')`: the plugin keeps its callback handle and calls
it when no isolate is up, including a system start's isolate, and passes
the same source, so the app can record why the session stopped. Without the
pragma a release build finds nothing and disconnects on its own.
Registering a closure clears a handle stored earlier, and the closure runs
only in the isolate that registered it. The handler should disconnect. If it
returns with the session still up, throws, or runs longer than 8 seconds,
the plugin disconnects itself. Null clears the handle.

Android can also start the service itself. Always-on requests a VPN tunnel,
and Android restarts a session's service after its process dies. Boot after the
first unlock and package replacement can start it if the app enables
start-with-system. The plugin passes the reason to the app's registered
handler so it can reconnect or decline. A quick settings tile or a launcher
shortcut starts the same handler with a foreground start of `GlitchVpnService`
whose action is `GlitchVpnService.ACTION_QUICK_START`.

```dart
@pragma('vm:entry-point')
Future<void> onSystemStart(VpnSystemStart start) async {
  // Read the last selection. proxyPort is null for a tunnel.
  if (start == VpnSystemStart.alwaysOn && proxyPort != null) return;
  await GlitchVpnCore.instance.connect(
    engine: engine,
    config: link,
    notification: texts,
    proxyPort: proxyPort,
  );
}

await GlitchVpnCore.registerSystemStartHandler(onSystemStart);   // once, at startup
```

A native tile or shortcut that showed Disconnect can call
`GlitchVpnService.disconnectFromQuickAction(context)` on the main thread even
before the service starts. This also cancels a queued restart.

A Disconnect while the handler is still preparing, from the notification or
`disconnect()`, cancels that start. Nothing connects after it: the service
leaves the foreground at once, and a `connect()` the handler makes later throws
`SYSTEM_START_CANCELLED`, which is not a failure and leaves the status as it
was. The registered disconnect handler still runs, and the plugin does not
disconnect after it. A start asked after the cancel runs its handler as usual.
A handler that stores a choice before it connects, for example that a session is
wanted, asks `systemStartStands()` just before it writes: false means that the
start was cancelled, and that it should return.
When Android gives the VPN to another app while the handler is still preparing,
`connect()` throws `SYSTEM_START_CANCELLED` from that moment. The service stops and
the disconnect handler runs once the source is known, within two seconds.

The app can be opened while the handler's isolate is still at work. From then on
the core's events go to the UI's isolate, and back to the handler's when the
UI's engine is destroyed. The handler's isolate still gets `connected` for the
start it made. When that start ends any other way, or the UI connects a session
of its own, the handler's engine is destroyed, and code that waits for the
status does not run on. A disconnect handler that runs in that isolate is
waited for first.

A `restart` does not take the VPN from another app: with any VPN network up, a
tunnel's `connect()` throws `ANOTHER_VPN_ACTIVE`. Android does not tell whose
network it is, so a VPN in a work profile counts too. Where the other VPN shows
no network yet, or the user has withdrawn the consent, it throws `TUN_ERROR`; no
consent dialog opens. If the session of a restart was not connected for 60
seconds and the process dies again, the service stops without running the
handler, until a session is started any other way.

A session the user ended does not come back, wherever in the disconnect the
process dies: the plugin stores the end when the notification's Disconnect
reaches its service, when Android says it took the VPN away, and when
`disconnect()` is called, before that waits for a `connect()` under way. A
quick action pressed while a restart is preparing makes it a `quickAction`.

A quick action pressed while a session is being disconnected waits for the end
of that session and then runs the handler. `phase` goes from `Disconnecting` to
`Connecting`, without `Idle`. Several presses are one start. Another Disconnect,
from the notification or `disconnect()`, takes it back, and so does another VPN
taking over. It is dropped too when the core refuses the stop or does not
finish it in time. An app's disconnect handler that calls `disconnect()` in the UI's isolate
after the press counts as another Disconnect. Over a session that nobody is
ending, a quick action does nothing, and any other start does nothing in both
cases.

`start` is `alwaysOn`, `restart`, `boot`, `update` or `quickAction`. An unknown reason is
always-on. The handler runs in the UI's isolate when one is up, and
otherwise in a fresh one with none of the UI's state, so it calls
`configure()` itself. A handler can start a proxy on any of them but always-on.
If an always-on request arrives with proxy selected, the handler can return
without connecting to decline. Attempting a proxy for that request throws
`ALWAYS_ON_REQUIRES_VPN`, and so does replacing a tunnel with a proxy while
Android keeps this app always on. Below Android 10 the app cannot ask that, and
a tunnel an always-on request started counts as always on until it ends. With no
handler or session, the service stops.

Boot and package-replace stay off until the app enables them.
`setStartWithSystem` turns both receivers on or off, and throws when it
cannot. `startWithSystem` is whether both are enabled. Off Android the
switch does nothing and the read is false.
`GlitchVpnCore.alwaysOn()` reads the always-on and lockdown switches while a
tunnel runs.

`vpnPermissionGranted` is whether this app may open a tunnel without asking:
true, false, or null when the op cannot be read. `requestVpnPermission`
shows the consent dialog and answers `granted`, `refused`, or `closedAtOnce`.
`closedAtOnce` is the dialog finishing cancelled within 500 ms of opening,
which Android does when another app is the always-on VPN; a later cancel is
`refused`. A second call is `refused` only while a dialog this method opened
is still up, and a call with no activity attached, or whose activity closes
before the answer, is `refused` too. An answer that is not one of the three is
`refused`. `batteryState` is `unrestricted`, `restricted` or `optimized`, or
null when Android does not answer. Off Android the permission read is true, the request is `granted`,
and the battery state is unrestricted.

**Windows.** TUN mode needs elevation. By default, `initialize()` allows a
non-debug build to use the `GlitchVpnCore` system service. When the service is
available, `ensureAdmin()` can use it to avoid a UAC prompt. A portable copy
can call `initialize(useWindowsService: false)` to run the core in-process.
The first successful core initialization decides. Debug builds also run in-process.
For an in-process core, `ensureAdmin()` requests elevation even if the
service is installed. The example accepts `--dart-define=USE_WINDOWS_SERVICE=false`
to exercise that path. The build puts `glitch_vpn_core_service.exe` next to
the app's executable. The app installer registers the service.

When the service stops or restarts under a session, the session ends with the
status `error` and the reason `service stopped`, which stands until the next
connect or disconnect, or until the service turns out to run a session. The
logs' verbosity, the connection inspector and the memory limit your app set are
set again on the service that comes back.

A connect nobody is there to confirm passes `allowElevation: false`. It never
shows the administrator prompt and neither starts nor stops an engine in this
process: when the service does not run, or goes away during the start,
`connect()` throws `SERVICE_NOT_RUNNING` with the same status. With the default
`true`, a service that goes away during the start is `*_START_FAILED` with the
reason `service stopped`. Proxy mode and other platforms ignore the argument.

The service admits only LocalSystem, the Administrators and the user at the
console, on pipes it publishes under fresh names in
`HKLM\SOFTWARE\glitch_vpn_core` (it deletes the key when it stops); a plugin
and a service from either side of v0.2.20 do not talk to each other, so the
installer ships the service of the same release. The service runs the engines
out of `%ProgramData%\GlitchVpnCore`, a folder it creates for LocalSystem and
the Administrators alone (the installer should create it, so nobody else can
first); `geoAssetsDir` is only read there, and a folder that sits off a local
drive or is reached through a junction or a
symlink is refused.

**Linux.** TUN via the native adapter; same API, no service.

**Proxy mode.** `connect(proxyPort: 10808)` opens SOCKS5 and HTTP on the same
loopback port. On Android the service starts before the engine, with no VPN
consent. If Android disallows the foreground service start, `connect` throws
`FOREGROUND_SERVICE_START_NOT_ALLOWED`. Both desktop engines run the proxy
in-process without elevation. Authentication is on by default and generated
credentials are available from `proxyCredentials` in the connecting isolate.

## Geo databases

The plugin neither bundles nor downloads geoip.dat/geosite.dat. Your app
provisions them — bundle as assets, or fetch on your own schedule — and points
the engine at the directory:

```dart
await core.connect(
  engine: VpnEngine.xray,
  config: link,
  notification: texts,
  geoAssetsDir: r'C:\ProgramData\myapp\geo',   // absolute path
);
```

The directory is also mihomo's home for the session, where it keeps its
`cache.db`, so the engine has to be able to write there. Empty falls back to
the engine default: the directory of the core binary on Windows, and on
Android a private directory of the app's that holds no geo files. Linux has no
default, so mihomo there needs the path on every connect. With geo rules and no
usable files the connect fails loudly — nothing is downloaded behind your back.
`pickDirectory()` opens a folder picker on Windows if you want the user to
choose.

## A download through one server

`openLinkRelay(link)` opens a SOCKS5 listener on `127.0.0.1` whose connections
leave through that one link, with a login of its own: `relay.address` is
`socks5://user:password@127.0.0.1:port`, so keep it out of logs (`toString`
leaves the login out). It starts no session, asks for no VPN permission and
changes no status, so it works with a tunnel up, in proxy mode or with neither.
`linkRelaySupported()` says whether the core has the call; without it
`openLinkRelay` throws `LINK_RELAY_NOT_IN_BUILD`.

The relay closes itself after `idleSec` (60 by default) with no connection
open, counted from the open, and on `relay.close()`; a later connection to its
port is refused, with no event. A server addressed by a name is resolved at each
dial. On xray an unreachable server shows as a closed connection after the SOCKS
reply, and `timeoutMs` bounds a dial on mihomo only. Any other failure throws
`LINK_RELAY_FAILED` with the core's reason.

While the Windows [traffic block](Traffic-Block) is on and kept and there is no
session, the service carries the relay past the block, if the last 601 had
`linkRelay`. A change of the block or a start ends it: a relay kept for the next
download is opened again after either. The service refuses a link whose server is
reached without encryption (SOCKS5, plain HTTP, VLESS in the clear).

## What else is there

`GlitchVpnCore.measurePings(links)` starts on listen and streams url-test
results without connecting. Call `initialize()` first to attach the status
port for live results. Each result identifies the link by its zero-based
`index`. Take `.toList()` to collect results in delivery order, or cancel
the subscription to stop the run. A failed link carries its own `error`.
A refused run emits `PING_FAILED` with the core's reason and closes. An
uncancelled run that finishes with missing indices also emits `PING_FAILED`.
Omit `timeoutMs` for the core's 5000 ms timeout, and omit `concurrency`
or pass `0` to let the core choose from available memory.
Pass `checkCut: true` for a ping a person asked for: some networks let only the
first 16 to 20 KB of a connection to a server through, and such a server then
fails instead of showing a good latency. It costs some 30 KB more for each good
server and 12 to 20 seconds for a cut one, by its distance. Only Google's
`generate_204` pages, at `www.gstatic.com` (the default) and `www.google.com`,
are asked this way; any other `probeUrl` measures the latency alone.

`listInstalledApps` / `appIcons` / `pickExecutable` for building a
split-tunneling picker; `setConnectionInspector` for a per-connection event
stream; `setLogsVerbosity` and `setMemoryLimit`; `availableEngines()` to hide
what a given build does not contain; `getCoreVersions()` for the engines'
versions and the core's own (`core`, its release tag; null for a core older
than the one that reports it, and on Windows the build of the client DLL).
`xrayCore` and `mihomo` are each null for an engine the build lacks.

`checkLinks(links, fingerprint:)` asks which engine can build each link. It
does not dial or start an engine, it runs in the calling process on every
platform, and it does not need `initialize()`. `fingerprint` is the pool's.
Each result has an `xray` and a `mihomo` verdict: `carried` is the pool, and
`laterHop` is a named hop after the first, which can be true when `carried`
is false because a hop keeps the link's own fingerprint. A carried link
comes back as `LinkCheckCode.none` with an empty `wire`; a code this plugin
does not name is `LinkCheckCode.unknown` and `wire` still holds the core's
text. A request the core refuses throws `LINK_CHECK_FAILED`.

Log lines arrive on `onLogsChanged` once `setLogsVerbosity` turns them on. Each
`VpnLog` carries `at` (the core's time, in UTC), `level` (a `VpnLogLevel`:
debug, info, warn, error or fatal, as the engine that wrote the line gave it),
`component` (the engine or subsystem that wrote it, empty when none) and
`message`. A connection event's `at` is the core's time too; its `inbound` is
the listener the connection arrived on, and a connection a block rule refused
arrives with `status: rejected`.

The app under `example/` exercises the whole API and doubles as a test client.
