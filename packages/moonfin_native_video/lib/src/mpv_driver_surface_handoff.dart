import 'package:flutter/services.dart';

/// A Java Surface retained by the native Android global-ref bridge.
class MpvDriverSurface {
  const MpvDriverSurface({
    required this.wid,
    required this.width,
    required this.height,
  });

  final int wid;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) =>
      other is MpvDriverSurface &&
      wid == other.wid &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(wid, width, height);
}

/// Serializes center/driver ownership independently of the physical view's
/// attach/detach callbacks. Only the exact owner can release a global ref.
class MpvDriverSurfaceHandoff {
  MpvDriverSurfaceHandoff({
    required Future<void> Function(MpvDriverSurface surface) attach,
    required Future<void> Function() detach,
    required Future<void> Function(int wid) releaseRef,
  }) : _attach = attach,
       _detach = detach,
       _releaseRef = releaseRef;

  final Future<void> Function(MpvDriverSurface) _attach;
  final Future<void> Function() _detach;
  final Future<void> Function(int) _releaseRef;
  Future<void> _pending = Future<void>.value();
  MpvDriverSurface? _center;
  MpvDriverSurface? _active;
  int? _driverGeneration;
  int? _latestGeneration;
  bool _disposed = false;

  MpvDriverSurface? get center => _center;
  MpvDriverSurface? get active => _active;
  int? get driverGeneration => _driverGeneration;

  /// A qualified Android panel opts in even when Android TV layout is off.
  static bool useNativeCenter({
    required bool android,
    required bool tv,
    required bool driverAvailable,
  }) => android && (tv || driverAvailable);

  static bool _driverAvailable = false;
  static bool get driverAvailable => _driverAvailable;
  static void setDriverAvailable(bool value) {
    _driverAvailable = value;
  }

  static Future<bool> probeDriverAvailability({
    MethodChannel channel = const MethodChannel('moonfin/driver_display'),
  }) async {
    try {
      final value = await channel.invokeMethod<Object?>('probe');
      if (value is Map && value['available'] is bool) {
        _driverAvailable = value['available'] == true;
      }
    } catch (_) {}
    return _driverAvailable;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.catchError((Object _) {});
    return next;
  }

  bool _acceptsGeneration(int generation) =>
      _latestGeneration == null || generation > _latestGeneration!;

  Future<void> centerReady(MpvDriverSurface surface) => _enqueue(() async {
    if (_disposed || surface.wid == 0) return;
    final previous = _center;
    _center = surface;
    if (_driverGeneration != null) {
      if (previous != null && previous.wid != surface.wid) {
        await _releaseRef(previous.wid);
      }
      return;
    }
    if (previous == surface && _active == surface) return;
    await _attach(surface);
    _active = surface;
    if (previous != null && previous.wid != surface.wid) {
      await _releaseRef(previous.wid);
    }
  });

  Future<void> driverReady(int generation, MpvDriverSurface surface) =>
      _enqueue(() async {
        if (_disposed ||
            generation <= (_latestGeneration ?? -1) ||
            surface.wid == 0) {
          return;
        }
        _latestGeneration = generation;
        final previousGeneration = _driverGeneration;
        _driverGeneration = generation;
        final previous = _active;
        if (previous == surface) return;
        try {
          await _attach(surface);
        } catch (_) {
          _driverGeneration = previousGeneration;
          if (previous != null && previous != surface) {
            // A failed output cycle can leave vo null. Put the exact previous
            // owner back before retiring the failed reference.
            try {
              await _attach(previous);
            } catch (_) {}
          }
          if (previous?.wid != surface.wid && _center?.wid != surface.wid) {
            await _releaseRef(surface.wid);
          }
          rethrow;
        }
        _active = surface;
        if (previous != null &&
            previous.wid != surface.wid &&
            previous.wid != _center?.wid) {
          await _releaseRef(previous.wid);
        }
      });

  Future<void> restoreCenter(int generation) => _enqueue(() async {
    if (_disposed) return;
    if (!_acceptsGeneration(generation)) {
      if (_driverGeneration != generation) return;
    } else {
      _latestGeneration = generation;
    }
    final driver = _active;
    final center = _center;
    if (_driverGeneration == null) return;
    if (center == null) {
      // Keep the driver ref while a center surface is not available yet.
      return;
    }
    if (driver?.wid != center.wid) {
      await _attach(center);
      _active = center;
      if (driver != null && driver.wid != center.wid) {
        await _releaseRef(driver.wid);
      }
    }
    _driverGeneration = null;
  });

  Future<void> centerDestroyed({int? wid}) => _enqueue(() async {
    if (_disposed || _driverGeneration != null) return;
    final center = _center;
    if (center == null || (wid != null && center.wid != wid)) return;
    _center = null;
    if (_active?.wid == center.wid) {
      await _detach();
      _active = null;
    }
    await _releaseRef(center.wid);
  });

  Future<void> dispose() => _enqueue(() async {
    if (_disposed) return;
    _disposed = true;
    final active = _active;
    final center = _center;
    _active = null;
    _center = null;
    _driverGeneration = null;
    if (active != null) await _detach();
    if (active != null && active.wid != center?.wid) {
      await _releaseRef(active.wid);
    }
    if (center != null) await _releaseRef(center.wid);
  });
}
