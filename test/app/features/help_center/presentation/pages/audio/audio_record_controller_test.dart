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
    when(() => service.dispose()).thenAnswer((_) async {});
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

  test('confirmed stop closes with success while cleanup remains pending',
      () async {
    final cleaning = Completer<void>();
    when(() => service.stop()).thenAnswer((_) async {});
    when(() => service.dispose()).thenAnswer((_) => cleaning.future);

    final stopping = controller.stopAudioRecord();
    try {
      await expectLater(
          stopping.timeout(const Duration(milliseconds: 200)), completes);
      verify(() => navigator.pop(true)).called(1);
    } finally {
      cleaning.complete();
      await stopping;
    }
  });
}
