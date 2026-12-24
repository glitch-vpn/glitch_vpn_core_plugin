import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:glitch_vpn_core/src/session_change_protocol.dart';
import 'package:glitch_vpn_core/vpn_geo_lists_channel.dart';

/// Why a session change failed.
enum VpnSessionChangeReason {
  /// The new engine did not start and the previous session is still running.
  start,

  /// The new session would go without a geo list it may not lack (`mayLack` of
  /// `connect`). The previous one was not touched.
  rules,

  /// A later request took over the change.
  superseded,

  /// The previous session could not be restored.
  restore,

  /// The tunnel interface could not be kept.
  interface;

  bool get endsSession => switch (this) {
    restore || interface => true,
    start || rules || superseded => false,
  };

  bool get leavesPreviousSessionRunning => switch (this) {
    start || rules => true,
    superseded || restore || interface => false,
  };
}

/// One step of a change of session under a standing tunnel (event 510).
///
/// The [id] matches a request even across replay or lost events. [revision]
/// orders transitions within a core [instance].
sealed class VpnSessionChange {
  final String id;
  final String instance;
  final int revision;

  final String engine;
  final String from;

  /// The outcome was recovered from a snapshot after the core replayed its data.
  final bool replayed;

  /// The geo lists the session that runs after this step goes without. Null
  /// while the change is under way, on a replay and under a core that does not
  /// say.
  final Set<String>? leftOut;
  final DateTime at;

  const VpnSessionChange({
    this.id = '',
    this.instance = '',
    this.revision = 0,
    this.replayed = false,
    this.leftOut,
    required this.engine,
    required this.from,
    required this.at,
  });

  static final _reasonsByName = VpnSessionChangeReason.values.asNameMap();

  /// Returns null for malformed events, including unknown phases or reasons.
  static VpnSessionChange? tryParse(String json, {bool replayed = false}) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      final id = m['id'] as String;
      final instance = m['instance'] as String;
      final revision = m['revision'] as int;
      final phase = m['phase'] as String;
      final engine = m['engine'] as String;
      final from = m['from'] as String;
      final reasonName = m['reason'] as String?;
      final reason = _reasonsByName[reasonName];
      final text = m['text'] as String?;
      if (!sessionChangeIdentifier.hasMatch(id) ||
          !sessionChangeIdentifier.hasMatch(instance) ||
          revision < 1 ||
          !sessionEngineNames.contains(engine) ||
          !sessionEngineNames.contains(from)) {
        return null;
      }
      final at = DateTime.now();
      final leftOut = VpnGeoListsChannel.parse(m['leftOut']);
      return switch ((phase, reasonName, text)) {
        ('switching', null, null) => VpnSessionChangeSwitching(
          id: id,
          instance: instance,
          revision: revision,
          replayed: replayed,
          engine: engine,
          from: from,
          at: at,
        ),
        ('switched', null, null) => VpnSessionChangeSwitched(
          id: id,
          instance: instance,
          revision: revision,
          replayed: replayed,
          leftOut: leftOut,
          engine: engine,
          from: from,
          at: at,
        ),
        ('failed', _, _) when reason != null => VpnSessionChangeFailed(
          id: id,
          instance: instance,
          revision: revision,
          replayed: replayed,
          leftOut: leftOut,
          engine: engine,
          from: from,
          at: at,
          reason: reason,
          text: text,
        ),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }
}

/// The core is replacing the engine under the standing tunnel.
final class VpnSessionChangeSwitching extends VpnSessionChange {
  const VpnSessionChangeSwitching({
    super.id,
    super.instance,
    super.revision,
    super.replayed,
    required super.engine,
    required super.from,
    required super.at,
  });
}

/// The new engine is running under the standing tunnel.
final class VpnSessionChangeSwitched extends VpnSessionChange {
  const VpnSessionChangeSwitched({
    super.id,
    super.instance,
    super.revision,
    super.replayed,
    super.leftOut,
    required super.engine,
    required super.from,
    required super.at,
  });
}

/// The requested session could not take over the tunnel.
final class VpnSessionChangeFailed extends VpnSessionChange {
  final VpnSessionChangeReason reason;
  final String? text;

  const VpnSessionChangeFailed({
    super.id,
    super.instance,
    super.revision,
    super.replayed,
    super.leftOut,
    required super.engine,
    required super.from,
    required super.at,
    required this.reason,
    this.text,
  });
}

class VpnSessionChangeChannel {
  VpnSessionChangeChannel._();
  static final instance = VpnSessionChangeChannel._();

  final _ctrl = StreamController<VpnSessionChange>.broadcast(sync: true);
  final _notifier = ValueNotifier<VpnSessionChange?>(null);
  VpnSessionChange? _last;

  Stream<VpnSessionChange> get stream => _ctrl.stream;
  ValueListenable<VpnSessionChange?> get listenable => _notifier;
  VpnSessionChange? get value => _last;

  void emit(VpnSessionChange change) {
    _last = change;
    _notifier.value = change;
    _ctrl.add(change);
  }

  void reset() {
    _last = null;
    _notifier.value = null;
  }
}
