import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/playback/driver_display_output.dart';

const _channel = MethodChannel('moonfin/driver_display');

Map<String, Object?> _payload({
  bool available = true,
  String target = 'center',
  int generation = 1,
  String? reason,
}) => {
  'available': available,
  'target': target,
  'generation': generation,
  if (reason != null) 'reason': reason,
  if (available) ...{'displayId': 42, 'width': 1280, 'height': 720},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late DriverDisplayOutput output;
  late Future<dynamic> Function(MethodCall) answer;

  setUp(() {
    calls = [];
    answer = (_) async => _payload();
    messenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      return answer(call);
    });
    output = DriverDisplayOutput(channel: _channel);
  });

  tearDown(() {
    output.dispose();
    messenger.setMockMethodCallHandler(_channel, null);
  });

  Future<void> emit(Map<String, Object?> payload) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('stateChanged', payload),
      ),
      (_) {},
    );
  }

  test('center is the default and the native map decodes optional facts', () {
    expect(output.state.available, isFalse);
    expect(output.state.target, DriverDisplayTarget.center);
    expect(output.state.generation, 0);
    expect(output.state.isDriver, isFalse);
    expect(output.state.reason, isNull);

    final state = DriverDisplayState.fromMap(
      _payload(target: 'driver', generation: 7, reason: 'ready'),
    );
    expect(state.available, isTrue);
    expect(state.target, DriverDisplayTarget.driver);
    expect(state.isDriver, isTrue);
    expect(state.generation, 7);
    expect(state.reason, 'ready');
    expect(state.displayId, 42);
    expect(state.width, 1280);
    expect(state.height, 720);

    final missing = DriverDisplayState.fromMap({
      'available': false,
      'target': 'driver',
      'generation': 8,
      'reason': 'no-driver-display',
    });
    expect(missing.available, isFalse);
    expect(missing.target, DriverDisplayTarget.center);
    expect(missing.reason, 'no-driver-display');
    expect(missing.displayId, isNull);
  });

  test('probe calls the frozen channel and publishes its result', () async {
    answer = (_) async => _payload(generation: 4);
    final state = await output.probe();
    expect(calls.single.method, 'probe');
    expect(calls.single.arguments, isNull);
    expect(state.available, isTrue);
    expect(output.state.available, state.available);
    expect(output.state.target, state.target);
    expect(output.state.generation, 4);
  });

  test(
    'missing channel, bad payload and unavailable capability stay center',
    () async {
      answer = (_) async => throw MissingPluginException();
      expect((await output.probe()).available, isFalse);
      expect(output.state.target, DriverDisplayTarget.center);
      answer = (_) async => {'available': 'yes', 'target': 'invalid'};
      expect((await output.probe()).available, isFalse);
      expect(output.state.target, DriverDisplayTarget.center);
      answer = (_) async => _payload(available: false, reason: 'disabled');
      expect((await output.probe()).reason, 'disabled');
      expect(
        await output.switchTo(
          DriverDisplayTarget.driver,
          backend: DriverDisplayBackend.media3,
        ),
        isFalse,
      );
      expect(calls.map((c) => c.method), ['probe', 'probe', 'probe']);
    },
  );

  test('a missing native channel clears an earlier available state', () async {
    await output.probe();
    expect(output.state.available, isTrue);
    answer = (_) async => throw MissingPluginException();
    await output.probe();
    expect(output.state.available, isFalse);
    expect(output.state.target, DriverDisplayTarget.center);
  });

  test('switch sends exact backend and target, then restores center', () async {
    answer = (call) async {
      if (call.method == 'probe') return _payload();
      if (call.method == 'switch') {
        final args = call.arguments as Map;
        return _payload(target: args['target'] as String, generation: 2);
      }
      return _payload(generation: 3);
    };
    await output.probe();
    expect(
      await output.switchTo(
        DriverDisplayTarget.driver,
        backend: DriverDisplayBackend.media3,
      ),
      isTrue,
    );
    expect(calls.last.arguments, {'target': 'driver', 'backend': 'media3'});
    expect(output.state.isDriver, isTrue);
    expect(
      await output.switchTo(
        DriverDisplayTarget.driver,
        backend: DriverDisplayBackend.mpv,
      ),
      isTrue,
    );
    expect(calls.last.arguments, {'target': 'driver', 'backend': 'mpv'});
    expect(
      await output.switchTo(
        DriverDisplayTarget.center,
        backend: DriverDisplayBackend.media3,
      ),
      isTrue,
    );
    expect(calls.last.arguments, {'target': 'center', 'backend': 'media3'});
    expect(output.state.isDriver, isFalse);
    await output.restoreCenter();
    expect(calls.last.method, 'restoreCenter');
    expect(calls.last.arguments, isNull);
  });

  test('a failed switch does not pretend that output moved', () async {
    answer = (call) async {
      if (call.method == 'probe') return _payload();
      if (call.method == 'switch' &&
          (call.arguments as Map)['target'] == 'driver' &&
          (call.arguments as Map)['backend'] == 'media3') {
        throw PlatformException(code: 'switch-failed');
      }
      return _payload(generation: 3);
    };
    await output.probe();
    expect(
      await output.switchTo(
        DriverDisplayTarget.driver,
        backend: DriverDisplayBackend.media3,
      ),
      isFalse,
    );
    expect(output.state.target, DriverDisplayTarget.center);

    await emit(_payload(target: 'driver', generation: 2));
    expect(output.state.isDriver, isTrue);
    expect(
      await output.switchTo(
        DriverDisplayTarget.center,
        backend: DriverDisplayBackend.mpv,
      ),
      isTrue,
    );
    expect(output.state.isDriver, isFalse);
  });

  test(
    'stateChanged updates facts and ignores a superseded generation',
    () async {
      await output.probe();
      final notifications = <DriverDisplayTarget>[];
      output.addListener(() => notifications.add(output.state.target));
      await emit(_payload(target: 'driver', generation: 4));
      await emit(_payload(target: 'center', generation: 3));
      expect(output.state.target, DriverDisplayTarget.driver);
      expect(output.state.generation, 4);
      expect(notifications, [DriverDisplayTarget.driver]);
      await emit(_payload(available: false, generation: 5, reason: 'removed'));
      expect(output.state.available, isFalse);
      expect(output.state.target, DriverDisplayTarget.center);
      expect(output.state.reason, 'removed');
      expect(output.state.displayId, isNull);
    },
  );

  test('a stale probe cannot undo a newer native event', () async {
    final held = Completer<Map<String, Object?>>();
    answer = (_) => held.future;
    final pending = output.probe();
    await emit(_payload(target: 'driver', generation: 4));
    held.complete(_payload(generation: 1));
    await pending;
    expect(output.state.target, DriverDisplayTarget.driver);
    expect(output.state.generation, 4);
  });

  test(
    'a displaced route does not clear the current native listener',
    () async {
      final newer = DriverDisplayOutput(channel: _channel);
      try {
        output.dispose();
        await emit(_payload(target: 'driver', generation: 8));
        expect(newer.state.isDriver, isTrue);
      } finally {
        newer.dispose();
      }
    },
  );

  test(
    'explicit exit resets to center and fences an older switch result',
    () async {
      final held = Completer<Map<String, Object?>>();
      answer = (call) async {
        if (call.method == 'probe') return _payload(target: 'driver');
        if (call.method == 'switch') return held.future;
        return _payload(generation: 10);
      };
      await output.probe();
      final pending = output.switchTo(
        DriverDisplayTarget.driver,
        backend: DriverDisplayBackend.media3,
      );
      await output.resetForExit();
      expect(calls.last.method, 'restoreCenter');
      expect(output.state.target, DriverDisplayTarget.center);
      held.complete(_payload(target: 'driver', generation: 2));
      expect(await pending, isFalse);
      expect(output.state.target, DriverDisplayTarget.center);
      await emit(_payload(target: 'driver', generation: 2));
      expect(output.state.target, DriverDisplayTarget.center);
    },
  );

  test('center restore is harmless when native is unavailable', () async {
    answer = (_) async => throw MissingPluginException();
    await output.restoreCenter();
    await output.resetForExit();
    expect(output.state.target, DriverDisplayTarget.center);
    expect(calls.map((c) => c.method), contains('restoreCenter'));
  });
}
