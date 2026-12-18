import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/util/platform_detection.dart';
import 'package:moonfin_native_video/moonfin_native_video.dart';

const _center = MpvDriverSurface(wid: 101, width: 1280, height: 720);
const _driver = MpvDriverSurface(wid: 202, width: 2000, height: 810);
const _newDriver = MpvDriverSurface(wid: 303, width: 2000, height: 810);

class _Output {
  final calls = <String>[];
  final refs = <int>{};
  MpvDriverSurface? active;
  Completer<void>? heldAttach;
  Completer<void>? attachStarted;
  int? failWid;

  late final MpvDriverSurfaceHandoff handoff = MpvDriverSurfaceHandoff(
    attach: (surface) async {
      calls.add('attach:${surface.wid}:${surface.width}x${surface.height}');
      if (heldAttach != null) {
        if (attachStarted?.isCompleted == false) attachStarted!.complete();
        await heldAttach!.future;
      }
      if (failWid == surface.wid) throw StateError('failed $failWid');
      active = surface;
      calls.add('attached:${surface.wid}');
    },
    detach: () async {
      calls.add('detach:${active?.wid}');
      active = null;
    },
    releaseRef: (wid) async {
      calls.add('release:$wid');
      expect(refs.remove(wid), isTrue, reason: 'released ref $wid twice');
    },
  );

  void own(MpvDriverSurface surface) => refs.add(surface.wid);

