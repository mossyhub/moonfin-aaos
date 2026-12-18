import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:playback_core/playback_core.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:moonfin/auth/models/user.dart';
import 'package:moonfin/auth/repositories/user_repository.dart';
import 'package:moonfin/data/models/aggregated_item.dart';
import 'package:moonfin/data/services/cast/cast_service.dart';
import 'package:moonfin/data/services/cast/cast_target.dart';
import 'package:moonfin/data/services/cast/native_airplay_channel.dart';
import 'package:moonfin/data/services/cast/native_cast_channel.dart';
import 'package:moonfin/data/services/cast/native_dlna_channel.dart';
import 'package:moonfin/data/services/media_server_client_factory.dart';
import 'package:moonfin/data/services/theme_music_service.dart';
import 'package:moonfin/l10n/app_localizations.dart';
import 'package:moonfin/platform/pip_service.dart';
import 'package:moonfin/playback/playback_lifecycle_handler.dart';
import 'package:moonfin/preference/preference_constants.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/ui/screens/playback/kids_player_controls.dart';
import 'package:moonfin/ui/screens/playback/osd_buttons.dart';
import 'package:moonfin/ui/screens/playback/video_player_screen.dart';
import 'package:moonfin/ui/screensaver/screensaver_controller.dart';
import 'package:moonfin/util/platform_detection.dart';

import '../util/media_segment_fakes.dart';

const _channel = MethodChannel('moonfin/driver_display');
const _toggle = ValueKey('driver-display-toggle');
int _fixtureGeneration = 1000;

class _Images extends Fake implements ImageApi {
  @override
  String getBackdropImageUrl(
    String itemId, {
    int? index,
    int? maxWidth,
    int? maxHeight,
    String? tag,
  }) => 'https://server/$itemId/backdrop';
}

class _Library extends Fake implements UserLibraryApi {
  @override
  Future<void> markPlayed(String itemId) async {}
}

class _Client extends Fake implements MediaServerClient {
  final items = FakeItemsApi();
  final library = _Library();
  @override
  ServerType get serverType => ServerType.jellyfin;
  @override
  ItemsApi get itemsApi => items;
  @override
  ImageApi get imageApi => _Images();
  @override
  UserLibraryApi get userLibraryApi => library;
  @override
  TrickplayApi? get trickplayApi => null;
}

class _Factory extends Fake implements MediaServerClientFactory {
  @override
  MediaServerClient? getClientIfExists(String id) => null;
  @override
  MediaServerClient clientForServerOrActive(String? serverId) =>
      GetIt.instance<MediaServerClient>();
}

class _Cast extends Fake implements CastService {
  @override
  final activeKindNotifier = ValueNotifier<CastTargetKind?>(null);
  @override
  final castItemNotifier = ValueNotifier<AggregatedItem?>(null);
  @override
  final remoteStateNotifier = ValueNotifier<String?>(null);
  @override
  final remotePositionNotifier = ValueNotifier<int>(0);
  @override
  CastTargetKind? get activeKind => activeKindNotifier.value;
}

class _Theme extends Fake implements ThemeMusicService {
  @override
  void setExternalAudioActive(bool active) {}
}

class _Screensaver extends Fake implements ScreensaverController {
  @override
  void setPlaybackActive(bool active) {}
}

class _Lifecycle extends Fake implements PlaybackLifecycleHandler {}

class _Users extends Fake implements UserRepository {
  @override
  User? get currentUser => null;
}

class _Manager extends PlaybackManager {
  final transport = <String>[];
  final seeks = <Duration>[];
  int stops = 0;
  StreamResolutionResult? resolution;
  @override
  StreamResolutionResult? get currentResolution => resolution;
  @override
  Future<void> pause() async {
    transport.add('pause');
    state.setPlaying(false);
  }

  @override
  Future<void> resume() async {
    transport.add('resume');
    state.setPlaying(true);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    state.setPosition(position);
  }

  @override
  Future<void> stop({bool userInitiated = true}) async {
    stops++;
  }

  @override
  Future<void> stopAsFinished() async {
    stops++;
  }

  @override
  Future<void> nextInQueue() async {
    queueService.next();
  }
}

