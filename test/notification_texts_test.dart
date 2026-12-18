import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

VpnNotificationTexts _texts({String? reconnecting, String? switching}) =>
    VpnNotificationTexts(
      title: 'title',
      channel: 'channel',
      connecting: 'connecting',
      reconnecting: reconnecting,
      switching: switching,
      connected: 'connected',
      disconnecting: 'disconnecting',
      disconnectAction: 'disconnect',
      byteUnits: const VpnByteUnits(
        bytes: 'b',
        kilobytes: 'kb',
        megabytes: 'mb',
        gigabytes: 'gb',
        terabytes: 'tb',
      ),
    );

void main() {
  test('the reconnecting text travels with the others', () {
    expect(
      _texts(reconnecting: 'back soon').toMap()['reconnecting'],
      'back soon',
    );
  });

  test('no reconnecting text sends none, and the platform uses connecting', () {
    expect(_texts().toMap().containsKey('reconnecting'), isFalse);
  });

  test('switching words travel separately from the regular status lines', () {
    final texts = _texts(switching: 'switching').toMap();
    expect(texts['switching'], 'switching');
    expect(texts['connecting'], 'connecting');
    expect(texts['connected'], 'connected');
    expect(_texts().toMap(), isNot(contains('switching')));
  });
}
