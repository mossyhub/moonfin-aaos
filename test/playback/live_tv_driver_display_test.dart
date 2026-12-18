import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:mocktail/mocktail.dart';
import 'package:playback_core/playback_core.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:moonfin/auth/models/user.dart';
import 'package:moonfin/auth/repositories/user_repository.dart';
import 'package:moonfin/data/models/aggregated_item.dart';
import 'package:moonfin/data/services/log_service.dart';
import 'package:moonfin/data/services/user_data_sync.dart';
import 'package:moonfin/data/viewmodels/live_tv_guide_view_model.dart';
import 'package:moonfin/l10n/app_localizations.dart';
import 'package:moonfin/platform/pip_service.dart';
import 'package:moonfin/preference/preference_constants.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/ui/screens/livetv/live_tv_player_screen.dart';
import 'package:moonfin/ui/screensaver/screensaver_controller.dart';
import 'package:moonfin/util/platform_detection.dart';

const _channel = MethodChannel('moonfin/driver_display');
const _toggle = ValueKey('driver-display-toggle');
int _fixtureGeneration = 1000;

class _Client extends Mock implements MediaServerClient {}

class _LiveApi extends Mock implements LiveTvApi {}

class _Library extends Mock implements UserLibraryApi {}

class _Log extends Fake implements LogService {
  @override
  void playback(
    String message, {
    LogLevel level = LogLevel.debug,
    Object? error,
  }) {}
}

class _Screensaver extends Fake implements ScreensaverController {
  @override
  void setPlaybackActive(bool active) {}
}

class _Backend extends Fake implements PlayerBackend {
  @override
  LiveSeekWindow? get liveSeekWindow => null;
  @override
  Stream<void> get tracksChangedStream => const Stream.empty();
  @override
  List<EmbeddedCaptionTrack> get embeddedCaptionTracks => const [];
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> configureSubtitleStyle({
    int? textColor,
    int? backgroundColor,
    int? strokeColor,
    double? fontSize,
    int? fontWeight,
    double? verticalOffset,
    double? strokeScale,
    int? shadowColor,
    double? shadowOffset,
    double? shadowBlur,
    String? fontFamily,
  }) async {}
}

