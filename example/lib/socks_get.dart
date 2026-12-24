import 'dart:convert';
import 'dart:io';

/// A plain-HTTP GET through a SOCKS5 listener on loopback. The greeting, the
/// login and the CONNECT go out together. The request waits for the reply to
/// the CONNECT: a byte sent before it ends a fetch pass.
Future<String> socksGet({
  required int port,
  required String user,
  required String password,
  required Uri url,
  required String Function(int code) describeRefusal,
}) async {
  if (url.scheme != 'http') return 'http URLs only';
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
    timeout: const Duration(seconds: 5),
  );
  try {
    final userBytes = utf8.encode(user);
    final passwordBytes = utf8.encode(password);
    final hostBytes = utf8.encode(url.host);
    socket.add([5, 1, 2]);
    socket.add([
      1,
      userBytes.length,
      ...userBytes,
      passwordBytes.length,
      ...passwordBytes,
    ]);
    socket.add([
      5,
      1,
      0,
      3,
      hostBytes.length,
      ...hostBytes,
      url.port >> 8,
      url.port & 0xff,
    ]);

    // 2 bytes for the greeting, 2 for the login, 10 for the CONNECT.
    const repliesLength = 14;
    final target = url.hasQuery ? '${url.path}?${url.query}' : url.path;
    final received = <int>[];
    var requested = false;
    await socket
        .forEach((chunk) {
          received.addAll(chunk);
          if (requested ||
              received.length < repliesLength ||
              received[5] != 0) {
            return;
          }
          requested = true;
          socket.write(
            'GET ${target.isEmpty ? '/' : target} HTTP/1.0\r\n'
            'Host: ${url.host}\r\n\r\n',
          );
        })
        .timeout(const Duration(seconds: 20));

    if (received.length < repliesLength ||
        received[0] != 5 ||
        received[1] != 2 ||
        received[3] != 0) {
      return 'the listener refused the login (${received.length} bytes)';
    }
    if (received[5] != 0) {
      return 'could not connect (${describeRefusal(received[5])})';
    }
    final httpResponse = utf8.decode(
      received.sublist(repliesLength),
      allowMalformed: true,
    );
    return httpResponse.length > 600
        ? '${httpResponse.substring(0, 600)}...'
        : httpResponse;
  } finally {
    socket.destroy();
  }
}
