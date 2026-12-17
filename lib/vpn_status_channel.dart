import 'dart:async';
import 'package:flutter/foundation.dart';

enum VpnStatus { disconnected, connecting, connected, disconnecting, error }

class VpnStatusUpdate {
  final VpnStatus status;
  final String? reason;
  final DateTime at;

  /// The engine a change under the standing tunnel is moving to, and null
  /// when none is. The status stays [VpnStatus.connected] through that change.
  final String? switching;

  const VpnStatusUpdate(
    this.status, {
    this.reason,
    this.switching,
    required this.at,
  });
  factory VpnStatusUpdate.now(
    VpnStatus s, {
    String? reason,
    String? switching,
  }) => VpnStatusUpdate(
    s,
    reason: reason,
    switching: switching,
    at: DateTime.now(),
  );
}

class VpnStatusChannel {
  VpnStatusChannel._();
  static final instance = VpnStatusChannel._();

  final _ctrl = StreamController<VpnStatusUpdate>.broadcast(sync: true);
  final _notifier = ValueNotifier<VpnStatusUpdate>(
    VpnStatusUpdate.now(VpnStatus.disconnected),
  );
  VpnStatusUpdate _last = VpnStatusUpdate.now(VpnStatus.disconnected);

  Stream<VpnStatusUpdate> get stream => _ctrl.stream;
  ValueListenable<VpnStatusUpdate> get listenable => _notifier;
  VpnStatusUpdate get value => _last;

  void emit(
    VpnStatus s, {
    String? reason,
    String? switching,
    bool clearSwitching = false,
  }) {
    // A connected emit keeps an open change unless this one names it or ends
    // it. Any other status is the change's end.
    final nextSwitching = s == VpnStatus.connected && !clearSwitching
        ? (switching ?? _last.switching)
        : null;
    final sameStatus = _last.status == s;
    final sameReason = reason == null || reason == _last.reason;
    if (sameStatus && sameReason && nextSwitching == _last.switching) return;
    final next = VpnStatusUpdate.now(
      s,
      reason: reason ?? (sameStatus ? _last.reason : null),
      switching: nextSwitching,
    );
    _last = next;
    _notifier.value = next;
    _ctrl.add(next);
  }
}
