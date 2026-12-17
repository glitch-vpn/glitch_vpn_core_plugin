# Traffic block

Windows only. `GlitchVpnCore.setTrafficBlock` is the PC-wide kill switch.
It is a setting of the machine, not of a tunnel: disconnect, quit and a
reboot leave a kept block on. Off Windows the call returns
`TrafficBlockResult.unsupported` and does not call the core.

Check `GlitchVpnCore.trafficBlockSupported()` first. It is true when the
core reports the `trafficBlock` feature. An older core, and a core built
off Windows, omit it.

```dart
final result = await GlitchVpnCore.setTrafficBlock(
  on: true,
  localNetworks: true, // the default: local networks stay reachable
  keepWithinSeconds: 15, // 1 to 60; the block is already on while it waits
);

// 601 carries trial. This keeps that turn-on.
await GlitchVpnCore.setTrafficBlock(on: true, keepTrial: event.trial);

await GlitchVpnCore.setTrafficBlock(on: false);
```

`localNetworks` defaults to true. `keepWithinSeconds` makes a turn-on wait
for a keep: the block is applied at once, and event 601 carries
`awaitingKeep` (the seconds left on the service's clock) and `trial`.
`keepTrial` set is a keep of that trial. It is sent only when `on` is true;
with `on` false the call is a turn-off and names no keep. `keepTrial` and
`trial` are ints. The core caps a trial at 2^53-1, so it fits. A keep sent
together with `keepWithinSeconds` is a bad request. The service holds the
timer. With no keep in time it puts the block back, and the event for that
has `notKept` set.

A debug build runs the core in-process. `SetTrafficBlock` there answers
`noService` and no 601 comes. The hands-on check needs a profile or release
example against an installed service.

`TrafficBlockResult` is the core's code:

* `applied` (0) — the change was taken.
* `failed` (1) — it could not be applied. Event 601 carries `error`.
* `badRequest` (2) — the request was refused.
* `unsupported` (3) — this platform, or a core without the call.
* `noService` (4) — the Windows service cannot be reached. The block is
  not installed in an app process.
* `needsRestart` (5) — the service needs a restart. Nothing new was
  installed.
* `notAutomatic` (6) — the service is not set to start automatically.
  Nothing new was installed.

A code outside that list is `failed`.

## Between two sessions

`connect(replace: true)` over a tunnel of the Windows service has the service
hold the traffic outside the tunnel until the new session is up, by the same
rules and with the block on or off. `localNetworks` is the last 601's, or true
before the first. The hold ends when the new session is up or its start fails,
when the replace is given up, with the service's process, and after 30 seconds.
Guests of the PC's hotspot and WSL reach nothing meanwhile. No event speaks of
it, and 601 does not change.

The replace goes on when the service cannot hold the traffic: an older core, a
service that needs a restart, filters that were refused. A debug build, which
runs the core in-process, and a replace of a proxy session ask for nothing.

## Event 601

`onTrafficBlockChanged`, `trafficBlockListenable` and `trafficBlock` carry
`TrafficBlockEvent`:

* `on` — the block-all filters are in effect. Draw the switch from this,
  not from the request that was sent. A 601 whose `on` is not a boolean is
  dropped.
* `localNetworks` — local networks are left reachable.
* `error` — null when the core sent none.
* `awaitingKeep` — seconds left while a turn-on waits to be kept, null
  when it is not waiting.
* `trial` — the id a keep sends back, an int the core caps at 2^53-1, null
  when there is none. Zero and a value that is not a non-negative integer
  are absent.
* `notKept` — a turn-on the service put back, on that one event.

The core sends 601 after every change, a repeat of the same state included,
at service start, and again when a status port is registered, which
`initialize()` does. `trafficBlock` is null until the first event. A
disconnect does not clear it.
