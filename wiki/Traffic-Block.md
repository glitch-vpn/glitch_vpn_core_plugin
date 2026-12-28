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

## One connection past the block

`openFetchPass(host, port, servers:)` lets one TCP connection to a public host out while
the block stands and no tunnel works, for a download the user has just allowed.
No filter changes, nothing is stored, and no 601 comes.
`fetchPassSupported()` says whether the core has the call.

```dart
final pass = await GlitchVpnCore.openFetchPass(
  'example.com',
  443,
  servers: const [], // the DNS servers the user chose
);
// Connect to FetchPass.host:pass.port as a SOCKS5 client with pass.user and
// pass.password, and CONNECT to the same host and port.
final reply = FetchPassReply.fromCode(replyCode); // the second byte
```

The pass is a SOCKS5 listener on `127.0.0.1` with a login of its own.
`pass.address` is `socks5://user:password@127.0.0.1:port`, so keep it out of
logs (`toString` leaves the login out). It lives 10 seconds, and the first
client with the login takes it. A client has 2 seconds from connecting to send
the greeting, the login and the CONNECT. Call `initialize()` first: it settles
whether the service is used. Pass an IPv6 address without brackets. Send
nothing before the reply to the CONNECT: an early byte ends the pass.

The service asks the machine's own DNS for the host first. Where that gives no
address it asks `servers`, the DNS servers the user or a profile chose (the first
eight), or Cloudflare and Google over HTTPS when the list is empty.

Close the socket to end the pass. There is no other close. The service ends it
at a connect, a change of session, any `setTrafficBlock`, another active user,
sleep and after 2 minutes. That looks the same as a host that hung up, so check
that the download is whole. One pass is open at a time.

It is a plain TCP stream outside the tunnel: the host sees the real IP address,
and the network sees the host. The service does not know what it carries or
whether the user allowed it. That is for the app to hold to.

A pass that does not open throws a `PlatformException`:

* `FETCH_PASS_UNSUPPORTED` — not Windows, or a core without the call.
* `FETCH_PASS_NO_SERVICE` — the service does not run, or the app runs the core
  in-process, as a debug build does.
* `FETCH_PASS_BAD_REQUEST` — the host or the port cannot be used.
* `FETCH_PASS_FAILED` — anything else.

Whether the service allows the pass is known only from the reply to the CONNECT,
within about 12 seconds. `FetchPassReply` names it:

* `carried` (0x00) — the connection stands.
* `wrongTarget` (0x01) — the CONNECT named another host or port, an
  invalid host or port 0.
* `offline` (0x80) — there is no network outside the tunnel.
* `noService` (0x81) — the service is gone, silent, older than this call, or it
  denied the caller.
* `refused` (0x83) — the block is off or waits to be kept, a session starts,
  changes or may still carry traffic, or another pass is open.
* `addressRejected` (0x85) — the host has only addresses that are not public.
* `ended` (0x87) — the pass ended before the host answered.
* `unreachable` (0x88) — the host has no address, or none answered.
* `unknown` — a code outside this list.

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
* `linkRelay` — the service opens [link relays](Getting-Started#a-download-through-one-server)
  past the block. False from a service that cannot.

The core sends 601 after every change, a repeat of the same state included,
at service start, and again when a status port is registered, which
`initialize()` does. `trafficBlock` is null until the first event. A
disconnect does not clear it.
