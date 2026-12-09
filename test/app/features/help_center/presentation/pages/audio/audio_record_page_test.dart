import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_page.dart';

class _Controller extends Mock implements AudioRecordController {}

class _Navigator extends Mock implements IModularNavigator {}

void main() {
  testWidgets('repeated stop taps wait for completion and failure allows retry',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    final controller = _Controller();
    final stopped = Completer<void>();
    var attempts = 0;
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.supportsPause).thenReturn(false);
    when(() => controller.stopAudioRecord()).thenAnswer((_) {
      if (attempts++ == 0) return stopped.future;
      return Future.value();
    });
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    updates.add(AudioActivity('00:05:50', 0));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => controller.stopAudioRecord()).called(1);
    stopped.completeError(StateError('disk unavailable'));
    await tester.pump();
    expect(find.text('Não foi possível salvar o áudio. Tente novamente.'),
        findsOneWidget);
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsNothing);

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => controller.stopAudioRecord()).called(1);
    await updates.close();
  });

  testWidgets('failed start can exit without announcing saved audio',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('microphone unavailable'));
    when(() => controller.supportsPause).thenReturn(false);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();

    expect(find.text('Não foi possível iniciar a gravação.'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    verifyNever(() => controller.stopAudioRecord());
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsNothing);
    await updates.close();
  });
}