AggregatedItem _item(String id) => AggregatedItem(
  id: id,
  serverId: 'server',
  rawData: {
    'Id': id,
    'Name': id,
    'Type': 'Episode',
    'SeriesName': 'Series',
    'PlaylistItemId': 'entry-$id',
    'MediaStreams': [
      {'Index': 1, 'Type': 'Audio', 'Language': 'eng'},
      {'Index': 2, 'Type': 'Audio', 'Language': 'fra'},
      {'Index': 3, 'Type': 'Subtitle', 'Language': 'eng'},
    ],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Manager manager;
  late PipService pip;
  late List<MethodCall> calls;
  late bool available;
  late String target;
  late int generation;
  late String? reason;

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Map<String, Object?> payload() => {
    'available': available,
    'target': target,
    'generation': generation,
    if (reason != null) 'reason': reason,
    if (available) ...{'displayId': 9, 'width': 1280, 'height': 720},
  };

  setUp(() async {
    PlatformDetection.setTvMode(false);
    PlatformDetection.setInterfaceLayout(InterfaceLayout.automatic);
    SharedPreferences.setMockInitialValues({});
    final store = PreferenceStore();
    await store.init();
    final prefs = UserPreferences(store);
    await prefs.set(
      UserPreferences.playbackEnginePreference,
      PlaybackEnginePreference.media3,
    );
    manager = _Manager();
    pip = PipService();
    GetIt.instance
      ..registerSingleton<PlaybackManager>(manager)
      ..registerSingleton<UserPreferences>(prefs)
      ..registerSingleton<MediaServerClient>(_Client())
      ..registerSingleton<MediaServerClientFactory>(_Factory())
      ..registerSingleton<CastService>(_Cast())
      ..registerSingleton<NativeCastChannel>(NativeCastChannel())
      ..registerSingleton<NativeDlnaChannel>(NativeDlnaChannel())
      ..registerSingleton<NativeAirPlayChannel>(NativeAirPlayChannel())
      ..registerSingleton<PipService>(pip)
      ..registerSingleton<PlaybackLifecycleHandler>(_Lifecycle())
      ..registerSingleton<ThemeMusicService>(_Theme())
      ..registerSingleton<ScreensaverController>(_Screensaver())
      ..registerSingleton<UserRepository>(_Users());
    calls = [];
    available = true;
    target = 'center';
    generation = _fixtureGeneration += 100;
    reason = null;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'probe') return payload();
      if (call.method == 'switch') {
        final args = call.arguments as Map;
        target = args['target'] as String;
        generation++;
        return payload();
      }
      if (call.method == 'restoreCenter') {
        target = 'center';
        generation++;
        return payload();
      }
      return null;
    });
  });

  tearDown(() async {
    manager.dispose();
    pip.dispose();
    await GetIt.instance.reset();
    messenger.setMockMethodCallHandler(_channel, null);
    PlatformDetection.setTvMode(false);
  });

  Future<void> mount(WidgetTester tester, {bool routed = false}) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (routed) {
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
          GoRoute(path: '/play', builder: (_, _) => const VideoPlayerScreen()),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
        ),
      );
      unawaited(router.push('/play'));
    } else {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: const VideoPlayerScreen(),
        ),
      );
    }
    await tester.pumpAndSettle();
  }

  Future<void> emit(WidgetTester tester) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('stateChanged', payload()),
      ),
      (_) {},
    );
    await tester.pump();
  }

  Finder label(String text) => find.byTooltip(text);

  Future<void> leaveForeground(WidgetTester tester) async {
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await messenger.handlePlatformMessage(
      'org.moonfin.androidtv/pip',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onUserLeftApp'),
      ),
      (_) {},
    );
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
  }

  testWidgets('driver playback survives Home without restoring center', (tester) async {
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(target, 'driver');
    final restores = calls.where((c) => c.method == 'restoreCenter').length;
    await leaveForeground(tester);
    expect(target, 'driver');
    expect(calls.where((c) => c.method == 'restoreCenter'), hasLength(restores));
    expect(manager.stops, 0);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('the pinned toggle is outside configurable OSD buttons', (
    tester,
  ) async {
    await GetIt.instance<UserPreferences>().set(
      osdButtonLayout.hiddenPreference,
      'driverDisplay,subtitles,audio',
    );
    await mount(tester);
    expect(calls.where((c) => c.method == 'probe'), isNotEmpty);
    expect(find.byKey(_toggle), findsOneWidget);
    expect(label('Driver display'), findsOneWidget);
    expect(label('Center display'), findsNothing);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('unavailable output does not offer a switch or strand center', (
    tester,
  ) async {
    available = false;
    reason = 'no-driver-display';
    await mount(tester);
    expect(find.byKey(_toggle), findsNothing);
    expect(label('Driver display'), findsNothing);
    expect(find.byType(Slider), findsOneWidget);
    expect(calls.where((c) => c.method == 'switch'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'driver keeps center transport visible through auto-hide and tap',
    (tester) async {
      await GetIt.instance<UserPreferences>().set(
        UserPreferences.controlsHideDelay,
        1000,
      );
      manager.state.setDuration(const Duration(minutes: 10));
      manager.state.setPosition(const Duration(minutes: 2));
      await mount(tester);
      await tester.tap(find.byKey(_toggle));
      await tester.pump();
      expect(calls.last.arguments, {'target': 'driver', 'backend': 'media3'});
      expect(label('Center display'), findsOneWidget);
      manager.state.setPlaying(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(find.byKey(_toggle), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      await tester.tapAt(const Offset(400, 250));
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      expect(find.byKey(_toggle), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await tester.pump();
      expect(manager.transport, contains('pause'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(manager.transport, contains('resume'));
      expect(label('Center display'), findsOneWidget);
      await tester.tap(find.byKey(_toggle));
      await tester.pump();
      expect(calls.last.arguments, {'target': 'center', 'backend': 'media3'});
      expect(label('Driver display'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('Back cannot strand return and explicit exit restores center', (
    tester,
  ) async {
    manager.queueService.setQueue([_item('first'), _item('second')]);
    await mount(tester, routed: true);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(label('Center display'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(_toggle), findsOneWidget);
    expect(manager.stops, 0);
    expect(label('Center display'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(manager.stops, 1);
    expect(calls.where((c) => c.method == 'restoreCenter'), hasLength(1));
    expect(target, 'center');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('queue/episode advance preserves the driver target', (
    tester,
  ) async {
    manager.queueService.setQueue([_item('first'), _item('second')]);
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(label('Center display'), findsOneWidget);
    final switches = calls.where((c) => c.method == 'switch').length;
    await manager.nextInQueue();
    await tester.pump();
    expect(manager.queueService.currentItem, isA<AggregatedItem>());
    expect((manager.queueService.currentItem as AggregatedItem).id, 'second');
    expect(target, 'driver');
    expect(calls.where((c) => c.method == 'switch'), hasLength(switches));
    expect(calls.where((c) => c.method == 'restoreCenter'), isEmpty);
    expect(label('Center display'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('subtitle and audio controls stay on the center touchscreen', (
    tester,
  ) async {
    manager.queueService.setQueue([_item('first')]);
    manager.resolution = const StreamResolutionResult(
      streamUrl: 'http://server/stream',
      mediaSourceId: 'source',
      playMethod: StreamPlayMethod.directPlay,
      mediaStreams: [
        {'Index': 1, 'Type': 'Audio', 'Language': 'eng'},
        {'Index': 2, 'Type': 'Audio', 'Language': 'fra'},
        {'Index': 3, 'Type': 'Subtitle', 'Language': 'eng'},
      ],
    );
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(find.byIcon(Icons.audiotrack_outlined), findsOneWidget);
    expect(find.byIcon(Icons.subtitles_outlined), findsOneWidget);
    await tester.tap(find.byIcon(Icons.audiotrack_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Audio Track'), findsOneWidget);
    expect(target, 'driver');
    await tester.tapAt(const Offset(20, 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.subtitles_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Subtitle Track'), findsOneWidget);
    expect(target, 'driver');
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('manual OSD hiding cannot strand the pinned return', (
    tester,
  ) async {
    final prefs = GetIt.instance<UserPreferences>();
    await prefs.set(UserPreferences.osdLockEnabled, true);
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(find.byKey(_toggle), findsOneWidget);
    expect(label('Center display'), findsOneWidget);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(target, 'center');
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Kids Mode also has a pinned return and working play', (
    tester,
  ) async {
    await GetIt.instance<UserPreferences>().set(
      UserPreferences.kidsModeEnabled,
      true,
    );
    await mount(tester);
    expect(find.byType(KidsPlayerControls), findsOneWidget);
    expect(find.byKey(_toggle), findsOneWidget);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(label('Center display'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(manager.transport, contains('resume'));
    expect(label('Center display'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('native loss returns center and reveals the ordinary OSD', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(label('Center display'), findsOneWidget);
    available = false;
    target = 'center';
    generation++;
    reason = 'display-removed';
    await emit(tester);
    expect(find.byKey(_toggle), findsNothing);
    expect(find.byType(Slider), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
