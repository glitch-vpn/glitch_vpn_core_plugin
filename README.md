# glitch_vpn_core

[![CI](https://github.com/glitch-vpn/glitch_vpn_core_plugin/actions/workflows/ci.yml/badge.svg)](https://github.com/glitch-vpn/glitch_vpn_core_plugin/actions/workflows/ci.yml)

A Flutter plugin for building VPN clients. You write the app; the plugin brings
up the tunnel, routes traffic and streams back what a UI needs to show — status,
speed, the server you are on, the exit IP as seen from outside.

One Dart API drives two protocol engines — **Xray** (VLESS, VMess, Trojan,
Shadowsocks) and **mihomo** (Hysteria2, TUIC, AnyTLS, WireGuard, AmneziaWG) — on
Android, Windows and Linux. Switching engines is a parameter, not a rewrite.

```dart
await GlitchVpnCore.initialize();
GlitchVpnCore.instance.onStatusChanged.listen((s) => print(s.status));

await GlitchVpnCore.instance.connect(
  engine: VpnEngine.xray,
  config: 'vless://…',
  // The Android notification's words, in your app's language.
  notification: const VpnNotificationTexts(
    title: 'My VPN',
    channel: 'Connection status',
    connecting: 'Connecting…',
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
  ),
);
```

`connect` also takes the liveness timings, each a nullable int of seconds where
null keeps the core's default and an out-of-range value is ignored by the core:
`livenessIntervalSec` (idle probe period, 10..300, 30), `livenessProbeTimeoutSec`
(2..30, 8), `livenessQuickIntervalSec` (retry after a failed probe, and spacing
while down, 1..30, 2), `livenessSilenceSec` (sent but nothing back, 1..30, 3) and
`livenessStallSec` (wait before a second probe beside a stalled one, 1..30, 3).
The core decides by the tunnel's own traffic and probes only in silence.

Ordered routing tiers that can send a site to a named server, a balanced group or a
chain of hops, fake-ip DNS, split tunneling, balancer pools, a loopback
proxy mode that needs no admin rights, and session restore when the app
relaunches over a live tunnel — all through the same call.

## Documentation

* **[Getting Started](https://github.com/glitch-vpn/glitch_vpn_core_plugin/wiki/Getting-Started)** — install, connect, and the
  platform setup each OS needs
* **[Bottlenecks](https://github.com/glitch-vpn/glitch_vpn_core_plugin/wiki/Bottlenecks)** — limits and behaviour worth knowing
  before you build a screen around it
* **[Benchmarks](https://github.com/glitch-vpn/glitch_vpn_core_plugin/wiki/Benchmarks)** — app size, memory, startup
* **[For Maintainers](https://github.com/glitch-vpn/glitch_vpn_core_plugin/wiki/For-Maintainers)** — working on the plugin itself

The app under `example/` exercises the whole API and doubles as a test client.

## Profiling the core

The core serves Go's `net/http/pprof` and expvar, without credentials, only
when the app is built with an address for it:

```sh
flutter run --dart-define=GLITCH_PPROF_ADDR=127.0.0.1:6060
```

Without the define, no build opens the port. On Windows with the installed
service, the profiler runs in the app's process, not in the service that runs
the engines.

## Contributing

Help is most useful on iOS/macOS support, on split tunneling and per-process
routing across platforms, and on testing the routing and DNS paths — the places
where a wrong rule is a leak rather than a bug report.

`flutter test` needs no native library and runs anywhere; the example app is
the fastest way to see a change work end to end. What we ask of a change is in
[For Maintainers](https://github.com/glitch-vpn/glitch_vpn_core_plugin/wiki/For-Maintainers), including how we work with LLM
assistance — openly, and held to the same gate as anything else.

## License

Plugin: MIT ([LICENSE](LICENSE)). The loaded core binaries are a separate work —
compositions containing xray or mihomo are GPL-3.0. See the [core repo](https://github.com/glitch-vpn/libglitchcore) for
per-composition attribution. The licence of every Go module the pinned core links ships with the
plugin as an asset, `coreGoModuleNoticesAsset`, for an app's licences page.
