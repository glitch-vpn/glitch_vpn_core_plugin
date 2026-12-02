import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

/// The core's judgement of whether the session's exit carries IPv6.
enum VpnIpv6Verdict {
  /// The exit is judged to have no IPv6: the core resets IPv6 flows through it.
  absent,

  /// Nothing is judged: the exit carries IPv6, the echo has not answered, or
  /// the core sent no verdict.
  unknown,
}

/// External addresses observed through the tunnel (IPEvent 303).
///
/// A missing address always comes with its error: 'disabled' (IPv6 was turned
/// off for the session), or the fetch failure text.
///
/// [ipv6Verdict] is [VpnIpv6Verdict.absent] only when the event says exactly
/// "absent"; any other value, or none, is [VpnIpv6Verdict.unknown].
///
/// A country is two upper-case ASCII letters, the echo host's country code for
/// the address, and null when the host named none, the address came from a host
/// that names none, or the value is anything else.
class VpnExternalIp {
  static final _countryCode = RegExp(r'^[A-Z]{2}$');

  final String? ipv4;
  final String? ipv6;
  final String? ipv4Error;
  final String? ipv6Error;
  final String? ipv4Country;
  final String? ipv6Country;
  final VpnIpv6Verdict ipv6Verdict;
  final DateTime at;

  const VpnExternalIp({
    required this.ipv4,
    required this.ipv6,
    required this.ipv4Error,
    required this.ipv6Error,
    this.ipv4Country,
    this.ipv6Country,
    this.ipv6Verdict = VpnIpv6Verdict.unknown,
    required this.at,
  });

  bool get hasAny => ipv4 != null || ipv6 != null;

  static VpnExternalIp? tryParse(String json) {
    try {
      final m = jsonDecode(json);
      if (m is! Map) return null;
      String? opt(String k) {
        final v = (m[k] ?? '').toString();
        return v.isEmpty ? null : v;
      }

      String? country(String k) {
        final v = opt(k);
        return v != null && _countryCode.hasMatch(v) ? v : null;
      }

      return VpnExternalIp(
        ipv4: opt('ipv4'),
        ipv6: opt('ipv6'),
        ipv4Error: opt('ipv4Error'),
        ipv6Error: opt('ipv6Error'),
        ipv4Country: country('ipv4Country'),
        ipv6Country: country('ipv6Country'),
        ipv6Verdict: m['ipv6Verdict'] == 'absent'
            ? VpnIpv6Verdict.absent
            : VpnIpv6Verdict.unknown,
        at: DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }
}

class VpnIpChannel {
  VpnIpChannel._();
  static final instance = VpnIpChannel._();

  final _ctrl = StreamController<VpnExternalIp>.broadcast(sync: true);
  final _notifier = ValueNotifier<VpnExternalIp?>(null);
  VpnExternalIp? _last;

  Stream<VpnExternalIp> get stream => _ctrl.stream;
  ValueListenable<VpnExternalIp?> get listenable => _notifier;
  VpnExternalIp? get value => _last;

  void emit(VpnExternalIp ip) {
    _last = ip;
    _notifier.value = ip;
    _ctrl.add(ip);
  }

  void reset() {
    _last = null;
    _notifier.value = null;
  }
}
