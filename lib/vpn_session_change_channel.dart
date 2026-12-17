import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

/// One step of a change of session under a standing tunnel (event 510).
///
/// [phase] is `switching`, `switched` or `failed`. [engine] is the session
/// asked for and [from] the one that was running. [reason], only with
/// `failed`, is `start` (then [text] says why) or `superseded`. Each
/// `switching` is followed by its own `switched` or `failed` before the next
/// `switching`. A stop ends the session and sends no further 510.
class VpnSessionChange {
  final String phase;
  final String engine;
  final String from;
  final String? reason;
  final String? text;
  final DateTime at;

  const VpnSessionChange({
    required this.phase,
    required this.engine,
    required this.from,
    required this.reason,
    required this.text,
    required this.at,
  });

  static VpnSessionChange? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      String? field(String key) {
        final value = (m[key] ?? '').toString().trim();
        return value.isEmpty ? null : value;
      }

      final phase = field('phase');
      final engine = field('engine');
      final from = field('from');
      if (phase == null || engine == null || from == null) return null;
      return VpnSessionChange(
        phase: phase,
        engine: engine,
        from: from,
        reason: field('reason'),
        text: field('text'),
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
