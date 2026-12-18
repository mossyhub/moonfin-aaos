import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../util/platform_detection.dart';
import 'media3_player_backend.dart';
import 'media_kit_player_backend.dart';

enum DriverDisplayTarget { center, driver }

enum DriverDisplayBackend { media3, mpv }

class DriverDisplayState {
  const DriverDisplayState({
    this.available = false,
    this.target = DriverDisplayTarget.center,
    this.generation = 0,
    this.reason,
    this.displayId,
    this.width,
    this.height,
  });

  factory DriverDisplayState.fromMap(Object? value) {
    if (value is! Map || value['available'] is! bool) {
      return const DriverDisplayState();
    }
    final available = value['available'] == true;
    final target = available && value['target'] == 'driver'
        ? DriverDisplayTarget.driver
        : DriverDisplayTarget.center;
    final generation = value['generation'];
    final displayId = value['displayId'];
    final width = value['width'];
    final height = value['height'];
    return DriverDisplayState(
      available: available,
      target: target,
      generation: generation is num ? generation.toInt() : 0,
      reason: value['reason'] is String ? value['reason'] as String : null,
      displayId: available && displayId is num ? displayId.toInt() : null,
      width: available && width is num ? width.toInt() : null,
      height: available && height is num ? height.toInt() : null,
    );
  }

  final bool available;
  final DriverDisplayTarget target;
  final int generation;
  final String? reason;
  final int? displayId;
  final int? width;
  final int? height;

  bool get isDriver => available && target == DriverDisplayTarget.driver;

  DriverDisplayState atCenter() => DriverDisplayState(
    available: available,
    generation: generation,
    reason: reason,
    displayId: displayId,
    width: width,
    height: height,
  );
}

/// A playback-session owner of the native output, not a new player.
class DriverDisplayOutput extends ChangeNotifier {
  DriverDisplayOutput({
    MethodChannel channel = const MethodChannel('moonfin/driver_display'),
  }) : _channel = channel {
    _owners.putIfAbsent(channel.name, () => []).add(this);
    channel.setMethodCallHandler(_handleCall);
  }

  static final _owners = <String, List<DriverDisplayOutput>>{};

  final MethodChannel _channel;
  DriverDisplayState _state = const DriverDisplayState();
  DriverDisplayState get state => _state;
  int _revision = 0;
  int _floor = 0;
  bool _disposed = false;

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method == 'stateChanged') {
      _publish(DriverDisplayState.fromMap(call.arguments));
    }
  }

  bool _publish(DriverDisplayState next) {
    if (_disposed ||
        next.generation < _floor ||
        next.generation < _state.generation) {
      return false;
    }
    final previous = _state;
    if (previous.available == next.available &&
        previous.target == next.target &&
        previous.generation == next.generation &&
        previous.reason == next.reason &&
        previous.displayId == next.displayId &&
        previous.width == next.width &&
        previous.height == next.height) {
      return false;
    }
    _state = next;
    notifyListeners();
    return true;
  }

  Future<DriverDisplayState> probe() async {
    final revision = _revision;
    final initialGeneration = _state.generation;
    try {
      final next = DriverDisplayState.fromMap(
        await _channel.invokeMethod<Object?>('probe'),
      );
      if (revision == _revision) _publish(next);
    } on MissingPluginException {
      if (revision == _revision && _state.generation == initialGeneration) {
        _publish(DriverDisplayState(generation: initialGeneration));
      }
    } catch (_) {}
    return _state;
  }

  Future<bool> switchTo(
    DriverDisplayTarget target, {
    required DriverDisplayBackend backend,
  }) async {
    if (target == DriverDisplayTarget.driver && !_state.available) return false;
    final revision = ++_revision;
    try {
      final result = await _channel.invokeMethod<Object?>('switch', {
        'target': target.name,
        'backend': backend.name,
      });
      if (_disposed || revision != _revision) return false;
      final next = DriverDisplayState.fromMap(result);
      if (result is! Map || result['available'] is! bool) return false;
      _publish(next);
      if (next.generation < _state.generation) {
        return _state.target == target &&
            (target == DriverDisplayTarget.center || _state.available);
      }
      return next.target == target &&
          (target == DriverDisplayTarget.center || next.available);
    } catch (_) {
      return false;
    }
  }

  Future<void> restoreCenter() async {
    ++_revision;
    try {
      final next = DriverDisplayState.fromMap(
        await _channel.invokeMethod<Object?>('restoreCenter'),
      );
      _publish(next);
    } catch (_) {}
  }

  Future<void> resetForExit() async {
    ++_revision;
    _floor = _state.generation + 1;
    _publish(
      DriverDisplayState(
        available: _state.available,
        generation: _floor,
        reason: _state.reason,
        displayId: _state.displayId,
        width: _state.width,
        height: _state.height,
      ),
    );
    try {
      final next = DriverDisplayState.fromMap(
        await _channel.invokeMethod<Object?>('restoreCenter'),
      );
      if (!_disposed) _publish(next);
    } catch (_) {}
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final owners = _owners[_channel.name];
    if (owners != null) {
      final wasCurrent = owners.isNotEmpty && identical(owners.last, this);
      owners.remove(this);
      if (owners.isEmpty) {
        _owners.remove(_channel.name);
        _channel.setMethodCallHandler(null);
      } else if (wasCurrent) {
        _channel.setMethodCallHandler(owners.last._handleCall);
      }
    }
    super.dispose();
  }

  static DriverDisplayBackend backendFor(
    Object? backend, {
    bool prefersMedia3 = false,
  }) {
    if (backend is Media3PlayerBackend) {
      return DriverDisplayBackend.media3;
    }
    if (backend is MediaKitPlayerBackend) {
      return DriverDisplayBackend.mpv;
    }
    return prefersMedia3
        ? DriverDisplayBackend.media3
        : DriverDisplayBackend.mpv;
  }

  static bool get supported => PlatformDetection.isAndroid;
}
