import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// A computer on the home network that shares files.
class Host {
  const Host(this.name, this.address);
  final String name, address;
}

/// Looks for computers that answer on the file sharing port, one by one as they
/// are found. Only the networks this device is on are asked, 254 addresses each.
Stream<Host> findHosts() async* {
  final addresses = <String>[];
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in i.addresses) {
      final b = a.rawAddress;
      // Home networks only.
      final home = b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168);
      if (!home) continue;
      final net = '${b[0]}.${b[1]}.${b[2]}';
      for (var n = 1; n < 255; n++) {
        if (n != b[3] && !addresses.contains('$net.$n')) addresses.add('$net.$n');
      }
    }
  }
  final found = StreamController<Host>();
  final names = <String>{};
  var next = 0;
  Future<void> work() async {
    while (next < addresses.length && !found.isClosed) {
      final address = addresses[next++];
      try {
        final s = await Socket.connect(address, 445, timeout: const Duration(milliseconds: 600));
        s.destroy();
      } on Exception {
        continue;
      }
      final name = await hostName(address);
      if (!found.isClosed && names.add(name)) found.add(Host(name, address));
    }
  }

  unawaited(Future.wait([for (var i = 0; i < 48; i++) work()]).whenComplete(found.close));
  yield* found.stream;
}

/// The computer's own name, so that a folder is still found when the router
/// hands out another address. The address itself when it tells no name.
Future<String> hostName(String address, {int port = 137}) async {
  try {
    final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      final answer = Completer<String?>();
      udp.listen((e) {
        final d = e == RawSocketEvent.read ? udp.receive() : null;
        if (d != null && !answer.isCompleted) answer.complete(netbiosName(d.data));
      });
      udp.send(netbiosStatusQuery(), InternetAddress(address), port);
      final name = await answer.future.timeout(const Duration(milliseconds: 800), onTimeout: () => null);
      if (name != null) return name;
    } finally {
      udp.close();
    }
    final reverse = await InternetAddress(address).reverse().timeout(const Duration(seconds: 1));
    if (reverse.host != address) return reverse.host.split('.').first.toLowerCase();
  } on Exception {
    // No name then.
  }
  return address;
}

/// NetBIOS "node status": asks a computer for the names it answers to.
Uint8List netbiosStatusQuery() {
  final q = Uint8List(50);
  q[0] = 0x4B; // Any number; the answer repeats it.
  q[5] = 1; // One question.
  q[12] = 32;
  // The name "*", every half byte written as a letter.
  q.fillRange(13, 45, 0x41);
  q[13] = 0x41 + 2;
  q[14] = 0x41 + 10;
  q[47] = 0x21; // NBSTAT
  q[49] = 1;
  return q;
}

/// The computer name in the answer, or null.
String? netbiosName(Uint8List a) {
  // Header 12, name 34, type and class 4, lifetime 4, length 2, then the count.
  const at = 56;
  if (a.length <= at) return null;
  for (var i = 0; i < a[at]; i++) {
    final from = at + 1 + i * 18;
    if (from + 18 > a.length) break;
    // Kind 0x00 and not a group: the computer itself.
    if (a[from + 15] != 0 || a[from + 16] & 0x80 != 0) continue;
    final name = String.fromCharCodes(a, from, from + 15).trim();
    if (name.isNotEmpty && name.codeUnits.every((c) => c > 32 && c < min(127, 256))) return name.toLowerCase();
  }
  return null;
}
