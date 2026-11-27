import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:app/commands/commands.dart';

class UdpHexapodClient {
  final InternetAddress espIp;
  final int espPort;

  RawDatagramSocket? _socket;
  Future<void>? _startFuture;
  Future<bool> Function(Uint8List)? robotWifiSender;
  final int _sessionId = DateTime.now().millisecondsSinceEpoch & 0x7fffffff;
  int _nextSequence = 1;

  UdpHexapodClient(String ip, {this.espPort = 4210})
    : espIp = InternetAddress(ip);

  Future<void> start() {
    _startFuture ??= _initSocket();
    return _startFuture!;
  }

  Future<void> _initSocket() async {
    _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    debugPrint(
      '[UDP] Socket gebunden auf ${_socket!.address.address}:${_socket!.port}',
    );
    // optional: _socket!.broadcastEnabled = true;
  }

  Future<bool> sendCommand(Command cmd) => _sendCommand(cmd, _nextSequence++);

  Future<bool> _sendCommand(Command cmd, int sequence) async {
    final payload = Map<String, dynamic>.from(cmd.toJson())
      ..['session'] = _sessionId
      ..['seq'] = sequence;
    final data = utf8.encode(jsonEncode(payload));
    try {
      final wifiSender = robotWifiSender;
      if (wifiSender != null) {
        return await wifiSender(Uint8List.fromList(data));
      }

      await start();
      final socket = _socket;
      if (socket == null) {
        return false;
      }
      final sentBytes = socket.send(data, espIp, espPort);
      debugPrint(
        '[UDP] Sende ${cmd.id} an ${espIp.address}:$espPort (Bytes: $sentBytes, Payload: ${utf8.decode(data)})',
      );
      if (sentBytes == 0) {
        debugPrint(
          '[UDP] WARNUNG: 0 Bytes gesendet. Ziel nicht erreichbar oder Socket-Problem moeglich.',
        );
        return false;
      }
      return true;
    } on SocketException catch (e) {
      debugPrint('[UDP] SocketException beim Senden von ${cmd.id}: $e');
      return false;
    } catch (e) {
      debugPrint('[UDP] Unerwarteter Fehler beim Senden von ${cmd.id}: $e');
      return false;
    }
  }

  Future<void> sendStopBurst({
    int count = 3,
    Duration gap = const Duration(milliseconds: 30),
  }) async {
    if (count <= 0) return;
    // A new movement must supersede every retry, even if it starts mid-burst.
    final firstSequence = _nextSequence;
    _nextSequence += count;
    for (var i = 0; i < count; i++) {
      await _sendCommand(StopCommand(), firstSequence + i);
      if (i < count - 1) {
        await Future<void>.delayed(gap);
      }
    }
  }

  void dispose() {
    _socket?.close();
    _socket = null;
    _startFuture = null;
  }
}
