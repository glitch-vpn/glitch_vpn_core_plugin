import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:glitch_vpn_core/src/core_status_port.dart';

Future<void> _delivered() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late List<SendPort> offers;
  late List<Completer<void>> answers;
  late List<Object?> steps;
  late CoreStatusPort port;

  void heard(int code, String message) => steps.add(code);

  setUp(() {
    offers = [];
    answers = [];
    steps = [];
    port = CoreStatusPort((offered) {
      offers.add(offered);
      final answer = Completer<void>();
      answers.add(answer);
      return answer.future;
    });
    addTearDown(() => port.close());
  });

  test(
    'what the core says before the answer is heard after the read',
    () async {
      port.open(heard);
      final read = port.beforeEvents(() => steps.add('read'));
      offers.single.send([500, 'connecting']);
      await _delivered();
      expect(steps, isEmpty);

      answers.single.complete();
      await read;
      offers.single.send([501, 'connected']);
      await _delivered();
      expect(steps, ['read', 500, 501]);
    },
  );

  test('calls that overlap share one offer and one read', () async {
    port.open(heard);
    final first = port.beforeEvents(() => steps.add('read'));
    port.open(heard);
    final second = port.beforeEvents(() => steps.add('read again'));
    answers.single.complete();
    await Future.wait([first, second]);
    expect(offers, hasLength(1));
    expect(steps, ['read']);

    await port.beforeEvents(() => steps.add('later'));
    expect(steps, ['read', 'later']);
  });

  test('a port is offered and heard without a read', () async {
    port.open(heard);
    answers.single.complete();
    offers.single.send([501, 'connected']);
    await _delivered();
    expect(steps, [501]);
  });

  test('after a failed offer the next call offers a new port', () async {
    port.open(heard);
    final read = port.beforeEvents(() => steps.add('read'));
    answers.single.completeError(StateError('no native side'));
    await read;
    expect(steps, ['read']);

    port.open(heard);
    expect(offers, hasLength(2));
    expect(offers.last, isNot(offers.first));
    answers.last.complete();
    offers.last.send([501, 'connected']);
    await _delivered();
    expect(steps, ['read', 501]);
  });

  for (final taken in [true, false]) {
    test('an answer that comes after a close leaves the next port alone, '
        'taken: $taken', () async {
      port.open(heard);
      final old = port.beforeEvents(() => steps.add('old read'));
      port.close();
      port.open(heard);
      final read = port.beforeEvents(() => steps.add('read'));
      taken
          ? answers.first.complete()
          : answers.first.completeError(StateError('no native side'));
      await old;
      offers.last.send([501, 'connected']);
      await _delivered();
      expect(steps, isEmpty);

      answers.last.complete();
      await read;
      await _delivered();
      expect(steps, ['read', 501]);
    });
  }

  test('a replay is asked for with the same port', () async {
    port.offerAgain();
    expect(offers, isEmpty);
    port.open(heard);
    answers.single.complete();
    await _delivered();

    port.offerAgain();
    expect(offers, [offers.first, offers.first]);
    answers.last.completeError(StateError('no native side'));
    offers.first.send([511, '{}']);
    await _delivered();
    expect(steps, [511]);
  });

  test('a port registered at once hears from then on', () async {
    late SendPort registered;
    final direct = CoreStatusPort((offered) => registered = offered);
    addTearDown(direct.close);
    direct.open(heard);
    registered.send([501, 'connected']);
    registered.send('garbage');
    registered.send([1, 2, 3]);
    await direct.beforeEvents(() => steps.add('read'));
    await _delivered();
    expect(steps, ['read', 501]);
  });
}
