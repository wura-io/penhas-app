import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/core/managers/native_audio_record_services.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/core/states/audio_permission_state.dart';

class _Configuration implements IApiServerConfigure {
  String token = 'test-only';
  Uri endpoint = Uri.parse('https://backend.example.test');
  @override
  Uri get baseUri => endpoint;
  @override
  Future<String?> get apiToken async => token;
  @override
  Future<String> get userAgent async => 'test';
}

class _AwaitingConfiguration extends _Configuration {
  final tokenRead = Completer<String?>();

  @override
  Future<String?> get apiToken => tokenRead.future;
}

class _GateNextConfiguration extends _Configuration {
  final nextToken = Completer<String?>();
  int reads = 0;

  @override
  Future<String?> get apiToken =>
      ++reads > 2 ? nextToken.future : Future.value(token);
}

class _GrantedRecorder extends NativeAudioRecordServices {
  _GrantedRecorder({
    http.Client? client,
    IApiServerConfigure? configuration,
    Future<(int, int)> Function()? durations,
  }) : super(
            configuration: configuration ?? _Configuration(),
            durations: durations ?? (() async => (30, 900)),
            client: client);

  @override
  Future<AudioPermissionState> requestPermission() async =>
      const AudioPermissionState.granted();
}

class _AwaitingPermissionRecorder extends NativeAudioRecordServices {
  _AwaitingPermissionRecorder(this.permission)
      : super(
            configuration: _Configuration(), durations: () async => (30, 900));

  final Completer<AudioPermissionState> permission;

  @override
  Future<AudioPermissionState> requestPermission() => permission.future;
}

class _FailingDurationsRecorder extends NativeAudioRecordServices {
  _FailingDurationsRecorder()
      : super(
          configuration: _Configuration(),
          durations: () async => throw StateError('duration unavailable'),
        );

