import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/vpn_session_change_channel.dart';

void main() {
  group('VpnSessionChange.tryParse', () {
    test('reads a change that failed to start', () {
      final change = VpnSessionChange.tryParse(
        '{"id":"abc_1","instance":"core","revision":2,"phase":"failed","engine":"xray","from":"mihomo","reason":"start","text":"[Xray] Failed to start: bad"}',
      );
      expect(change?.id, 'abc_1');
      expect(change?.revision, 2);
      expect(change?.instance, 'core');
      expect(change?.phase, 'failed');
      expect(change?.engine, 'xray');
      expect(change?.from, 'mihomo');
      expect(change?.reason, 'start');
      expect(change?.text, '[Xray] Failed to start: bad');
      expect(change?.at, isNotNull);
    });

    test('a switching step has no reason', () {
      final change = VpnSessionChange.tryParse(
        '{"id":"abc_1","instance":"core","revision":2,"phase":"switching","engine":"mihomo","from":"xray"}',
      );
      expect(change?.phase, 'switching');
      expect(change?.reason, isNull);
      expect(change?.text, isNull);
    });

    test('garbage is dropped', () {
      expect(VpnSessionChange.tryParse('not json'), isNull);
      expect(
        VpnSessionChange.tryParse(
          '{"phase":"switched","engine":"xray","from":"xray"}',
        ),
        isNull,
      );
      expect(
        VpnSessionChange.tryParse(
          '{"id":"abc_1","instance":"core","revision":-1,"phase":"switched","engine":"xray","from":"xray"}',
        ),
        isNull,
      );
      expect(VpnSessionChange.tryParse('[]'), isNull);
      expect(VpnSessionChange.tryParse('{}'), isNull);
      expect(
        VpnSessionChange.tryParse(
          '{"id":"abc_1","instance":"core","revision":2,"phase":"switching"}',
        ),
        isNull,
      );
    });
  });

  group('VpnSessionChangeChannel', () {
    test('keeps the last step and clears it with the session', () {
      final channel = VpnSessionChangeChannel.instance;
      channel.reset();
      final change = VpnSessionChange.tryParse(
        '{"id":"abc_1","instance":"core","revision":2,"phase":"switched","engine":"xray","from":"xray"}',
      )!;
      channel.emit(change);
      expect(channel.value, same(change));
      expect(channel.listenable.value, same(change));
      channel.reset();
      expect(channel.value, isNull);
      expect(channel.listenable.value, isNull);
    });
  });
}
