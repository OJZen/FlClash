import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../desktop/ipc_auth.dart';

final class IosCoreSocket {
  final Socket _socket;
  late final StreamIterator<Uint8List> _reader = StreamIterator(_socket);
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;

  IosCoreSocket._(this._socket) {
    _socket.done.ignore();
  }

  static Future<IosCoreSocket> connect(String path, String token) async {
    const timeout = Duration(seconds: 5);
    final connection = IosCoreSocket._(
      await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
        timeout: timeout,
      ),
    );
    try {
      final handshake = IpcInitiator(token);
      connection.send(handshake.nonce);
      final reply = await connection._readFrame(48).timeout(timeout);
      connection.send(handshake.answer(reply));
      await connection._socket.flush().timeout(timeout);
      return connection;
    } catch (_) {
      connection.close();
      rethrow;
    }
  }

  Stream<Uint8List> get frames async* {
    while (true) {
      yield await _readFrame(1 << 30);
    }
  }

  Future<Uint8List> _readFrame(int maximum) async {
    final header = ByteData.sublistView(await _read(4));
    final length = header.getUint32(0, Endian.little);
    if (length == 0 || length > maximum) {
      throw const FormatException('Invalid Concord frame length');
    }
    return _read(length);
  }

  Future<Uint8List> _read(int length) async {
    final result = BytesBuilder(copy: false);
    while (result.length < length) {
      if (_offset == _chunk.length) {
        if (!await _reader.moveNext()) {
          throw const SocketException('Concord closed the tunnel connection');
        }
        _chunk = _reader.current;
        _offset = 0;
      }
      final remaining = length - result.length;
      final available = _chunk.length - _offset;
      final end = _offset + (remaining < available ? remaining : available);
      result.add(Uint8List.sublistView(_chunk, _offset, end));
      _offset = end;
    }
    return result.takeBytes();
  }

  void send(List<int> message) {
    final header = ByteData(4)..setUint32(0, message.length, Endian.little);
    _socket
      ..add(header.buffer.asUint8List())
      ..add(message);
  }

  void close() {
    _socket.destroy();
    unawaited(_reader.cancel());
  }
}