class _Manager extends PlaybackManager {
  final backendFake = _Backend();
  final channels = <String>[];
  final transport = <String>[];
  int stops = 0;
  StreamResolutionResult? resolution;
  final _bringup = StreamController<PlaybackBringupState>.broadcast();
  @override
  PlayerBackend? get backend => backendFake;
  @override
  StreamResolutionResult? get currentResolution => resolution;
  @override
  Stream<PlaybackBringupState> get bringupStateStream => Stream.multi((c) {
    final sub = _bringup.stream.listen(c.add);
    c.onCancel = () {
      sub.cancel();
      return Future<void>.value();
    };
  }, isBroadcast: true);
  @override
  Future<void> playItems(
    List<dynamic> items, {
    int startIndex = 0,
    Duration startPosition = Duration.zero,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    String? mediaSourceId,
    bool pinMediaSource = false,
    bool audioSelectionExplicit = false,
    bool subtitleSelectionExplicit = false,
    bool enableDirectPlay = true,
    bool enableDirectStream = true,
    bool enableTranscoding = true,
    bool autoPlay = true,
    bool carryTrackSelections = false,
    bool stopCurrentAsFinished = false,
  }) async {
    final id = (items.first as AggregatedItem).id;
    channels.add(id);
    _bringup.add(
      PlaybackBringupState(
        phase: PlaybackBringupPhase.opening,
        sessionToken: 1,
        itemId: id,
      ),
    );
    _bringup.add(
      PlaybackBringupState(
        phase: PlaybackBringupPhase.ready,
        sessionToken: 1,
        itemId: id,
      ),
    );
    state.setPlaying(true);
  }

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
  Future<void> stop({bool userInitiated = true}) async {
    stops++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Manager manager;
  late PipService pip;
  late List<MethodCall> calls;
  late String target;
  late int generation;
  late bool available;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Map<String, Object?> payload() => {
    'available': available,
    'target': target,
    'generation': generation,
    if (available) ...{'displayId': 9, 'width': 1280, 'height': 720},
  };

  setUp(() async {
    PlatformDetection.setTvMode(false);
    PlatformDetection.setInterfaceLayout(InterfaceLayout.automatic);
    userDataSync.reset();
    SharedPreferences.setMockInitialValues({});
    final store = PreferenceStore();
    await store.init();
    final prefs = UserPreferences(store);
    await prefs.set(
      UserPreferences.playbackEnginePreference,
      PlaybackEnginePreference.media3,
    );
    final live = _LiveApi();
    when(
      () => live.getGuide(
        channelIds: any(named: 'channelIds'),
        startDate: any(named: 'startDate'),
        endDate: any(named: 'endDate'),
        fields: any(named: 'fields'),
        enableTotalRecordCount: any(named: 'enableTotalRecordCount'),
        userId: any(named: 'userId'),
      ),
    ).thenAnswer((_) async => const <String, dynamic>{'Items': []});
    when(live.getTimers).thenAnswer((_) async => const <String, dynamic>{});
    final library = _Library();
    final client = _Client();
    when(() => client.userLibraryApi).thenReturn(library);
    when(() => client.baseUrl).thenReturn('http://server');
    when(() => client.userId).thenReturn('user');
    when(() => client.liveTvApi).thenReturn(live);
    manager = _Manager();
    pip = PipService();
    GetIt.instance
      ..registerSingleton<PlaybackManager>(manager)
      ..registerSingleton<UserPreferences>(prefs)
      ..registerSingleton<MediaServerClient>(client)
      ..registerSingleton<ScreensaverController>(_Screensaver())
      ..registerSingleton<PipService>(pip)
      ..registerSingleton<LogService>(_Log())
      ..registerSingleton<UserRepository>(
        UserRepository()..setCurrentUser(
          PrivateUser(
            id: 'u1',
            name: 'Viewer',
            serverId: 's1',
            accessToken: 't',
            lastUsed: DateTime(2026),
            canManageLiveTv: true,
          ),
        ),
      );
    calls = [];
    target = 'center';
    available = true;
    generation = _fixtureGeneration += 100;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'probe') return payload();
      if (call.method == 'switch') {
        target = (call.arguments as Map)['target'] as String;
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
    PlatformDetection.setTvMode(false);
    userDataSync.reset();
    manager.dispose();
    pip.dispose();
    await GetIt.instance.reset();
    messenger.setMockMethodCallHandler(_channel, null);
  });

  const channels = [
    GuideChannel(id: 'one', name: 'One', rawData: {}),
    GuideChannel(id: 'two', name: 'Two', rawData: {}),
  ];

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
          GoRoute(
            path: '/play',
            builder: (_, _) =>
                const LiveTvPlayerScreen(channels: channels, startIndex: 0),
          ),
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
          home: const LiveTvPlayerScreen(channels: channels, startIndex: 0),
        ),
      );
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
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

  testWidgets('Live TV driver playback survives Home without restoring center', (tester) async {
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

  testWidgets('Live TV exposes the pinned toggle and keeps center controls', (
    tester,
  ) async {
    await GetIt.instance<UserPreferences>().set(
      UserPreferences.controlsHideDelay,
      1000,
    );
    manager.resolution = const StreamResolutionResult(
      streamUrl: 'http://server/live',
      mediaSourceId: 'source',
      playMethod: StreamPlayMethod.directStream,
      mediaStreams: [
        {'Index': 1, 'Type': 'Audio', 'Language': 'eng'},
        {'Index': 2, 'Type': 'Audio', 'Language': 'fra'},
        {'Index': 3, 'Type': 'Subtitle', 'Language': 'eng'},
      ],
    );
    await mount(tester);
    expect(find.byKey(_toggle), findsOneWidget);
    expect(label('Driver display'), findsOneWidget);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(calls.last.arguments, {'target': 'driver', 'backend': 'media3'});
    expect(label('Center display'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byIcon(Icons.audiotrack_rounded), findsOneWidget);
    expect(find.byIcon(Icons.subtitles_rounded), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(_toggle), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.pause_rounded));
    await tester.pump();
    expect(manager.transport, contains('pause'));
    expect(label('Center display'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Live TV auto-hides normally when output is unavailable', (
    tester,
  ) async {
    available = false;
    await GetIt.instance<UserPreferences>().set(
      UserPreferences.controlsHideDelay,
      1000,
    );
    await mount(tester);
    expect(find.byKey(_toggle), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    expect(calls.where((c) => c.method == 'switch'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('channel tuning retains output and Back never strands return', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    final switches = calls.where((c) => c.method == 'switch').length;
    await tester.sendKeyEvent(LogicalKeyboardKey.channelDown);
    await tester.pump();
    expect(manager.channels, ['one', 'two']);
    expect(target, 'driver');
    expect(calls.where((c) => c.method == 'switch'), hasLength(switches));
    expect(calls.where((c) => c.method == 'restoreCenter'), isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(_toggle), findsOneWidget);
    expect(manager.stops, 0);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(calls.last.arguments, {'target': 'center', 'backend': 'media3'});
    expect(label('Driver display'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('explicit Live TV exit restores center', (tester) async {
    await mount(tester, routed: true);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(label('Center display'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(manager.stops, 1);
    expect(calls.where((c) => c.method == 'restoreCenter'), hasLength(1));
    expect(target, 'center');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
