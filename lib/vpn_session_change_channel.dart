import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

/// One step of a change of session under a standing tunnel (event 510).
///
/// The [id] matches a request even across replay or lost events. [revision]
/// orders transitions within a core [instance]. Failure with reason `start`
/// leaves the previous session running. Failure with `restore` or `interface`
/// ends it.
class VpnSessionChange {
  final String id;
  final String instance;
  final int revision;
  final String phase;
  final String engine;
  final String from;
  final String? reason;
  final String? text;

  /// The outcome was recovered from a snapshot after the core replayed its data.
  final bool replayed;
  final DateTime at;

  bool get endsSession => reason == 'restore' || reason == 'interface';

  const VpnSessionChange({
    this.id = '',
    this.instance = '',
    this.revision = 0,
    this.replayed = false,
    required this.phase,
    required this.engine,
    required this.from,
    required this.reason,
    required this.text,
    required this.at,
  });

  static final _identifier = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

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
      final reason = m['reason'] as String?;
      final text = m['text'] as String?;
      const engines = {'xray', 'mihomo'};
      if (!_identifier.hasMatch(id) ||
          !_identifier.hasMatch(instance) ||
          revision < 1 ||
          !engines.contains(engine) ||
          !engines.contains(from) ||
          !const {'switching', 'switched', 'failed'}.contains(phase)) {
        return null;
      }
      if (phase == 'failed') {
        if (!const {
          'start',
          'superseded',
          'restore',
          'interface',
        }.contains(reason)) {
          return null;
        }
      } else if (reason != null || text != null) {
        return null;
      }
      return VpnSessionChange(
        id: id,
        instance: instance,
        revision: revision,
        replayed: replayed,
        phase: phase,
        engine: engine,
        from: from,
        reason: reason,
        text: text,
        at: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }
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
