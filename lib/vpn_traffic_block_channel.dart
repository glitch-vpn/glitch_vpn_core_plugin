import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The core's answer to `setTrafficBlock`.
///
/// [code] is the core's. A code outside 0–6 is [failed].
enum TrafficBlockResult {
  /// The change was taken.
  applied(0),

  /// The change could not be applied. Event 601 carries
  /// [TrafficBlockEvent.error].
  failed(1),

  /// The request does not parse, omits `on`, names a `keepWithinSeconds`
  /// outside 1–60, or is a keep with nothing waiting, with no trial, or
  /// with another one. A keep sent together with `keepWithinSeconds` is
  /// this too.
  badRequest(2),

  /// This platform, or a core that has no traffic block.
  unsupported(3),

  /// The Windows service cannot be reached, or this process is not the
  /// service. The block is not installed in an app process.
  noService(4),

  /// The service token has no per-service SID. Nothing new was installed.
  needsRestart(5),

  /// The service is not set to start automatically, so Windows would leave
  /// the filters disabled. Nothing new was installed.
  notAutomatic(6);

  const TrafficBlockResult(this.code);
  final int code;

  static TrafficBlockResult fromCode(int code) {
    for (final result in values) {
      if (result.code == code) return result;
    }
    return failed;
  }
}

/// Event 601: the Windows traffic block actually in effect.
///
/// [error] is null when the core sent none. [awaitingKeep] is the seconds
/// left on the service's clock while a turn-on waits to be kept, and null
/// when it is not waiting. [trial] is the id a keep sends back, null when
/// there is none. It is an int: the core caps a trial at 2^53-1, so it
/// fits. Zero and a value that is not a non-negative integer read as
/// absent. [notKept] is a turn-on the service put back, on that one
/// event. [linkRelay] is a service that opens `GlitchVpnCore.openLinkRelay`'s
/// relays itself while the block is on and kept and there is no session; false
/// from one that cannot. A missing field other than [on] takes the empty value;
/// an unknown field is ignored. Null when [json] is not an object, or [on] is not a
/// boolean.
class TrafficBlockEvent {
  final bool on;
  final bool localNetworks;
  final String? error;
  final int? awaitingKeep;
  final int? trial;
  final bool notKept;
  final bool linkRelay;

  const TrafficBlockEvent({
    required this.on,
    required this.localNetworks,
    required this.error,
    required this.awaitingKeep,
    required this.trial,
    required this.notKept,
    this.linkRelay = false,
  });

  static TrafficBlockEvent? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      final on = m['on'];
      if (on is! bool) return null;
      String? text(String key) {
        final v = m[key];
        if (v == null) return null;
        final s = v.toString();
        return s.isEmpty ? null : s;
      }

      int? positive(String key) {
        final v = m[key];
        if (v is! int || v <= 0) return null;
        return v;
      }

      return TrafficBlockEvent(
        on: on,
        localNetworks: m['localNetworks'] == true,
        error: text('error'),
        awaitingKeep: positive('awaitingKeep'),
        trial: positive('trial'),
        notKept: m['notKept'] == true,
        linkRelay: m['linkRelay'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Event 601. Not session state: [value] stays across a disconnect, and the
/// core sends it again when a status port is registered.
class VpnTrafficBlockChannel {
  VpnTrafficBlockChannel._();
  static final instance = VpnTrafficBlockChannel._();

  final _ctrl = StreamController<TrafficBlockEvent>.broadcast(sync: true);
  final _notifier = ValueNotifier<TrafficBlockEvent?>(null);
  TrafficBlockEvent? _last;

  Stream<TrafficBlockEvent> get stream => _ctrl.stream;
  ValueListenable<TrafficBlockEvent?> get listenable => _notifier;
  TrafficBlockEvent? get value => _last;

  void emit(TrafficBlockEvent event) {
    _last = event;
    _notifier.value = event;
    _ctrl.add(event);
  }

  @visibleForTesting
  void debugClear() {
    _last = null;
    _notifier.value = null;
  }
}