  @override
  Future<AudioPermissionState> requestPermission() async =>
      const AudioPermissionState.granted();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('penhas/evidence');
  const events = MethodChannel('penhas/evidence/events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockMethodCallHandler(events, null);
  });

  test('stop without a session reports an absent capture, not stop failure',
      () async {
    final recorder = _GrantedRecorder();
    try {
      await expectLater(
          recorder.stop(), throwsA(isA<RecordingSessionUnavailableError>()));
    } finally {
      await recorder.dispose();
    }
  });

  test(
      'failed duration lookup cancels listener without stopping another capture',
      () async {
    final eventsCalled = <String>[];
    final calls = <String>[];
    messenger.setMockMethodCallHandler(events, (call) async {
      eventsCalled.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'stop') return null;
      throw StateError('Unexpected native call: ${call.method}');
    });
    final recorder = _FailingDurationsRecorder();
    try {
      await expectLater(recorder.start(), throwsStateError);
      expect(calls, isNot(contains('start')));
      expect(calls, isNot(contains('stop')));
      expect(eventsCalled, containsAllInOrder(['listen', 'cancel']));
    } finally {
      await recorder.dispose();
    }
  });

  test('native busy start does not stop the session that won the race',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        throw PlatformException(code: 'busy', message: 'Other session active');
      }
      if (call.method == 'cleanupStart') {
        return {
          'state': 'failed',
          'session': (call.arguments as Map)['session'],
        };
      }
      throw StateError('Unexpected native call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await expectLater(recorder.start(), throwsA(isA<PlatformException>()));
      expect(calls, contains('start'));
      expect(calls, isNot(contains('stop')));
    } finally {
      await recorder.dispose();
    }
  });

  test(
      'partial native start failure finalizes its capture before forgetting it',
      () async {
    String? startedSession;
    var reads = 0;
    var cleanups = 0;
    var userStops = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        return ++reads <= 2
            ? {'state': 'idle'}
            : {'state': 'recording', 'session': startedSession};
      }
      if (call.method == 'start') {
        startedSession = (call.arguments as Map)['session'] as String;
        throw PlatformException(
            code: 'snapshot', message: 'session read failed');
      }
      if (call.method == 'stop' || call.method == 'cleanupStart') {
        if (call.method == 'stop') userStops++;
        if (call.method == 'cleanupStart') cleanups++;
        expect((call.arguments as Map)['session'], startedSession);
        return {'state': 'stopped', 'session': startedSession};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await expectLater(recorder.start(), throwsA(isA<PlatformException>()));
      expect(cleanups, 1);
      expect(userStops, 0);
    } finally {
      await recorder.dispose();
    }
  });

  for (final outcome in ['stopped', 'failed', 'different-session']) {
    test('stop confirms persisted $outcome for the active session', () async {
      messenger.setMockMethodCallHandler(events, (_) async => null);
      String? startedSession;
      var stateReads = 0;
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'configuredOwner') return 'owner';
        if (call.method == 'getState') {
          stateReads++;
          return {'state': 'idle'};
        }
        if (call.method == 'start') {
          startedSession =
              (call.arguments as Map<Object?, Object?>)['session'] as String;
          return null;
        }
        if (call.method == 'stop') {
          expect((call.arguments as Map)['session'], startedSession);
          return {
            'state': outcome == 'failed' ? 'failed' : 'stopped',
            'session':
                outcome == 'different-session' ? 'previous' : startedSession,
          };
        }
        if (call.method == 'cleanupStart') {
          expect((call.arguments as Map)['session'], startedSession);
          return {'state': 'failed', 'session': startedSession};
        }
        throw StateError('Unexpected call: ${call.method}');
      });
      final recorder = _GrantedRecorder();
      try {
        await recorder.start();
        expect(startedSession, isNotEmpty);
        if (outcome == 'stopped') {
          await recorder.stop();
        } else {
          await expectLater(recorder.stop(), throwsStateError);
        }
        expect(stateReads, 2);
      } finally {
        await recorder.dispose();
      }
    });
  }

  test('an iOS stop exception retains the session until confirmation',
      () async {
    messenger.setMockMethodCallHandler(events, (_) async => null);
    String? session;
    var stateReads = 0;
    var stops = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        if (++stateReads <= 2) return {'state': 'idle'};
        return {'state': 'stopped', 'session': session};
      }
      if (call.method == 'start') {
        session =
            (call.arguments as Map<Object?, Object?>)['session'] as String;
        return null;
      }
      if (call.method == 'stop') {
        stops++;
        if (stops == 1) {
          throw PlatformException(code: 'finalization', message: 'disk failed');
        }
        if (stops == 2) return null;
        return {'state': 'stopped', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await recorder.start();
      await expectLater(recorder.stop(), throwsA(isA<PlatformException>()));
      await expectLater(recorder.stop(), throwsStateError);
      await recorder.stop();
      expect(stops, 3);
    } finally {
      await recorder.dispose();
    }
  });

  test('dispose retains a live session until cleanup is confirmed', () async {
    messenger.setMockMethodCallHandler(events, (_) async => null);
    String? session;
    var cleanups = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        return null;
      }
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], session);
        throw PlatformException(code: 'finalization');
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], session);
        if (++cleanups == 1) {
          throw PlatformException(code: 'still-recording');
        }
        return {'state': 'failed', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    await recorder.start();
    await expectLater(recorder.stop(), throwsA(isA<PlatformException>()));

    await expectLater(recorder.dispose(), throwsA(isA<PlatformException>()));
    await recorder.dispose();
    expect(cleanups, 2);
  });

  test('failed start after interruption never signs an explicit user stop',
      () async {
    String? session;
    var reads = 0;
    var cleanups = 0;
    var userStops = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        return ++reads <= 2
            ? {'state': 'idle'}
            : {'state': 'interrupted', 'session': session};
      }
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        throw PlatformException(code: 'route_changed');
      }
      if (call.method == 'cleanupStart') {
        cleanups++;
        expect((call.arguments as Map)['session'], session);
        return {'state': 'interrupted', 'session': session};
      }
      if (call.method == 'stop') {
        userStops++;
        return {'state': 'stopped', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await expectLater(recorder.start(), throwsA(isA<PlatformException>()));
      expect(cleanups, 1);
      expect(userStops, 0);
    } finally {
      await recorder.dispose();
    }
  });

  test('failed preflight never stops a previous unconfirmed session', () async {
    final configuration = _GateNextConfiguration();
    String? previousSession;
    var stops = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        previousSession = (call.arguments as Map)['session'] as String;
        return null;
      }
      if (call.method == 'stop') {
        stops++;
        return {'state': 'failed', 'session': previousSession};
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], previousSession);
        return {'state': 'failed', 'session': previousSession};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder(configuration: configuration);
    try {
      await recorder.start();
      await expectLater(recorder.stop(), throwsStateError);

      final starting = recorder.start();
      final failedStart = expectLater(starting, throwsStateError);
      final stopping = recorder.stop();
      configuration.nextToken.complete(null);
      await failedStart;
      await expectLater(stopping, throwsStateError);
      expect(stops, 1);
    } finally {
      await recorder.dispose();
    }
  });

  test(
      'failed start cleans its own session even if global state points elsewhere',
      () async {
    String? attempted;
    var reads = 0;
    var cleanups = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        return ++reads <= 2
            ? {'state': 'idle'}
            : {'state': 'recording', 'session': 'other-session'};
      }
      if (call.method == 'start') {
        attempted = (call.arguments as Map)['session'] as String;
        throw PlatformException(code: 'partialStart');
      }
      if (call.method == 'cleanupStart') {
        cleanups++;
        expect((call.arguments as Map)['session'], attempted);
        return {'state': 'failed', 'session': attempted!.toUpperCase()};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await expectLater(recorder.start(), throwsA(isA<PlatformException>()));
      expect(cleanups, 1);
      await expectLater(recorder.stop(), throwsStateError);
    } finally {
      await recorder.dispose();
    }
  });

  test('stop waits for a preflight session but not for the first sample',
      () async {
    final configuration = _AwaitingConfiguration();
    final nativeStart = Completer<void>();
    final startRequested = Completer<void>();
    String? startedSession;
    var stops = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        startedSession = (call.arguments as Map)['session'] as String;
        startRequested.complete();
        await nativeStart.future;
        return null;
      }
      if (call.method == 'stop') {
        stops++;
        expect((call.arguments as Map)['session'], startedSession);
        return {'state': 'stopped', 'session': startedSession};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder(configuration: configuration);
    final starting = recorder.start();
    try {
      final stopping = recorder.stop().then((_) => true, onError: (_) => false);
      configuration.tokenRead.complete('test-only');
      await startRequested.future.timeout(const Duration(seconds: 1));
      expect(await stopping.timeout(const Duration(seconds: 1)), isTrue);
      expect(stops, 1);
      expect(nativeStart.isCompleted, isFalse);
      nativeStart.completeError(StateError('stopped before first sample'));
      await expectLater(starting, throwsA(isA<PlatformException>()));
    } finally {
      final handled = starting.then<void>((_) {}, onError: (Object _) {});
      if (!nativeStart.isCompleted) {
        nativeStart.completeError(StateError('test cleanup'));
      }
      await handled;
      await recorder.dispose();
    }
  });

  test('start can fail before stop confirmation without confirming saved audio',
      () async {
    final nativeStart = Completer<void>();
    final nativeStop = Completer<Map<String, dynamic>>();
    final startRequested = Completer<void>();
    final stopRequested = Completer<void>();
    String? session;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        return nativeStart.isCompleted
            ? {'state': 'failed', 'session': session}
            : {'state': 'idle'};
      }
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        startRequested.complete();
        await nativeStart.future;
        return null;
      }
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], session);
        stopRequested.complete();
        return nativeStop.future;
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], session);
        return {'state': 'failed', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final starting = recorder.start();
    final startFailure =
        expectLater(starting, throwsA(isA<PlatformException>()));
    Future<void>? stopping;
    try {
      await startRequested.future;
      stopping = recorder.stop();
      final stopFailure = expectLater(stopping, throwsStateError);
      await stopRequested.future;
      nativeStart.completeError(StateError('no microphone samples'));
      await startFailure;
      expect(nativeStop.isCompleted, isFalse);
      nativeStop.complete({'state': 'failed', 'session': session});
      await stopFailure;
    } finally {
      if (!nativeStart.isCompleted) {
        nativeStart.completeError(StateError('test cleanup'));
      }
      if (!nativeStop.isCompleted) {
        nativeStop.complete({'state': 'failed', 'session': session});
      }
      await starting.then<void>((_) {}, onError: (Object _) {});
      await stopping?.then<void>((_) {}, onError: (Object _) {});
      await recorder.dispose();
    }
  });

  test('concurrent starts share the session that a pending stop targets',
      () async {
    final configuration = _AwaitingConfiguration();
    final nativeStart = Completer<void>();
    final nativeStarted = Completer<void>();
    final sessions = <String>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        sessions.add((call.arguments as Map)['session'] as String);
        if (!nativeStarted.isCompleted) nativeStarted.complete();
        await nativeStart.future;
        return null;
      }
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], sessions.single);
        return {'state': 'stopped', 'session': sessions.single};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder(configuration: configuration);
    final first = recorder.start();
    final second = recorder.start();
    final stopping = recorder.stop();
    final handledStop = stopping.then<void>((_) {}, onError: (Object _) {});
    try {
      configuration.tokenRead.complete('test-only');
      await nativeStarted.future;
      await stopping;
      expect(sessions, hasLength(1));
    } finally {
      if (!nativeStart.isCompleted) nativeStart.complete();
      await first.then<void>((_) {}, onError: (Object _) {});
      await second.then<void>((_) {}, onError: (Object _) {});
      await handledStop;
      await recorder.dispose();
    }
  });

  test('stop waits for a new pending start instead of confirming an older ID',
      () async {
    final configuration = _GateNextConfiguration();
    final sessions = <String>[];
    final stopped = <String>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        sessions.add((call.arguments as Map)['session'] as String);
        return null;
      }
      if (call.method == 'stop') {
        final session = (call.arguments as Map)['session'] as String;
        stopped.add(session);
        return {'state': 'stopped', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder(configuration: configuration);
    try {
      await recorder.start();
      final second = recorder.start();
      final stopping = recorder.stop();
      await Future<void>.delayed(Duration.zero);
      expect(stopped, isEmpty);

      configuration.nextToken.complete('test-only');
      await second;
      await stopping;
      expect(sessions, hasLength(2));
      expect(stopped, [sessions.last]);
    } finally {
      if (!configuration.nextToken.isCompleted) {
        configuration.nextToken.complete('test-only');
      }
      await recorder.dispose();
    }
  });

  test('replayed stopped event cannot finalize a session still starting',
      () async {
    final listening = Completer<MockStreamHandlerEventSink>();
    final durationsRequested = Completer<void>();
    final releaseDurations = Completer<(int, int)>();
    final eventChannel = EventChannel(events.name);
    messenger.setMockStreamHandler(
        eventChannel,
        MockStreamHandler.inline(
            onListen: (_, sink) => listening.complete(sink)));
    addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));
    var starts = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        starts++;
        return null;
      }
      if (call.method == 'cleanupStart') {
        return {
          'state': 'failed',
          'session': (call.arguments as Map)['session']
        };
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder(durations: () {
      durationsRequested.complete();
      return releaseDurations.future;
    });
    final progress = <AudioActivity>[];
    final subscription = recorder.onProgress.listen(progress.add);
    final starting = recorder.start();
    try {
      await durationsRequested.future;
      final sink = await listening.future;
      for (final state in ['stopped', 'failed', 'recording']) {
        sink.success({
          'type': 'state',
          'state': state,
          'session': 'previous-recording',
          'recoveryWarnings': ['previous-account-warning'],
        });
      }
      await Future<void>.delayed(Duration.zero);
      expect(progress, isEmpty);
      releaseDurations.complete((30, 900));
      await starting;
      expect(starts, 1);
    } finally {
      if (!releaseDurations.isCompleted) releaseDurations.complete((30, 900));
      await starting;
      await subscription.cancel();
      await recorder.dispose();
    }
  });

  test('failed native event belongs to the active session only', () async {
    final listening = Completer<MockStreamHandlerEventSink>();
    final eventChannel = EventChannel(events.name);
    messenger.setMockStreamHandler(
        eventChannel,
        MockStreamHandler.inline(
            onListen: (_, sink) => listening.complete(sink)));
    addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));
    String? session;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        return null;
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], session);
        return {'state': 'failed', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final progress = <AudioActivity>[];
    final subscription = recorder.onProgress.listen(progress.add);
    try {
      await recorder.start();
      final sink = await listening.future;
      sink.success({'type': 'state', 'state': 'failed'});
      sink.success({'type': 'state', 'state': 'failed', 'session': 'older'});
      await Future<void>.delayed(Duration.zero);
      expect(progress, isEmpty);

      sink.success({'type': 'state', 'state': 'failed', 'session': session});
      await Future<void>.delayed(Duration.zero);
      expect(progress.single.status, 'failed');
    } finally {
      await subscription.cancel();
      await recorder.dispose();
    }
  });

  test('failed start cleanup completes while a native stop is pending',
      () async {
    final nativeStart = Completer<void>();
    final nativeStop = Completer<Map<String, dynamic>>();
    final cleanup = Completer<Map<String, dynamic>>();
    final startRequested = Completer<void>();
    final stopRequested = Completer<void>();
    final cleanupRequested = Completer<void>();
    String? session;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        startRequested.complete();
        await nativeStart.future;
        return null;
      }
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], session);
        stopRequested.complete();
        return nativeStop.future;
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], session);
        cleanupRequested.complete();
        return cleanup.future;
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final starting = recorder.start();
    final startFailure =
        expectLater(starting, throwsA(isA<PlatformException>()));
    Future<void>? stopping;
    try {
      await startRequested.future;
      stopping = recorder.stop();
      final stopFailure = expectLater(stopping, throwsStateError);
      await stopRequested.future;
      nativeStart.completeError(PlatformException(code: 'first_read_failed'));
      await cleanupRequested.future;
      expect(nativeStop.isCompleted, isFalse);
      cleanup.complete({'state': 'failed', 'session': session});
      await startFailure;
      nativeStop.complete({'state': 'failed', 'session': session});
      await stopFailure;
    } finally {
      if (!nativeStart.isCompleted) {
        nativeStart.completeError(PlatformException(code: 'test_cleanup'));
      }
      if (!cleanup.isCompleted)
        cleanup.complete({'state': 'failed', 'session': session});
      if (!nativeStop.isCompleted)
        nativeStop.complete({'state': 'failed', 'session': session});
      await starting.then<void>((_) {}, onError: (Object _) {});
      await stopping?.then<void>((_) {}, onError: (Object _) {});
      await recorder.dispose();
    }
  });

  test('explicit needs-user-action state is visible without warning events',
      () async {
    messenger.setMockMethodCallHandler(events, (_) async => null);
    var reads = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'current-owner';
      if (call.method == 'getState') {
        return ++reads == 1
            ? {'type': 'state', 'state': 'idle'}
            : {
                'type': 'state',
                'state': 'needs_user_action',
                'session': 'current-session',
              };
      }
      if (call.method == 'start') return null;
      if (call.method == 'cleanupStart') {
        return {
          'state': 'failed',
          'session': (call.arguments as Map)['session']
        };
      }
      throw StateError('Unexpected native call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final statuses = <String>[];
    final subscription =
        recorder.onProgress.listen((activity) => statuses.add(activity.status));
    try {
      await recorder.start();
      expect(statuses, contains('needs_user_action'));
    } finally {
      await subscription.cancel();
      await recorder.dispose();
    }
  });

  test('late events from A cannot change the progress of active session B',
      () async {
    final eventChannel = EventChannel(events.name);
    late MockStreamHandlerEventSink sink;
    messenger.setMockStreamHandler(eventChannel,
        MockStreamHandler.inline(onListen: (_, events) => sink = events));
    addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));
    final sessions = <String>[];
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        sessions.add((call.arguments as Map)['session'] as String);
        return null;
      }
      if (call.method == 'stop') {
        final session = (call.arguments as Map)['session'] as String;
        return {'state': 'stopped', 'session': session};
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], sessions.last);
        return {'state': 'failed', 'session': sessions.last};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final progress = <AudioActivity>[];
    final subscription = recorder.onProgress.listen(progress.add);
    try {
      await recorder.start();
      await recorder.stop();
      await recorder.start();
      sink.success({
        'type': 'state',
        'state': 'stopped',
        'session': sessions.first,
        'elapsedMs': 6000
      });
      sink.success({
        'type': 'state',
        'state': 'recording',
        'session': sessions.last,
        'elapsedMs': 1000
      });
      await Future<void>.delayed(Duration.zero);

      expect(progress.map((event) => event.status), ['recording']);
      expect(progress.single.time, '00:01:00');
    } finally {
      await subscription.cancel();
      await recorder.dispose();
    }
  });

  test('stop confirms its own session without reading account latest state',
      () async {
    messenger.setMockMethodCallHandler(events, (_) async => null);
    String? session;
    var reads = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') {
        reads++;
        return reads <= 2
            ? {'state': 'idle'}
            : {'state': 'recording', 'session': 'B'};
      }
      if (call.method == 'start') {
        session =
            (call.arguments as Map<Object?, Object?>)['session'] as String;
        return null;
      }
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], session);
        return {'state': 'stopped', 'session': session};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await recorder.start();
      await recorder.stop();
      expect(reads, 2);
    } finally {
      await recorder.dispose();
    }
  });

  test('late confirmation of A does not discard a newly started B', () async {
    messenger.setMockMethodCallHandler(events, (_) async => null);
    final sessions = <String>[];
    final firstStopRequested = Completer<void>();
    final firstStop = Completer<Map<String, dynamic>>();
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        sessions.add((call.arguments as Map)['session'] as String);
        return null;
      }
      if (call.method == 'stop') {
        final session = (call.arguments as Map)['session'] as String;
        if (session == sessions.first) {
          firstStopRequested.complete();
          return firstStop.future;
        }
        expect(session, sessions.last);
        return {'session': session, 'state': 'stopped'};
      }
      throw StateError('Unexpected call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    try {
      await recorder.start();
      final endingA = recorder.stop();
      await firstStopRequested.future;
      await recorder.start();
      expect(sessions, hasLength(2));
      firstStop.complete({'session': sessions.first, 'state': 'stopped'});
      await endingA;
      await recorder.stop();
    } finally {
      await recorder.dispose();
    }
  });

  for (final recoveredState in ['stopped', 'needs_user_action']) {
    test('starts a new recording offline after $recoveredState', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call.method);
        if (call.method == 'configuredOwner') return 'persisted-owner';
        if (call.method == 'getState') return {'state': recoveredState};
        if (call.method == 'start') return null;
        if (call.method == 'cleanupStart') {
          return {
            'state': 'failed',
            'session': (call.arguments as Map)['session'],
          };
        }
        throw StateError('Unexpected native call: ${call.method}');
      });
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        throw http.ClientException('No network');
      });
      final recorder = _GrantedRecorder(client: client);
      try {
        await recorder.start();
        expect(calls, contains('start'));
        expect(requests, 0);
      } finally {
        await recorder.dispose();
        client.close();
      }
    });
  }

  for (final state in ['stopped', 'recording']) {
    test('never starts or attaches to $state from an unprepared account',
        () async {
      var requested = false;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(methods, (call) async {
        calls.add(call.method);
        if (call.method == 'configuredOwner') return null;
        if (call.method == 'getState') return {'state': state};
        return null;
      });
      final client = MockClient((_) async {
        requested = true;
        throw http.ClientException('Offline');
      });
      final recorder = _GrantedRecorder(client: client);
      try {
        await expectLater(recorder.start(), throwsStateError);
        expect(calls, ['configuredOwner']);
        expect(requested, isFalse);
      } finally {
        await recorder.dispose();
        client.close();
      }
    });
  }

  test('recovery warnings are read again after configuring current owner',
      () async {
    var configured = false;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') {
        return configured ? 'persisted-owner' : null;
      }
      if (call.method == 'configure') {
        configured = true;
        return null;
      }
      if (call.method == 'getState') {
        return {
          'type': 'state',
          'state': 'failed',
          'recoveryWarnings': [
            configured ? 'finalization_uncertain' : 'other-account-warning'
          ],
        };
      }
      if (call.method == 'start') return null;
      if (call.method == 'cleanupStart') {
        return {
          'state': 'failed',
          'session': (call.arguments as Map)['session']
        };
      }
      throw StateError('Unexpected native call: ${call.method}');
    });
    final client = MockClient((request) async {
      expect(request.headers['x-api-key'], 'test-only');
      const issuer = 'https://backend.example.test';
      return http.Response(
          jsonEncode({
            'issuer': issuer,
            'subject': '1',
            'owner': sha256.convert(utf8.encode('$issuer\n1')).toString(),
          }),
          200);
    });
    final recorder = _GrantedRecorder(client: client);
    final activity = recorder.onProgress.first;
    try {
      await configureNativeAudio(_Configuration(), client: client);
      await recorder.start();
      expect((await activity).recoveryWarnings, ['finalization_uncertain']);
    } finally {
      await recorder.dispose();
      client.close();
    }
  });

  for (final state in ['recording', 'interrupted', 'resuming', 'paused']) {
    test('reattaches to native $state with its persisted captured duration',
        () async {
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'configuredOwner') return 'persisted-owner';
        if (call.method == 'getState') {
          return {
            'type': 'state',
            'state': state,
            'session': 'existing-session',
            'elapsedMs': 5500,
            'gaps': [
              {
                'start': '2026-01-01T10:00:00Z',
                'end': null,
                'bounds': 'estimated'
              },
            ],
          };
        }
        if (call.method == 'cleanupStart') {
          expect((call.arguments as Map)['session'], 'existing-session');
          return {'state': 'failed', 'session': 'existing-session'};
        }
        throw PlatformException(
            code: 'busy', message: 'Capture is already active');
      });
      final recorder = _GrantedRecorder();
      final activity = recorder.onProgress.first;
      try {
        await recorder.start();
        final current = await activity;
        expect(current.status, state);
        expect(current.time, '00:05:50');
        expect(current.gaps.single.start, '2026-01-01T10:00:00Z');
        expect(current.gaps.single.end, isNull);
        expect(current.gapCount, 1);
      } finally {
        await recorder.dispose();
      }
    });
  }

  test('dispose during permission prevents capture after permission returns',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      throw StateError('Unexpected native call: ${call.method}');
    });
    final permission = Completer<AudioPermissionState>();
    final recorder = _AwaitingPermissionRecorder(permission);
    final starting = recorder.start();
    final disposing = recorder.dispose();
    permission.complete(const AudioPermissionState.granted());

    await expectLater(starting, throwsStateError);
    await disposing.timeout(const Duration(seconds: 1));
    expect(calls, isNot(contains('start')));
  });

  test('dispose after capture opens confirms its session was cleaned',
      () async {
    String? session;
    var cleanups = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return {'state': 'idle'};
      if (call.method == 'start') {
        session = (call.arguments as Map)['session'] as String;
        return null;
      }
      if (call.method == 'cleanupStart') {
        expect((call.arguments as Map)['session'], session);
        cleanups++;
        return {'state': 'stopped', 'session': session};
      }
      throw StateError('Unexpected native call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    await recorder.start();
    await recorder.dispose();
    expect(cleanups, 1);
  });

  test('dispose during an active state read stops that session after the read',
      () async {
    final nativeState = Completer<Map<String, dynamic>>();
    var stops = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'configuredOwner') return 'owner';
      if (call.method == 'getState') return nativeState.future;
      if (call.method == 'stop') {
        expect((call.arguments as Map)['session'], 'previous-session');
        stops++;
        return {'state': 'stopped', 'session': 'previous-session'};
      }
      throw StateError('Unexpected native call: ${call.method}');
    });
    final recorder = _GrantedRecorder();
    final starting = recorder.start();
    final disposing = recorder.dispose();
    nativeState.complete({'state': 'recording', 'session': 'previous-session'});

    await expectLater(starting, throwsStateError);
    await disposing.timeout(const Duration(seconds: 1));
    expect(stops, 1);
  });
}
