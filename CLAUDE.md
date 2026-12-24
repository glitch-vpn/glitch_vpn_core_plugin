# CLAUDE.md

Rules for agents working in this repository. These override default behaviour.

## 1. What this project is

glitch_vpn_core is a Flutter FFI plugin around the
[libglitchcore](https://github.com/glitch-vpn/libglitchcore) Go core. One Dart
API drives the xray / mihomo engines (AmneziaWG and WireGuard links run on mihomo) on Android, Windows and Linux. The
app repo (`Glitch-VPN/mobile`) consumes it as a pinned git dependency.

This plugin is about **connectivity, not UI**. The `example/` app is a test
client that must exercise the whole API; it uses plain Material and no design
system on purpose.

The local checkout of the core usually sits next to this repo at
`../libglitchcore` — read it when a question is about what the core actually
does.

### Decisions already made — do not re-litigate

| Topic | Decision |
|---|---|
| Native provisioning | `flutter build` downloads the core release pinned by `libglitchcore_version` + `libglitchcore_sha256` in `pubspec.yaml` (`android/build.gradle`, `windows/CMakeLists.txt`). Unreleased core: `LIBGLITCHCORE_LOCAL=/path/to/build_output/ffi` |
| FFI bindings | `lib/src/bindings_generated.dart` is ffigen output, committed; regenerated only when the core header changes (CI fails on drift). A PreToolUse hook blocks direct edits |
| Core communication | Events over the status port + `Opts` map on `EngineStart`. New core knobs should not need new bindings |
| Public API | Files under `lib/` imported directly — there is no barrel file. The facade is `GlitchVpnCore.instance` plus channel singletons |
| Transitions | connect/disconnect are serialized by `_AsyncMutex`; no additional queues |
| Language | Everything in the repo is **English** (code, comments, commits, docs) |
| Docs tone | Dry, human, no AI-writing tells, no product branding — technical names only |
| License | Plugin MIT; loaded core binaries are a separate work (GPL for xray/mihomo compositions) |

## 2. Hard rules

1. **Never edit `lib/src/bindings_generated.dart`.** It is generated; the fix
   is a new pinned header + `dart run ffigen`.
2. **The core contract is mirrored, not improvised.** Event codes in
   `GlitchVpnCoreFfiEventCode` match `internal/core/controller.go` consts by
   value; opts keys match the core's `optsFromRequest`; payload field names
   match the core structs' json tags. When either side changes, both repos
   change in the same working session.
3. **Event parsing never throws.** Payloads cross a process/language boundary
   — models expose `tryParse(String) → T?` and the dispatcher drops nulls.
   A malformed event must not kill the isolate.
4. **Session-scoped channels reset on session end.** Whatever is cached for
   the UI (status, server selection, external IP, stats) is cleared on
   disconnect/error and at the start of a new connect, or a new session shows
   the previous session's data.
5. **No secrets in logs.** Share links and configs carry credentials — never
   `debugPrint` a config, never embed one in an exception message or a
   notification.
6. **An engine-agnostic `connect()` option reaches both engine paths.**
   `_connectXrayCore` and `_connectMihomoCore` assemble opts separately; a
   param added to one and silently dropped in the other is how a knob goes
   dead on one engine.
7. **A feature is not done without the example app.** Core event → Dart API →
   example UI, one change. The owner verifies hands-on; an API without
   example plumbing is not checkable.
8. **Comments: prefer silence.** Public API dartdoc carries contracts (null
   semantics, units, when a stream fires); internals get a comment only for a
   non-obvious WHY or a trap. Never restate code.
9. **Report honestly.** If `flutter test` fails, say so with output. Never
   claim a check passed without running it.

## 3. Repository layout

```
lib/
  glitch_vpn_core.dart        # facade: connect/disconnect, opts assembly,
                              # _onCoreEvent dispatch, platform helpers
  glitch_vpn_core_ffi.dart    # FFI wrapper + GlitchVpnCoreFfiEventCode
  src/bindings_generated.dart # ffigen output - do not edit
  src/core_time.dart          # the core's `ts` → DateTime (logs, conn)
  vpn_status_channel.dart     # VpnStatus stream/listenable
  vpn_session_change_channel.dart # session change steps and failure reasons (510)
  vpn_stats_channel.dart      # traffic/memory/liveness stats
  vpn_logs_channel.dart       # structured logs
  vpn_conn_channel.dart       # connection inspector (opt-in)
  vpn_server_channel.dart     # connected server / balancer pick (302)
  vpn_ip_channel.dart         # external IPv4/IPv6 (303)
  vpn_hotspot_channel.dart     # Windows Wi-Fi hotspot (WinRT, unelevated)
  vpn_traffic_block_channel.dart # Windows traffic block (601)
android/  windows/            # platform glue: VpnService/TUN, UAC/service
linux/ ios/ macos/            # stubs (Linux engines still run via FFI)
example/                      # full-API test client
assets/                       # the core's Go module notices, copied at each bump
test/                         # pure Dart unit tests (no native library)
wiki/                         # user-facing docs (GitHub wiki page names);
                              # README stays short and links here
```

## 4. Core contract essentials

- Event codes: 300 stats, 301 statsError, 302 server, 303 ip, 304 own
  traffic, 400/401 logs, 402 conn, 500–507 engine lifecycle, 508 service
  reattached (the client subscribed to the service again), 509 service gone
  (its process ended), 510 session change (`switching` / `switched` /
  `failed`), 511 session snapshot (both with `leftOut`, the geo lists the
  session goes without: `VpnGeoListsChannel`), 600 hotspot sharing, 601 traffic block. Payload shapes live in
  the core's `CLAUDE.md` §4 — that table is canonical.
- On reattach (hot restart, app relaunch over a live tunnel, Windows service)
  the core **replays** connected + 302 + 303 + stats when the status port is
  registered — `initialize()` is all an app needs to restore state.
- The core has one status port, and on Android several isolates can want it:
  the interface, a system start's handler and a disconnect's. Each offers its
  port once (`offerCorePort`), and `CoreListener` hands the core the port of
  the one to hear it (`nativeSendEventsTo`): the interface shown last, then the
  handler of the start in progress, then any other. The core changes ports
  without a gap, so nobody is asked and nobody waits. What it sends before the
  offer is answered waits in the port (`CoreStatusPort`), and the first
  `initialize()` reads the running engine ahead of it. `connect()` and
  `disconnect()` never move the port. An isolate that wants a replay offers its
  port again, and gets one if it is the one that hears.
- An isolate names the session it opened when it reports to the Android
  service. One that hears the core while another opened the session held now
  means that one (`endedSession`), unless it is a disconnect's handler.
- The Android service learns from the core itself that its session is over. A
  start names the session in the opt `platformSession`, and once nothing
  starts, stops or runs the core calls `sessionOver` with that name, on a
  thread of its own and under its lock. The service lets go if the name is the
  current one and no replace is under way. So Dart does not finalize on 502 and
  504 there, and the isolate that takes them may die. It still finalizes, by
  name, what the core never accepted: a refused start, a 506, a stop past its
  limit. The service then tells every isolate with a port (`sessionEnded`). One
  that still holds the session, waits for its end or reads another isolate's
  start as `connecting` ends it, and forgets the proxy's login. A session opened
  by an isolate that died before the engine's start is let go after 60 s, also
  with an interface there that did not open it.
- An accepted `EngineStart` (0) does not say that the start stands. The core
  ends or skips, without an event, one for a session older than the newest it
  has a name for, and a disconnect can reach it before the start it is meant
  for. So on Android Dart asks the service after the answer (`holdsSession`),
  and if the session is gone stops it by name and ends the start.
- A system start's isolate lives for the session it opened. While the
  interface hears the core, the service tells that isolate that its start is up
  (`sessionConnected`). Every other end of the start destroys its engine: the
  session's end, a cancel whose handler has returned, and a session another
  engine opens. So code there that awaits the status does not run on. The one
  exception is a Disconnect whose handler runs there: the tunnel and the
  notification go at once, and the engine becomes that handler's, which has as
  long to finish as in an isolate of its own and asks for `over` as there.
- No isolate has to live for a stop. Where the service gives up on one (15 s
  after a Disconnect, 5 s after a revoke, 30 s into a replace) it stops the
  engine itself, by the session's name (`nativeStopSession`), and lets go
  without waiting for the answer: closing its descriptor ends no engine, since
  the core holds a copy. The call is queued on the core's thread
  (`callInTurn`), and a core without it is caught there.
- A disconnect's handler is started for one session and touches no other: by
  the time its isolate is up the next can have begun. It gets the session's
  number, stops the engine with `EngineStopSession`, which the core refuses
  once it has accepted a start with another name, and reports to the service by
  that number. Before the app's handler runs, `disconnectPressedSource` answers
  `over` if another session has begun, and nothing runs then.
- 508 and 509 are facts about the Windows service, not about a session.
  With `sessionSwapId`, 508 and an unanswered swap request ask for the
  session owner's 511. It carries the running engine, open change and last
  outcome at one revision. A successful reply from a legacy service yields
  `{"legacy":true}` in place of a snapshot. Missing replies leave the outcome
  unknown. Older libraries and confirmed legacy services use
  `_reconcileSession` under the transition lock. Result 2 of `EngineStart`
  and `EngineIsRunning` is a
  service that did not answer; `ActiveEngine` reads it as no engine, so no
  session is ended on its word.
- Proxy mode (`proxyPort`) has no TUN and no elevation.
- Validate `balancerStrategy`/`fingerprint`/`domainStrategy` via
  `balancerStrategiesFor` / `fingerprintsFor` / `domainStrategiesFor` before
  connecting.
- Geo assets are the app's responsibility: `connect(geoAssetsDir:)` points the
  engine at a caller-owned dir with geoip.dat/geosite.dat; the plugin neither
  downloads nor caches them, and `initialize()` performs no network I/O.
  The same dir is mihomo's home (it writes `cache.db`), and mihomo refuses a
  start without one; on Android a connect without `geoAssetsDir` names a private
  no-backup dir in its own opts. Never through `SetEnvVar`: the core keeps the
  folder of a session under way in `xray.location.asset`, which every isolate
  of the process shares.
- Android `prepareTunnel` returns a TUN fd; the whole app package is excluded
  from the VPN (`addDisallowedApplication`; in whitelist mode by leaving its UID
  out of the allowed list, with a fallback to the disallowed list when no
  eligible app is installed). An app rule the builder refuses fails the start.
  The service checks the resolved application rules around establishment before
  it records the interface for reuse. In-app HTTP stays outside the tunnel, so
  external-IP resolution happens core-side.
- Android starts the VpnService by itself (always-on, a sticky restart after
  a session's process died). That start never establishes a TUN: the
  app's system-start handler (`registerSystemStartHandler`) connects in a
  headless isolate, or the service stops. A TUN with no engine behind it is a
  black hole, worse under lockdown.
- A dying process closes its TUN first, and Android's VPN code unbinds the
  service before the death is handled. If that was the last binding with its
  intent, the service stays without a process: not restarted, its foreground
  notification up and not cancellable by the app. So while a tunnel is held the
  service is bound to itself with an equal intent (`bindToItself`), and Android
  restarts it after a second. A maker's Android that restarts nothing still
  takes the notification away. `LeftoverServiceCheck`, a provider, stops a
  service left all the same, at the start of the app's next process.
- SystemUI binds a quick settings tile again a second after the death too. If
  the process comes up for the tile first, its uid is new and idle, and Android
  stops the started services of an idle app, the one waiting for its restart
  among them (`Stopping service due to app idle`). Apps without battery limits
  are spared. From Android 11, `LeftoverServiceCheck` checks for a dropped
  restart off the main thread. The latest exit for this process name must
  match the stored pid and session time, within a minute and this boot.
  A listed restart is left to Android, with its record on disk, and looked for
  once more after 12 seconds. Android's own late restart is held to the same
  minute, and to the boot below Android 11, where nothing dates the death.
- `PluginPrefs` records the owner in a separate preference file so a failed
  commit can discard that file without losing handlers or notification texts.
  The next process takes the record into memory once. Android's sticky start
  and the provider's request compete for that same session. A restart stores
  `restarted` until 60 seconds connected allow another. Disconnect, revoke,
  terminal failure and session end clear the record and the pending request.
  Destroying a service ends only a claim of its own process: Android can create
  the service in the process after a death just to stop it as idle, before the
  check has run.
  A quick action can call `disconnectFromQuickAction` before a service exists.
- A `restart` never calls `VpnService.prepare`, which would take the VPN from
  the app that has it. With a VPN network up `prepareTunnel` refuses with
  `ANOTHER_VPN_ACTIVE`; one that shows no network yet makes `establish()`
  answer null, `TUN_ERROR`, and so does a withdrawn consent.
- An `ACTION_START` handed out again (`START_FLAG_RETRY`) has lost whoever would
  get its tunnel, and goes the way of a restart.
- A system start has an attempt id the service hands to its handler. A
  Disconnect while the handler is still preparing cancels the attempt: the
  service stops, and the handler's later `connect()` throws
  `SYSTEM_START_CANCELLED`. A handler that stores something before it connects
  asks `systemStartStands()` first. The session's phase
  (`GlitchVpnService.phase`) is computed in one place, `sessionPhase`, and each
  change is broadcast to the app's own package.
- A quick action that arrives while the held session is being disconnected waits
  in `SystemStartSession` (`waiting`), one however many arrive. It runs when
  the core says that session is over (`sessionOver`), from
  `handleActionFinalize`, as any quick action does, and the service stays in the
  foreground between the two: Android may refuse the way back. Any other end of
  the session drops it (a refused stop, one past its limit), and so do another
  Disconnect, `onRevoke`, a session opened meanwhile and the service's end.
  It waits until the next session has its number (`takeWaiting`): a revoke
  before that names the old session and ends nothing itself, and one after it
  names the new. Nothing is stored for it while it waits. No other system start
  is kept.
- A revoke that reaches a start still preparing refuses its `connect()` at once
  (`vpnRevoked`, on the binder thread): `prepare()` would take the VPN back. The
  start is cancelled when the watch for the other VPN ends. Always-on
  lifts it, and another session ends the attempt for good.
- Every start that may come from `startForegroundService` is answered with
  `startForeground`, whatever becomes of it, or Android 8 to 11 end the process:
  the receivers' and a quick action's (`owesForeground`), and a refused
  `ACTION_START` (`answerRefusedStart`).
- The service stops itself with the number of the last start it was handed
  (`stopAfterLastStart`), never with a bare `stopSelf()`: that one destroys a
  start Android has queued meanwhile. So every action that finds nothing to do
  has to stop an idle service.
- `connect(replace: true)` is the one way from a running session to another.
  With `sessionSwapId` and an unchanged interface, `EngineStart` receives
  `swap=1`, a unique `swapId` and no new descriptor. The core closes the
  old engine and its connections before starting the next one. New flows
  wait in the tunnel. Event 510 echoes the request ID. A client matches
  results by ID and orders them by revision within a controller instance.
  A `start` failure leaves the old configuration running. A `restore` or
  `interface` failure ends the session. Android's `androidSessionGuard`
  confirms the request and re-resolves app UIDs before the core admits traffic
  to a new or restored engine. A terminal failure also asks the service
  through JNI to close the descriptor from the request's service generation,
  including when no Dart isolate is present. The reserved Android 502
  payload `{"androidTerminalSwap":true}` can arrive without its terminal
  510. Dart leaves cleanup to the service. It reads the error from a tracked
  510 or an empty 511 for the current core instance and revision. Only a
  successful change clears the country in the Android notification.
  The fallback uses the stop, Android descriptor generation and Windows
  hold in `wiki/Getting-Started.md`, *Replacing a session*. Its lifecycle
  events between the old engine's stop and
  the new engine's start are the old one's, and an end sent to the Android
  service carries its session's number (`SessionGeneration`). On that path
  Windows asks the service for a hold
  (`SetTrafficBlock({"holdSeconds":30,...})`) before the old engine's one
  `EngineStop`: a second stop before the new start ends the hold. A swap
  needs no hold; a hold laid before the call ends with the change.
- `connect(inPlaceOf: mark)` allows only that `swap=1` request, with the mark in
  the opt `swapOf`. The mark is the string `swapOf` of the last 510 or 511,
  handed back as it came: the core sends it only while that session can be
  changed in place, and an older service never does, so the plugin judges
  nothing itself. A start, a 501, an end or an error clears it until the next of
  the two, and a refused change does not. The core answers 3 for another session
  or an open change, with no event. Until it takes the change every way out is
  `SWAP_NOT_POSSIBLE` or an argument's own code, with no status, stop or start;
  a cancelled system start, a throw of the call and any other result read as the
  first. The call skips `_claimSessionHost`, which can prompt for elevation or
  end the session. The mark can be the previous session's for a moment, when an
  event is late: the core refuses that one, and the running session's 511
  replaces it. While a proxy of this process runs none is taken, since the
  Windows service can tell of a session of its own.
- `openFetchPass` answers before the Windows service is asked. A refusal by the
  service comes only as the SOCKS5 reply to the CONNECT, so `FetchPassReply`
  mirrors the codes of the core's `ownTrafficReply`, and the texts it matches
  in `{"error"}` are the core's own. Its login and host stay out of errors and
  logs.
- Unit tests never load the native library; anything end-to-end lives in the
  core repo's `internal/smoke`.

## 5. Definition of done

1. `flutter analyze` — clean.
2. `flutter test` — green (new models/parsers ship with tests, including a
   garbage-input case).
3. A Kotlin change: its tests are green (§7).
4. Example app exercises the new surface.
5. If the core changed: the core repo's own gate passed there (tag-matrix
   tests + smoke), and the contract mirror (§2.2) is intact.
6. Preparing a commit includes running the `style-reviewer` and
   `contract-reviewer` agents over the diff.

## 6. Commits and releases

- Conventional commits, English, imperative. Never commit or push unless
  asked.
- A change, a release commit included, reaches `main` through a pull request
  and the merge queue (`gh pr merge --rebase`), which runs every CI job on the
  commit it puts on `main`. A tag goes on that commit.
- Consuming a new core: tag `v*` in libglitchcore → CI release → bump
  `libglitchcore_version` + `libglitchcore_sha256` **together** in
  `pubspec.yaml`, and copy the core's `THIRD_PARTY_GO_MODULES.txt` at that tag
  into `assets/`; regenerate bindings only if the header changed. CI fails on
  an archive that does not match the sha256.

## 7. Commands

```bash
flutter pub get
flutter analyze
flutter test
(cd example && flutter build apk --config-only && cd android &&
  ./gradlew :glitch_vpn_core:testDebugUnitTest)   # the Kotlin tests
cd example && flutter run -d windows        # live client against a real core

dart run ffigen --config ffigen.yaml        # only after a header change;
                                            # needs dart_api*.h next to
                                            # build/libglitchcore.h
                                            # (wiki/For-Maintainers.md)

LIBGLITCHCORE_LOCAL=/path/to/libglitchcore/build_output/ffi flutter build ...
```
