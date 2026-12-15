import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

void main() {
  test('uses the Windows service only when allowed in a non-debug build', () {
    for (final isDebug in [false, true]) {
      expect(
        GlitchVpnCore.debugShouldUseWindowsService(
          useWindowsService: true,
          isDebug: isDebug,
        ),
        !isDebug,
      );
      expect(
        GlitchVpnCore.debugShouldUseWindowsService(
          useWindowsService: false,
          isDebug: isDebug,
        ),
        isFalse,
      );
    }
  });
}
