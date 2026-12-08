import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VpnBatteryState.tryParse', () {
    test('reads the three states', () {
      expect(
        VpnBatteryState.tryParse('unrestricted'),
        VpnBatteryState.unrestricted,
      );
      expect(
        VpnBatteryState.tryParse('restricted'),
        VpnBatteryState.restricted,
      );
      expect(VpnBatteryState.tryParse('optimized'), VpnBatteryState.optimized);
    });

    test('garbage is null and does not throw', () {
      expect(VpnBatteryState.tryParse(null), isNull);
      expect(VpnBatteryState.tryParse(''), isNull);
      expect(VpnBatteryState.tryParse('exempt'), isNull);
      expect(VpnBatteryState.tryParse('Optimized'), isNull);
      expect(VpnBatteryState.tryParse(true), isNull);
      expect(VpnBatteryState.tryParse(1), isNull);
      expect(VpnBatteryState.tryParse(['optimized']), isNull);
      expect(VpnBatteryState.tryParse({'state': 'optimized'}), isNull);
    });
  });

  group('vpn permission', () {
    test('a bool is the grant', () {
      expect(GlitchVpnCore.parseVpnPermissionGranted(true), isTrue);
      expect(GlitchVpnCore.parseVpnPermissionGranted(false), isFalse);
    });

    test('garbage is null and does not throw', () {
      expect(GlitchVpnCore.parseVpnPermissionGranted(null), isNull);
      expect(GlitchVpnCore.parseVpnPermissionGranted('true'), isNull);
      expect(GlitchVpnCore.parseVpnPermissionGranted(1), isNull);
      expect(
        GlitchVpnCore.parseVpnPermissionGranted({'granted': true}),
        isNull,
      );
    });
  });

  test('off Android the reads are the platform with no such limit', () async {
    expect(Platform.isAndroid, isFalse);
    expect(await GlitchVpnCore.batteryState(), VpnBatteryState.unrestricted);
    expect(await GlitchVpnCore.vpnPermissionGranted(), isTrue);
  });
}
