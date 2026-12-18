import 'dart:async';

import 'package:flutter/material.dart';
import 'package:playback_core/playback_core.dart';

import '../../../playback/driver_display_output.dart';
import '../../../playback/playback_lifecycle_handler.dart';

/// Ties a single player route to native output; queue/tune changes do not reset it.
class DriverDisplayScreenBinding {
  DriverDisplayScreenBinding({
    required this.backend,
    required this.prefersMedia3,
    required this.changed,
    required this.showControls,
  });

  final PlayerBackend? Function() backend;
  final bool Function() prefersMedia3;
  final VoidCallback changed;
  final VoidCallback showControls;
  final output = DriverDisplayOutput();
  Future<void>? _resetFuture;

  bool get pinned => output.state.isDriver;

  void attach() {
    output.addListener(changed);
    if (DriverDisplayOutput.supported) unawaited(output.probe());
  }

  void dispose({bool userLeave = true}) {
    output.removeListener(changed);
    unawaited(reset(userLeave: userLeave));
    output.dispose();
  }

  Future<void> reset({bool userLeave = true}) {
    if (!DriverDisplayOutput.supported) return Future<void>.value();
    if (_resetFuture != null) return _resetFuture!;
    if (userLeave) PlaybackLifecycleHandler.userLeftPlayback(backend());
    return _resetFuture = output.resetForExit();
  }

  Widget build(BuildContext context) => Positioned(
    bottom: MediaQuery.paddingOf(context).bottom + 100,
    left: MediaQuery.paddingOf(context).left + 16,
    child: control(),
  );

  Widget control() => DriverDisplayToggle(
    output: output,
    backend: () => DriverDisplayOutput.backendFor(
      backend(),
      prefersMedia3: prefersMedia3(),
    ),
    onChanged: showControls,
  );
}

/// Deliberately outside the configurable OSD and its hide/lock layers.
class DriverDisplayToggle extends StatelessWidget {
  const DriverDisplayToggle({
    super.key,
    required this.output,
    required this.backend,
    required this.onChanged,
  });

  final DriverDisplayOutput output;
  final DriverDisplayBackend Function() backend;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final state = output.state;
    if (!state.available) return const SizedBox.shrink();
    final label = state.isDriver ? 'Center display' : 'Driver display';
    return Material(
      color: const Color(0xD90E1028),
      borderRadius: BorderRadius.circular(24),
      child: IconButton(
        key: const ValueKey('driver-display-toggle'),
        tooltip: label,
        icon: Icon(
          state.isDriver ? Icons.tv_rounded : Icons.directions_car_rounded,
        ),
        color: Colors.white,
        style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
        onPressed: () async {
          final target = state.isDriver
              ? DriverDisplayTarget.center
              : DriverDisplayTarget.driver;
          if (await output.switchTo(target, backend: backend())) onChanged();
        },
      ),
    );
  }
}
