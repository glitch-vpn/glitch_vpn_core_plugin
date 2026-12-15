import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('initialize on Windows', () {
    setUp(() {
      GlitchVpnCore.debugRegisterStatus = (_) {};
      GlitchVpnCore.debugActiveEngine = () => '';
    });

    tearDown(() {
      GlitchVpnCore.debugRegisterStatus = null;
      GlitchVpnCore.debugActiveEngine = null;
      GlitchVpnCore.debugWindowsInitialization = null;
      GlitchVpnCore.debugResetInitialization();
    });

    for (final useService in [false, true]) {
      test(
        'keeps the first service choice ($useService) in a release build',
        () async {
          final calls = <Object>[];
          final initialized = Completer<void>();
          GlitchVpnCore.debugWindowsInitialization = (
            isDebug: false,
            setUseServiceIPC: calls.add,
            initialize: () {
              calls.add('initialize');
              return initialized.future;
            },
          );

          final first = GlitchVpnCore.initialize(useWindowsService: useService);
          final concurrent = GlitchVpnCore.initialize(
            useWindowsService: !useService,
          );
          expect(calls, [useService, 'initialize']);
          initialized.complete();
          await Future.wait([first, concurrent]);
          await GlitchVpnCore.initialize(useWindowsService: !useService);

          expect(calls, [useService, 'initialize']);
        },
      );
    }

    test('applies a fresh service choice after initialization fails', () async {
      final calls = <Object>[];
      final failed = StateError('controller initialization failed');
      var attempts = 0;
      GlitchVpnCore.debugWindowsInitialization = (
        isDebug: false,
        setUseServiceIPC: calls.add,
        initialize: () async {
          calls.add('initialize');
          if (++attempts == 1) throw failed;
        },
      );

      await expectLater(
        GlitchVpnCore.initialize(useWindowsService: false),
        throwsA(same(failed)),
      );
      await GlitchVpnCore.initialize();
      expect(calls, [false, 'initialize', true, 'initialize']);
    });
  });
}