  List<int> get released => calls
      .where((call) => call.startsWith('release:'))
      .map((call) => int.parse(call.split(':').last))
      .toList();
}

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    PlatformDetection.setTvMode(false);
  });

  test(
    'center wid is retained and restored exactly after a driver handoff',
    () async {
      final out = _Output()
        ..own(_center)
        ..own(_driver);
      await out.handoff.centerReady(_center);
      await out.handoff.driverReady(10, _driver);

      expect(out.handoff.center, _center);
      expect(out.handoff.active, _driver);
      expect(out.handoff.driverGeneration, 10);
      expect(out.active, _driver);
      expect(out.released, isEmpty);
      expect(out.refs, contains(_center.wid));

      await out.handoff.restoreCenter(10);
      expect(out.handoff.active, _center);
      expect(out.handoff.driverGeneration, isNull);
      expect(out.active, _center);
      expect(out.released, [_driver.wid]);
      expect(out.refs, {_center.wid});
      expect(out.calls, [
        'attach:101:1280x720',
        'attached:101',
        'attach:202:2000x810',
        'attached:202',
        'attach:101:1280x720',
        'attached:101',
        'release:202',
      ]);
    },
  );

  test(
    'same center ref and repeated restore never release the live ref',
    () async {
      final out = _Output()
        ..own(_center)
        ..own(_driver);
      await out.handoff.centerReady(_center);
      await out.handoff.driverReady(1, _driver);
      await out.handoff.restoreCenter(1);
      await out.handoff.restoreCenter(1);
      await out.handoff.centerReady(_center);
      expect(out.active, _center);
      expect(out.released, [_driver.wid]);
      expect(out.refs, {_center.wid});
    },
  );

  test('stale driver and center destroy callbacks cannot steal or release the live refs', () async {
    final out = _Output()
      ..own(_center)
      ..own(_driver)
      ..own(_newDriver);
    await out.handoff.centerReady(_center);
    await out.handoff.driverReady(2, _driver);
    await out.handoff.driverReady(3, _newDriver);
    await out.handoff.driverReady(2, _driver);
    await out.handoff.restoreCenter(2);
    await out.handoff.centerDestroyed(wid: _driver.wid);
    expect(out.active, _newDriver);
    expect(out.handoff.center, _center);
    expect(out.released, [_driver.wid]);

    await out.handoff.restoreCenter(3);
    expect(out.active, _center);
    expect(out.released, [_driver.wid, _newDriver.wid]);
    expect(out.refs, {_center.wid});
  });

  test('center detach while a driver owns output does not teardown or release center', () async {
    final out = _Output()
      ..own(_center)
      ..own(_driver);
    await out.handoff.centerReady(_center);
    await out.handoff.driverReady(4, _driver);
    await out.handoff.centerDestroyed();
    await out.handoff.centerDestroyed(wid: _center.wid);
    expect(out.active, _driver);
    expect(out.handoff.center, _center);
    expect(out.released, isEmpty);
    expect(out.calls, isNot(contains('detach:202')));
    await out.handoff.restoreCenter(4);
    expect(out.active, _center);
  });

  test('restore before driver ready fences that generation and a later driver still works', () async {
    final out = _Output()
      ..own(_center)
      ..own(_newDriver);
    await out.handoff.centerReady(_center);
    await out.handoff.restoreCenter(5);
    await out.handoff.driverReady(5, _driver);
    expect(out.active, _center);
    expect(out.released, isEmpty);
    await out.handoff.driverReady(6, _newDriver);
    expect(out.active, _newDriver);
    expect(out.refs, {_center.wid, _newDriver.wid});
  });

  test('a held handoff releases the replaced ref only after the new wid is attached', () async {
    final out = _Output()
      ..own(_center)
      ..own(_driver);
    await out.handoff.centerReady(_center);
    out.heldAttach = Completer<void>();
    out.attachStarted = Completer<void>();
    final switchBack = out.handoff.driverReady(7, _driver);
    await out.attachStarted!.future;
    expect(out.active, _center);
    expect(out.released, isEmpty);
    final restored = out.handoff.restoreCenter(7);
    out.heldAttach!.complete();
    await Future.wait([switchBack, restored]);
    expect(out.active, _center);
    expect(out.released, [_driver.wid]);
    final driverAttach = out.calls.indexWhere(
      (c) => c.startsWith('attach:202:'),
    );
    final driverAttached = out.calls.indexOf('attached:202');
    final centerRestored = out.calls.indexWhere(
      (c) => c == 'attached:101',
      driverAttach,
    );
    expect(centerRestored, greaterThan(driverAttached));
  });

  test('failed driver attach leaves the exact center and releases only the failed ref', () async {
    final out = _Output()
      ..own(_center)
      ..own(_driver);
    await out.handoff.centerReady(_center);
    out.failWid = _driver.wid;
    await expectLater(out.handoff.driverReady(8, _driver), throwsStateError);
    expect(out.active, _center);
    expect(out.handoff.active, _center);
    expect(out.handoff.driverGeneration, isNull);
    expect(out.released, [_driver.wid]);
    expect(out.refs, {_center.wid});
  });

  test(
    'a failed restore never releases a still-owned driver or center ref',
    () async {
      final out = _Output()
        ..own(_center)
        ..own(_driver);
      await out.handoff.centerReady(_center);
      await out.handoff.driverReady(9, _driver);
      out.failWid = _center.wid;
      await expectLater(out.handoff.restoreCenter(9), throwsStateError);
      expect(out.active, _driver);
      expect(out.handoff.active, _driver);
      expect(out.released, isEmpty);
      out.failWid = null;
      await out.handoff.restoreCenter(9);
      expect(out.active, _center);
      expect(out.released, [_driver.wid]);
    },
  );

  test('explicit disposal releases distinct retained refs once and fences callbacks', () async {
    final out = _Output()
      ..own(_center)
      ..own(_driver);
    await out.handoff.centerReady(_center);
    await out.handoff.driverReady(11, _driver);
    await out.handoff.dispose();
    await out.handoff.dispose();
    await out.handoff.driverReady(12, _newDriver);
    await out.handoff.restoreCenter(11);
    expect(out.active, isNull);
    expect(out.released, [_driver.wid, _center.wid]);
    expect(out.refs, isEmpty);
  });

  test('the native view wires the handoff and keeps the existing MPV output sequence', () {
    final native = _source(
      'packages/moonfin_native_video/lib/src/native_video_view.dart',
    );
    final handoff = _optionalSource(
      'packages/moonfin_native_video/lib/src/mpv_driver_surface_handoff.dart',
    );
    final wiring = '$native\n$handoff';
    expect(
      native,
      contains('MpvDriverSurfaceHandoff'),
      reason: 'NativeVideoView must hook the tested seam',
    );
    expect(wiring, contains('centerReady('));
    expect(wiring, contains('centerDestroyed('));
    expect(wiring, contains('driverReady('));
    expect(wiring, contains('restoreCenter('));
    expect(wiring, contains("'releaseRef'"));
    expect(wiring, contains("'vo', 'null'"));
    expect(wiring, contains("'android-surface-size'"));
    expect(wiring, contains("'wid'"));
    expect(wiring, contains("'vid', 'auto'"));
    final ready = native.substring(
      native.indexOf('Future<void> _onSurfaceReady'),
      native.indexOf('Future<void> _applyZoomMode'),
    );
    expect(
      ready.indexOf("'vo', 'null'"),
      lessThan(ready.indexOf("'android-surface-size'")),
    );
    expect(
      ready.indexOf("'android-surface-size'"),
      lessThan(ready.indexOf("'wid'")),
    );
    expect(ready.indexOf("'wid'"), lessThan(ready.indexOf("'vid', 'auto'")));
    expect(ready, contains('sidBefore'));
    expect(ready, contains('_restoreSubtitleState'));
    expect(
      ready.indexOf("'vid', 'auto'"),
      lessThan(ready.indexOf('_restoreSubtitleState')),
    );
  });

  test('a qualified non-TV Android device opts into native MPV without widening TV behavior', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    PlatformDetection.setTvMode(false);
    expect(PlatformDetection.useNativeVideoSurface, isFalse);
    expect(
      MpvDriverSurfaceHandoff.useNativeCenter(
        android: true,
        tv: false,
        driverAvailable: true,
      ),
      isTrue,
    );
    expect(
      MpvDriverSurfaceHandoff.useNativeCenter(
        android: true,
        tv: false,
        driverAvailable: false,
      ),
      isFalse,
    );
    expect(
      MpvDriverSurfaceHandoff.useNativeCenter(
        android: false,
        tv: true,
        driverAvailable: true,
      ),
      isFalse,
    );
    PlatformDetection.setTvMode(true);
    expect(PlatformDetection.useNativeVideoSurface, isTrue);
    expect(
      MpvDriverSurfaceHandoff.useNativeCenter(
        android: true,
        tv: true,
        driverAvailable: false,
      ),
      isTrue,
    );
    PlatformDetection.setTvMode(false);
    final backend = _source('lib/playback/media_kit_player_backend.dart');
    expect(backend, contains('PlatformDetection.useNativeVideoSurface'));
    expect(
      _source('lib/ui/screens/playback/video_player_screen.dart'),
      contains('MpvDriverSurfaceHandoff.useNativeCenter'),
    );
    expect(
      _source('lib/ui/screens/livetv/live_tv_player_screen.dart'),
      contains('MpvDriverSurfaceHandoff.useNativeCenter'),
    );
    final view = _source(
      'packages/moonfin_native_video/lib/src/native_video_view.dart',
    );
    expect(view, contains('sub-visibility'));
    expect(view, contains('secondary-sid'));
  });
}

String _optionalSource(String relative) {
  for (final root in [Directory.current, Directory.current.parent]) {
    final file = File('${root.path}/$relative');
    if (file.existsSync()) return file.readAsStringSync();
  }
  return '';
}

String _source(String relative) {
  for (final root in [Directory.current, Directory.current.parent]) {
    final file = File('${root.path}/$relative');
    if (file.existsSync()) return file.readAsStringSync();
  }
  fail('cannot find $relative from ${Directory.current.path}');
}
