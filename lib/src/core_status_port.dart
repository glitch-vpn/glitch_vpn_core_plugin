import 'dart:async';
import 'dart:isolate';

/// The port on which this isolate hears the core.
class CoreStatusPort {
  CoreStatusPort(this._offer);

  // Registers the port with the core at once, or asks for it and answers later.
  // What the core sends before the answer waits in the port.
  final FutureOr<void> Function(SendPort port) _offer;

  void Function(int code, String message)? _onEvent;
  ReceivePort? _port;
  Future<void>? _answer;
  void Function()? _beforeEvents;

  /// Opens the port once; a later call replaces [onEvent] only. A port whose
  /// offer failed is dropped, and the next call opens another.
  void open(void Function(int code, String message) onEvent) {
    _onEvent = onEvent;
    if (_port != null) return;
    final port = _port = ReceivePort();
    final answer = _offer(port.sendPort);
    if (answer is Future<void>) {
      _answer = _listenOnceAnswered(port, answer);
    } else {
      _listen(port);
    }
  }

  Future<void> _listenOnceAnswered(
    ReceivePort port,
    Future<void> answer,
  ) async {
    var taken = true;
    try {
      await answer;
    } catch (_) {
      taken = false;
    }
    // Closed meanwhile, and another may be open: the answer is not for that one.
    if (!identical(_port, port)) return;
    _answer = null;
    final before = _beforeEvents;
    _beforeEvents = null;
    before?.call();
    if (taken) {
      _listen(port);
    } else {
      port.close();
      _port = null;
    }
  }

  void _listen(ReceivePort port) => port.listen((message) {
    if (message case [final int code, final String text]) {
      _onEvent?.call(code, text);
    }
  });

  /// Runs [read] ahead of the first event, or now if events are heard already.
  /// Of several calls that wait for one offer, the first call's [read] runs.
  Future<void> beforeEvents(void Function() read) async {
    final answer = _answer;
    if (answer == null) return read();
    _beforeEvents ??= read;
    await answer;
  }

  /// Offers the open port again: the core replays the session to a port it is
  /// given.
  void offerAgain() {
    final port = _port;
    if (port == null) return;
    final answer = _offer(port.sendPort);
    if (answer is Future<void>) answer.ignore();
  }

  void close() {
    _onEvent = null;
    _port?.close();
    _port = null;
    _answer = null;
    _beforeEvents = null;
  }
}
