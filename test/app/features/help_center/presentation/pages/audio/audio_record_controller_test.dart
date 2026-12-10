import 'dart:async';

import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';

class _Service extends Mock implements IAudioRecordServices {}

class _Navigator extends Mock implements IModularNavigator {}

void main() {
  late _Service service;
  late _Navigator navigator;
  late AudioRecordController controller;

  setUp(() {
    service = _Service();
    navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => service.start()).thenAnswer((_) async {});
    when(() => service.stop()).thenAnswer((_) async {});
    when(() => service.dispose()).thenAnswer((_) async {});
    when(() => navigator.pushReplacementNamed('/mainboard/helpcenter/audios',
        arguments: true)).thenAnswer((_) async => null);
    controller = AudioRecordController(audioServices: service);
  });

  test('start failure closes without calling native stop or claiming a save',
      () async {
    when(() => service.start()).thenThrow(StateError('permission denied'));
    await expectLater(controller.startAudioRecord(), throwsStateError);

    await controller.closeWithoutSaving();
    verify(() => service.dispose()).called(1);
    verifyNever(() => service.stop());
    verify(() => navigator.pop(false)).called(1);
    verifyNever(() => navigator.pop(true));
  });

  test('failed finalization closes without repeating native stop', () async {
    when(() => service.start()).thenAnswer((_) async {});
    when(() => service.stop()).thenThrow(StateError('finalization failed'));
    await controller.startAudioRecord();
    await expectLater(controller.stopAudioRecord(), throwsStateError);

    await controller.closeWithoutSaving();
    verify(() => service.stop()).called(1);
    verify(() => service.dispose()).called(1);
    verify(() => navigator.pop(false)).called(1);
    verifyNever(() => navigator.pop(true));
  });

  test('an active microphone prevents closing without confirmation', () async {
    when(() => service.dispose())
        .thenThrow(StateError('microphone still active'));

    await expectLater(controller.closeWithoutSaving(), throwsStateError);
    verifyNever(() => navigator.pop(false));
  });

  test('only navigates to recordings after native stop completes', () async {
    final stopped = Completer<void>();
    when(() => service.stop()).thenAnswer((_) => stopped.future);
    await controller.startAudioRecord();

    final pending = controller.stopAudioRecord();
    await Future<void>.delayed(Duration.zero);
    verifyNever(() => navigator
        .pushReplacementNamed('/mainboard/helpcenter/audios', arguments: true));
    stopped.complete();
    await pending;

    verify(() => service.stop()).called(1);
    verify(() => service.dispose()).called(1);
    verify(() => navigator.pushReplacementNamed('/mainboard/helpcenter/audios',
        arguments: true)).called(1);
  });

  test('stop failure does not navigate or claim saved audio', () async {
    when(() => service.stop()).thenThrow(StateError('storage failed'));
    await controller.startAudioRecord();
    await expectLater(controller.stopAudioRecord(), throwsStateError);
    verifyNever(() => navigator
        .pushReplacementNamed('/mainboard/helpcenter/audios', arguments: true));
  });

  test('stop reaches native while start is awaiting the first sample',
      () async {
    final starting = Completer<void>();
    final stopping = Completer<void>();
    when(() => service.start()).thenAnswer((_) => starting.future);
    when(() => service.stop()).thenAnswer((_) => stopping.future);
    final start = controller.startAudioRecord();
    final stop = controller.stopAudioRecord();
    try {
      await expectLater(
          untilCalled(() => service.stop())
              .timeout(const Duration(milliseconds: 200)),
          completes);
      stopping.complete();
      await expectLater(
          stop.timeout(const Duration(milliseconds: 200)), completes);
      expect(starting.isCompleted, isFalse);
      await expectLater(controller.stopAudioRecord(), throwsStateError);
      verify(() => service.stop()).called(1);
      verify(() => navigator.pushReplacementNamed(
          '/mainboard/helpcenter/audios',
          arguments: true)).called(1);
    } finally {
      if (!stopping.isCompleted) stopping.complete();
      starting.complete();
      await start;
      await stop;
    }
    await expectLater(controller.stopAudioRecord(), throwsStateError);
    verifyNever(() => service.stop());
    verifyNever(() => navigator
        .pushReplacementNamed('/mainboard/helpcenter/audios', arguments: true));
  });

  test('dispose failure after persisted stop never retries recording stop',
      () async {
    when(() => service.dispose()).thenThrow(StateError('listener failed'));
    await controller.startAudioRecord();
    await controller.stopAudioRecord();

    verify(() => service.stop()).called(1);
    verify(() => service.dispose()).called(1);
    verify(() => navigator.pushReplacementNamed('/mainboard/helpcenter/audios',
        arguments: true)).called(1);
  });

  test('confirmed stop navigates while listener disposal remains pending',
      () async {
    final cleaning = Completer<void>();
    when(() => service.dispose()).thenAnswer((_) => cleaning.future);
    await controller.startAudioRecord();

    final saved = controller.stopAudioRecord();
    try {
      await expectLater(
          saved.timeout(const Duration(milliseconds: 200)), completes);
      verify(() => navigator.pushReplacementNamed(
          '/mainboard/helpcenter/audios',
          arguments: true)).called(1);
    } finally {
      cleaning.complete();
      await saved;
    }
  });

  test('failed start cannot be confirmed as saved', () async {
    when(() => service.start()).thenThrow(StateError('permission denied'));
    await expectLater(controller.startAudioRecord(), throwsStateError);
    await expectLater(controller.stopAudioRecord(), throwsStateError);
    verifyNever(() => service.stop());
    verifyNever(() => navigator
        .pushReplacementNamed('/mainboard/helpcenter/audios', arguments: true));
  });
}
