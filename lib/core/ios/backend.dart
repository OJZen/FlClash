import 'dart:async';
import 'dart:ffi';

import 'package:fl_clash/common/path.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';

import '../api/channels/ffi_channel.dart';
import '../api/core_api.dart';
import '../api/core_client.dart';
import '../api/errors.dart';
import '../api/frame_channel.dart';
import '../api/rpc_core_api.dart';
import '../backend.dart';
import '../desktop/model.dart';
import 'socket.dart';

const _vpn = MethodChannel('flclash/ios_vpn');

final class IosCoreBackend extends CoreBackend {
  final _channel = _CoreChannel();
  final _local = FfiFrameChannel(
    library: () => NativeConcordLibrary.open(DynamicLibrary.process()),
  );
  final _stopped = StreamController<void>.broadcast();
  late final _client = CoreClient(_channel);
  @override
  late final CoreApi api = RpcCoreApi(_client);
  IosCoreSocket? _tunnel;
  List<String>? _localDns;
  Future<void> _tail = Future<void>.value();
  Future<CoreLifecycleResult>? _closing;

  @override
  int get lifecycleRevision => _revision;
  int _revision = 0;

  Stream<void> get stopped => _stopped.stream;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final work = _tail.then((_) => action());
    _tail = work.then<void>((_) {}, onError: (Object _) {});
    return work;
  }

  Future<Map<String, Object?>?> _status() =>
      _vpn.invokeMapMethod<String, Object?>('status');

  Future<int?> connectedSince() async => (await _status())?['since'] as int?;

  Future<void> _selectLocal({required bool replay}) async {
    await _vpn.invokeMethod<void>('startLocal');
    _local.connect();
    await _channel.select(_local.frames, _local.send);
    await _refreshLocalDns();
    if (!replay) return;
    await api.init(home: await appPath.homeDirPath, sdkInt: 0);
    await _client.call<void>(
      'config.apply',
      params: {
        'source': {'replay': <String, Object?>{}},
      },
      decode: (_) {},
    );
  }

  Future<void> refreshProbeDns() => _serialize(() async {
    if (_closing == null && _tunnel == null && _channel.generation != null) {
      await _refreshLocalDns();
    }
  });

  Future<void> _refreshLocalDns() async {
    final servers = await _vpn.invokeListMethod<String>('systemDns');
    if (servers == null || listEquals(servers, _localDns)) return;
    await api.updateNetwork(dnsServers: servers);
    _localDns = servers;
  }

  Future<void> _selectTunnel(Map<String, Object?> status) async {
    final socket = await IosCoreSocket.connect(
      status['path']! as String,
      status['token']! as String,
    );
    _tunnel = socket;
    await _channel.select(
      socket.frames,
      socket.send,
      onLost: () {
        unawaited(_serialize(() => _recoverTunnel(socket)));
      },
    );
  }

  Future<void> _leaveTunnel() async {
    final tunnel = _tunnel;
    _tunnel = null;
    tunnel?.close();
    await _channel.clear();
  }

  Future<void> _recoverTunnel(IosCoreSocket lost) async {
    if (_closing != null || !identical(_tunnel, lost)) return;
    _tunnel = null;
    lost.close();
    try {
      if (await _status() case final status?) {
        await _selectTunnel(status);
        return;
      }
    } on Exception {
      try {
        await _vpn.invokeMethod<void>('stop');
      } on PlatformException {
        // The system might have already removed the configuration.
      }
    }
    try {
      await _selectLocal(replay: true);
    } on Exception {
      // A later profile apply can populate the local engine again.
    } finally {
      _stopped.add(null);
    }
  }

  Future<void> setTunnel(bool enabled) => _serialize(() async {
    if (_closing != null) throw StateError('iOS Core is closed');
    if (enabled) {
      final running = await _status();
      if (running != null && _tunnel != null) return;
      await _leaveTunnel();
      try {
        final status =
            running ?? await _vpn.invokeMapMethod<String, Object?>('start');
        if (status == null) throw StateError('FlClash VPN did not start');
        await _selectTunnel(status);
      } catch (_) {
        try {
          await _vpn.invokeMethod<void>('stop');
        } finally {
          await _selectLocal(replay: false);
        }
        rethrow;
      }
    } else if (_tunnel != null || await _status() != null) {
      await _vpn.invokeMethod<void>('stop');
      await _leaveTunnel();
      await _selectLocal(replay: true);
    }
  });

  @override
  Future<CoreLifecycleResult> start() => _start();

  @override
  Future<CoreLifecycleResult> restart() => _start(force: true);

  Future<CoreLifecycleResult> _start({bool force = false}) {
    final revision = ++_revision;
    return _serialize(() async {
      var outcome = CoreLifecycleOutcome.coalesced;
      if (_closing != null || revision != _revision) {
        outcome = CoreLifecycleOutcome.superseded;
      } else if (force || _channel.generation == null) {
        if (force) {
          await _leaveTunnel();
          _local.disconnect();
        }
        if (await _status() case final status?) {
          await _selectTunnel(status);
        } else {
          await _selectLocal(replay: false);
        }
        outcome = CoreLifecycleOutcome.applied;
      }
      return CoreLifecycleResult(revision: revision, outcome: outcome);
    });
  }

  @override
  Future<CoreLifecycleResult> close() => _closing ??= _serialize(() async {
    await _leaveTunnel();
    await _client.close();
    await _channel.close();
    await _local.close();
    await _stopped.close();
    return CoreLifecycleResult(
      revision: ++_revision,
      outcome: CoreLifecycleOutcome.applied,
    );
  });
}

final class _CoreChannel implements TargetedFrameChannel {
  final _frames = StreamController<Uint8List>.broadcast();
  final _events = StreamController<ChannelEvent>.broadcast();
  int _sequence = 0;
  @override
  int? generation;
  void Function(List<int>)? _write;
  // select and close both cancel the previous subscription through clear.
  // ignore: cancel_subscriptions
  StreamSubscription<Uint8List>? _read;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<ChannelEvent> get events => _events.stream;

  Future<void> select(
    Stream<Uint8List> stream,
    void Function(List<int>) write, {
    void Function()? onLost,
  }) async {
    await clear();
    final id = ++_sequence;
    void disconnected([Object? error]) {
      if (generation != id) return;
      unawaited(clear(error));
      onLost?.call();
    }

    _read = stream.listen(
      _frames.add,
      onError: disconnected,
      onDone: disconnected,
    );
    _write = write;
    generation = id;
    _events.add(ChannelConnected(id));
  }

  Future<void> clear([Object? error]) async {
    final previous = generation;
    generation = null;
    _write = null;
    final read = _read;
    _read = null;
    if (previous != null) {
      _events.add(ChannelDisconnected(previous, error: error));
    }
    await read?.cancel();
  }

  @override
  Future<int> waitUntilConnected(Duration timeout) async =>
      generation ??
      (await events
                  .firstWhere((event) => event is ChannelConnected)
                  .timeout(timeout)
              as ChannelConnected)
          .generation;

  @override
  void send(List<int> frame) {
    final write = _write;
    if (write == null) {
      throw const CoreMethodException(
        code: 'transport_disconnected',
        message: 'Core transport disconnected',
      );
    }
    write(frame);
  }

  @override
  bool sendTo(List<int> frame, int generation) {
    if (generation != this.generation) return false;
    send(frame);
    return true;
  }

  @override
  Future<void> close() async {
    await clear();
    await _frames.close();
    await _events.close();
  }
}
