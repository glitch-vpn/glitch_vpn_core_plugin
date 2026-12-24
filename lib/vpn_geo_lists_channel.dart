import 'dart:async';

import 'package:flutter/foundation.dart';

/// The geo lists the running session's rules name and its engine cannot read,
/// as the rules write them in lower case (`geosite:ads@cn`, `geoip:cn` for `geoip:!cn` too). The
/// session runs without those rules. The core says it with every session, so an
/// empty set means that every list is in force.
class VpnGeoListsChannel {
  VpnGeoListsChannel._();
  static final instance = VpnGeoListsChannel._();

  final _ctrl = StreamController<Set<String>>.broadcast(sync: true);
  final _notifier = ValueNotifier<Set<String>?>(null);

  Stream<Set<String>> get stream => _ctrl.stream;
  ValueListenable<Set<String>?> get listenable => _notifier;

  /// Null with no session, and under a core that does not say.
  Set<String>? get value => _notifier.value;

  void emit(Set<String> leftOut) {
    _notifier.value = leftOut;
    _ctrl.add(leftOut);
  }

  void reset() => _notifier.value = null;

  /// The `leftOut` of an event 510 or 511, null where it has none.
  static Set<String>? parse(Object? leftOut) =>
      leftOut is List ? Set.unmodifiable(leftOut.whereType<String>()) : null;
}
