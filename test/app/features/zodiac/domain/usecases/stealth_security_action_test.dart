import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/entities/user_location.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/core/managers/location_services.dart';
import 'package:penhas/app/core/states/location_permission_state.dart';
import 'package:penhas/app/features/help_center/data/models/alert_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/guardian_repository.dart';
import 'package:penhas/app/features/zodiac/domain/usecases/stealth_security_action.dart';

class MockLocationServices extends Mock implements ILocationServices {}

class MockAudioRecordServices extends Mock implements IAudioRecordServices {}

class MockGuardianRepository extends Mock implements IGuardianRepository {}

class FakeUserLocationEntity extends Fake implements UserLocationEntity {}

class FakeWidget extends Fake implements StatelessWidget {
  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) {
    return super.toString();
  }
}

void main() {
  late ILocationServices locationServices;
  late IAudioRecordServices audioServices;
  late IGuardianRepository guardianRepository;
  late StealthSecurityAction stealthSecurityAction;

  setUpAll(() {
    registerFallbackValue(FakeWidget());
    registerFallbackValue(FakeUserLocationEntity());
  });

  setUp(() {
    locationServices = MockLocationServices();
    audioServices = MockAudioRecordServices();
    guardianRepository = MockGuardianRepository();
    stealthSecurityAction = StealthSecurityAction(
      locationService: locationServices,
      audioServices: audioServices,
      guardianRepository: guardianRepository,
    );
  });

  void _configureMock() {
    when(() => locationServices.currentLocation())
        .thenAnswer((_) async => right(UserLocationEntity()));
    when(() => locationServices.requestPermission(
            title: any(named: 'title'), description: any(named: 'description')))
        .thenAnswer((_) async => LocationPermissionState.denied());

    when(() => locationServices.isPermissionGranted())
        .thenAnswer((_) async => true);

    when(() => guardianRepository.alert(any())).thenAnswer(
        (_) async => right(AlertModel(title: 'title', message: 'message')));
    when(() => audioServices.start()).thenAnswer((_) async => {});
    when(() => audioServices.onProgress)
        .thenAnswer((_) => const Stream.empty());
  }

  group(StealthSecurityAction, () {
    test(
      'start() trigger guardian and start audio recording',
      () async {
        // arrange
        _configureMock();
        // act
        await stealthSecurityAction.start();
        // assert
        verify(() => locationServices.currentLocation()).called(1);
        verify(() => guardianRepository.alert(any())).called(1);
        verify(() => audioServices.start()).called(1);
      },
    );

    test(
      'stop() stops native recording',
      () async {
        // arrange
        _configureMock();
        when(() => audioServices.stop()).thenAnswer((_) async => {});
        // act
        await stealthSecurityAction.start();
        await stealthSecurityAction.stop();
        // assert
        verify(() => audioServices.stop()).called(1);
      },
    );

    test(
      'dispose() stop recording and dispose services',
      () async {
        // arrange
        _configureMock();
        when(() => audioServices.stop()).thenAnswer((_) async => {});
        when(() => audioServices.dispose()).thenAnswer((_) async => {});
        // act
        await stealthSecurityAction.start();
        await stealthSecurityAction.dispose();
        // assert
        verify(() => audioServices.stop()).called(1);
        verify(() => audioServices.dispose()).called(1);
      },
    );

    test('dispose without capture does not call native stop', () async {
      when(() => audioServices.dispose()).thenAnswer((_) async {});

      await stealthSecurityAction.dispose();
      verifyNever(() => audioServices.stop());
      verify(() => audioServices.dispose()).called(1);
    });

    test('dispose after an explicit stop never repeats the native stop',
        () async {
      _configureMock();
      when(() => audioServices.stop()).thenAnswer((_) async {});
      when(() => audioServices.dispose()).thenAnswer((_) async {});
      await stealthSecurityAction.start();
      await stealthSecurityAction.stop();

      await stealthSecurityAction.dispose();

      verify(() => audioServices.stop()).called(1);
      verify(() => audioServices.dispose()).called(1);
    });

    test('failed stop during dispose still releases listeners', () async {
      _configureMock();
      when(() => audioServices.stop())
          .thenThrow(StateError('finalization unavailable'));
      when(() => audioServices.dispose()).thenAnswer((_) async {});
      await stealthSecurityAction.start();

      await stealthSecurityAction.dispose();
      verify(() => audioServices.stop()).called(1);
      verify(() => audioServices.dispose()).called(1);
    });

    test('failed native cleanup stays observable and can be retried', () async {
      _configureMock();
      var stops = 0;
      var cleanups = 0;
      when(() => audioServices.stop()).thenAnswer((_) async {
        if (++stops == 1) throw StateError('microphone still active');
      });
      when(() => audioServices.dispose()).thenAnswer((_) async {
        if (++cleanups == 1) throw StateError('cleanup not confirmed');
      });
      await stealthSecurityAction.start();

      await expectLater(stealthSecurityAction.dispose(), throwsStateError);
      await stealthSecurityAction.dispose();
      expect(stops, 2);
      expect(cleanups, 2);
    });

    test('stop requested during start waits and finalizes that capture',
        () async {
      _configureMock();
      final pendingStart = Completer<void>();
      when(() => audioServices.start()).thenAnswer((_) => pendingStart.future);
      when(() => audioServices.stop()).thenAnswer((_) async {});

      final starting = stealthSecurityAction.start();
      await untilCalled(() => audioServices.start());
      final stopping = stealthSecurityAction.stop();
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => audioServices.stop());
      pendingStart.complete();
      await starting;
      await stopping;

      verify(() => audioServices.stop()).called(1);
    });

    test('failed native start still lets a pending stop release the microphone',
        () async {
      _configureMock();
      final pendingStart = Completer<void>();
      when(() => audioServices.start()).thenAnswer((_) => pendingStart.future);
      when(() => audioServices.stop()).thenAnswer((_) async {});

      final starting = stealthSecurityAction.start();
      await untilCalled(() => audioServices.start());
      final stopping = stealthSecurityAction.stop();
      pendingStart.completeError(StateError('failed after opening microphone'));
      await expectLater(starting, throwsStateError);
      await stopping;

      verify(() => audioServices.stop()).called(1);
    });

    test('another start while already recording never replaces its capture',
        () async {
      _configureMock();
      when(() => audioServices.stop()).thenAnswer((_) async {});
      await stealthSecurityAction.start();
      await stealthSecurityAction.start();
      await stealthSecurityAction.stop();

      verify(() => guardianRepository.alert(any())).called(1);
      verify(() => audioServices.start()).called(1);
      verify(() => audioServices.stop()).called(1);
    });

    test('dispose waits for a stop already in progress without retrying it',
        () async {
      _configureMock();
      final pendingStop = Completer<void>();
      when(() => audioServices.stop()).thenAnswer((_) => pendingStop.future);
      when(() => audioServices.dispose()).thenAnswer((_) async {});
      await stealthSecurityAction.start();

      final stopping = stealthSecurityAction.stop();
      await untilCalled(() => audioServices.stop());
      final disposing = stealthSecurityAction.dispose();
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => audioServices.dispose());
      pendingStop.complete();
      await stopping;
      await disposing;

      verify(() => audioServices.stop()).called(1);
      verify(() => audioServices.dispose()).called(1);
    });

    test('a second start waits until the previous recording has stopped',
        () async {
      _configureMock();
      final stoppingNative = Completer<void>();
      when(() => audioServices.stop()).thenAnswer((_) => stoppingNative.future);
      await stealthSecurityAction.start();

      final stopping = stealthSecurityAction.stop();
      await untilCalled(() => audioServices.stop());
      final restarting = stealthSecurityAction.start();
      await Future<void>.delayed(Duration.zero);
      verify(() => audioServices.start()).called(1);
      stoppingNative.complete();
      await stopping;
      await restarting;
      verify(() => audioServices.start()).called(1);
    });

    test('a start queued after a stop during first start opens a new capture',
        () async {
      _configureMock();
      final firstCapture = Completer<void>();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      var starts = 0;
      when(() => audioServices.start()).thenAnswer((_) {
        if (++starts == 1) return firstCapture.future;
        nativeEvents.add(AudioActivity('00:00:00', 0, status: 'recording'));
        return Future<void>.value();
      });
      when(() => audioServices.stop()).thenAnswer((_) async {});
      final running = <bool>[];
      final subscription = stealthSecurityAction.isRunning.listen(running.add);
      addTearDown(subscription.cancel);

      final first = stealthSecurityAction.start();
      await untilCalled(() => audioServices.start());
      final stopping = stealthSecurityAction.stop();
      final restarting = stealthSecurityAction.start();
      firstCapture.complete();
      await Future.wait([first, stopping, restarting]);
      await Future<void>.delayed(Duration.zero);

      expect(starts, 2);
      expect(running.last, isTrue);
    });

    test('dispose during queued restart never requests location again',
        () async {
      _configureMock();
      final nativeStop = Completer<void>();
      when(() => audioServices.stop()).thenAnswer((_) => nativeStop.future);
      when(() => audioServices.dispose()).thenAnswer((_) async {});
      await stealthSecurityAction.start();

      final stopping = stealthSecurityAction.stop();
      await untilCalled(() => audioServices.stop());
      final restarting = stealthSecurityAction.start();
      final disposing = stealthSecurityAction.dispose();
      nativeStop.complete();
      await Future.wait([stopping, restarting, disposing]);

      verify(() => locationServices.requestPermission(
          title: any(named: 'title'),
          description: any(named: 'description'))).called(1);
    });

    test('a stop queued after a restart also stops the replacement recording',
        () async {
      _configureMock();
      final firstStop = Completer<void>();
      var stops = 0;
      when(() => audioServices.stop()).thenAnswer(
          (_) => ++stops == 1 ? firstStop.future : Future<void>.value());
      await stealthSecurityAction.start();

      final stoppingOld = stealthSecurityAction.stop();
      await untilCalled(() => audioServices.stop());
      final startingNew = stealthSecurityAction.start();
      final stoppingNew = stealthSecurityAction.stop();
      firstStop.complete();
      await stoppingOld;
      await startingNew;
      await stoppingNew;

      expect(stops, 2);
    });

    test('failed native stop keeps running state until a retry is confirmed',
        () async {
      _configureMock();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      when(() => audioServices.start()).thenAnswer((_) async {
        nativeEvents.add(AudioActivity('00:00:00', 0, status: 'recording'));
      });
      final states = <bool>[];
      final subscription = stealthSecurityAction.isRunning.listen(states.add);
      addTearDown(subscription.cancel);
      var stops = 0;
      when(() => audioServices.stop()).thenAnswer((_) {
        if (++stops == 1) return Future.error(StateError('native stop failed'));
        return Future<void>.value();
      });
      await stealthSecurityAction.start();
      await Future<void>.delayed(Duration.zero);
      expect(states.last, isTrue);

      await expectLater(stealthSecurityAction.stop(), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(states.last, isTrue);
      await stealthSecurityAction.stop();
      await Future<void>.delayed(Duration.zero);
      expect(states.last, isFalse);
      expect(stops, 2);
    });

    test('failed start before session can retry after microphone permission',
        () async {
      _configureMock();
      var starts = 0;
      when(() => audioServices.start()).thenAnswer((_) async {
        if (++starts == 1) throw StateError('microphone permission denied');
      });
      when(() => audioServices.stop())
          .thenThrow(RecordingSessionUnavailableError());

      await expectLater(stealthSecurityAction.start(), throwsStateError);
      await stealthSecurityAction.start();

      expect(starts, 2);
      verify(() => guardianRepository.alert(any())).called(2);
    });

    test('native failed state releases a stopped microphone for a fresh start',
        () async {
      _configureMock();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      when(() => audioServices.stop())
          .thenThrow(StateError('no saved recording'));
      await stealthSecurityAction.start();

      await expectLater(stealthSecurityAction.stop(), throwsStateError);
      nativeEvents.add(AudioActivity('00:00:01', 0, status: 'failed'));
      await Future<void>.delayed(Duration.zero);
      await stealthSecurityAction.start();

      verify(() => audioServices.start()).called(2);
    });

    test('needs-user-action terminal state permits a new guarded capture',
        () async {
      _configureMock();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      final running = <bool>[];
      final subscription = stealthSecurityAction.isRunning.listen(running.add);
      addTearDown(subscription.cancel);
      await stealthSecurityAction.start();
      nativeEvents
          .add(AudioActivity('00:00:01', 0, status: 'needs_user_action'));
      await Future<void>.delayed(Duration.zero);
      expect(running.last, isFalse);

      await stealthSecurityAction.start();

      verify(() => guardianRepository.alert(any())).called(2);
      verify(() => audioServices.start()).called(2);
    });

    for (final terminal in ['paused', 'interrupted', 'stopped', 'failed']) {
      test('start completion cannot overwrite a native $terminal state',
          () async {
        _configureMock();
        final nativeEvents = StreamController<AudioActivity>.broadcast();
        addTearDown(nativeEvents.close);
        final nativeStart = Completer<void>();
        when(() => audioServices.onProgress)
            .thenAnswer((_) => nativeEvents.stream);
        when(() => audioServices.start()).thenAnswer((_) => nativeStart.future);
        final states = <bool>[];
        final subscription = stealthSecurityAction.isRunning.listen(states.add);
        addTearDown(subscription.cancel);

        final starting = stealthSecurityAction.start();
        await untilCalled(() => audioServices.start());
        nativeEvents.add(AudioActivity('00:00:00', 0, status: terminal));
        await Future<void>.delayed(Duration.zero);
        nativeStart.complete();
        await starting;
        await Future<void>.delayed(Duration.zero);

        expect(states.last, isFalse);
      });
    }

    test('start without a native recording event never reports a live mic',
        () async {
      _configureMock();
      final states = <bool>[];
      final subscription = stealthSecurityAction.isRunning.listen(states.add);
      addTearDown(subscription.cancel);
      when(() => audioServices.stop()).thenAnswer((_) async {});

      await stealthSecurityAction.start();
      await Future<void>.delayed(Duration.zero);
      expect(states, isEmpty);
      await stealthSecurityAction.stop();
      verify(() => audioServices.stop()).called(1);
    });

    test('automatic native stop is confirmed before another start', () async {
      _configureMock();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      final confirmation = Completer<void>();
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      when(() => audioServices.stop()).thenAnswer((_) => confirmation.future);
      await stealthSecurityAction.start();

      nativeEvents.add(AudioActivity('00:10:00', 0, status: 'stopped'));
      await Future<void>.delayed(Duration.zero);
      final restarting = stealthSecurityAction.start();
      await untilCalled(() => audioServices.stop())
          .timeout(const Duration(milliseconds: 200));
      verify(() => audioServices.start()).called(1);
      confirmation.complete();
      await restarting;

      verify(() => audioServices.start()).called(1);
    });

    test('pending starts share an alert and pending stops share a native stop',
        () async {
      _configureMock();
      final nativeEvents = StreamController<AudioActivity>.broadcast();
      addTearDown(nativeEvents.close);
      when(() => audioServices.onProgress)
          .thenAnswer((_) => nativeEvents.stream);
      when(() => audioServices.start()).thenAnswer((_) async {
        nativeEvents.add(AudioActivity('00:00:00', 0, status: 'recording'));
      });
      final alert = Completer<void>();
      final nativeStop = Completer<void>();
      final states = <bool>[];
      final subscription = stealthSecurityAction.isRunning.listen(states.add);
      addTearDown(subscription.cancel);
      when(() => guardianRepository.alert(any())).thenAnswer((_) async {
        await alert.future;
        return right(AlertModel(title: 'title', message: 'message'));
      });
      when(() => audioServices.stop()).thenAnswer((_) => nativeStop.future);

      final firstStart = stealthSecurityAction.start();
      await untilCalled(() => guardianRepository.alert(any()));
      final secondStart = stealthSecurityAction.start();
      verify(() => guardianRepository.alert(any())).called(1);
      alert.complete();
      await Future.wait([firstStart, secondStart]);
      await Future<void>.delayed(Duration.zero);
      expect(states.last, isTrue);

      final firstStop = stealthSecurityAction.stop();
      await untilCalled(() => audioServices.stop());
      final secondStop = stealthSecurityAction.stop();
      expect(states.last, isTrue);
      nativeStop.complete();
      await Future.wait([firstStop, secondStop]);
      await Future<void>.delayed(Duration.zero);
      expect(states.last, isFalse);
      verify(() => audioServices.stop()).called(1);
    });

    test('dispose waits for a pending start before releasing the service',
        () async {
      _configureMock();
      final pendingStart = Completer<void>();
      when(() => audioServices.start()).thenAnswer((_) => pendingStart.future);
      when(() => audioServices.stop()).thenAnswer((_) async {});
      when(() => audioServices.dispose()).thenAnswer((_) async {});

      final starting = stealthSecurityAction.start();
      await untilCalled(() => audioServices.start());
      final disposing = stealthSecurityAction.dispose();
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => audioServices.dispose());
      pendingStart.complete();
      await starting;
      await disposing;

      verify(() => audioServices.stop()).called(1);
      verify(() => audioServices.dispose()).called(1);
    });

    test('dispose during guardian alert never opens the microphone later',
        () async {
      _configureMock();
      final alert = Completer<void>();
      when(() => guardianRepository.alert(any())).thenAnswer((_) async {
        await alert.future;
        return right(AlertModel(title: 'title', message: 'message'));
      });
      when(() => audioServices.dispose()).thenAnswer((_) async {});

      final starting = stealthSecurityAction.start();
      await untilCalled(() => guardianRepository.alert(any()));
      final disposing = stealthSecurityAction.dispose();
      alert.complete();
      await starting;
      await disposing;

      verifyNever(() => audioServices.start());
      verifyNever(() => audioServices.stop());
      verify(() => audioServices.dispose()).called(1);
    });
  });
}
