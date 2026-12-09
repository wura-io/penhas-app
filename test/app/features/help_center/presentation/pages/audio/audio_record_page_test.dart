import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_page.dart';

class _Controller extends Mock implements AudioRecordController {}

class _Navigator extends Mock implements IModularNavigator {}

void main() {
  testWidgets('automatic stop awaits explicit persistence confirmation',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final confirmation = Completer<void>();
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord())
        .thenAnswer((_) => confirmation.future);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    updates.add(AudioActivity('00:15:00', 0, status: 'stopped'));
    await tester.pump();
    verify(() => controller.stopAudioRecord()).called(1);
    expect(find.text('Salvo neste aparelho'), findsNothing);
    expect(find.text('Confirmando salvamento'), findsOneWidget);

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verifyNever(() => controller.stopAudioRecord());
    expect(find.text('Salvo neste aparelho'), findsNothing);
    expect(find.text('Confirmando salvamento'), findsOneWidget);
    confirmation.completeError(StateError('signed transition missing'));
    await tester.pump();
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
  });

  for (final succeeds in [true, false]) {
    testWidgets(
        'stop during pending start ${succeeds ? 'waits to save' : 'exits without confirmation'}',
        (tester) async {
      final controller = _Controller();
      final navigator = _Navigator();
      Modular.navigatorDelegate = navigator;
      final starting = Completer<void>();
      when(() => controller.audioActivity)
          .thenAnswer((_) => const Stream<AudioActivity>.empty());
      when(() => controller.startAudioRecord())
          .thenAnswer((_) => starting.future);
      when(() => controller.stopAudioRecord())
          .thenAnswer((_) => starting.future);
      when(() => controller.closeWithoutSaving())
          .thenAnswer((_) async => navigator.pop(false));
      await tester.pumpWidget(
          MaterialApp(home: AudioRecordPage(controller: controller)));
      await tester.pump();

      await tester.tap(find.bySemanticsIdentifier('audio-stop'));
      await tester.pump();
      verify(() => controller.stopAudioRecord()).called(1);
      if (succeeds) {
        starting.complete();
        await tester.pump();
        verifyNever(() => controller.stopAudioRecord());
        verifyNever(() => navigator.pop(false));
      } else {
        starting.completeError(StateError('permission denied'));
        await tester.pump();
        verifyNever(() => controller.stopAudioRecord());
        verify(() => navigator.pop(false)).called(1);
      }
    });
  }

  testWidgets('failed start before stop reply cannot claim a saved capture',
      (tester) async {
    final starting = Completer<void>();
    final stopping = Completer<void>();
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenAnswer((_) => starting.future);
    when(() => controller.stopAudioRecord()).thenAnswer((_) => stopping.future);
    when(() => controller.closeWithoutSaving())
        .thenAnswer((_) async => navigator.pop(false));
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => controller.stopAudioRecord()).called(1);
    starting.completeError(StateError('no first sample'));
    await tester.pump();
    verifyNever(() => navigator.pop(false));

    stopping.completeError(StateError('no saved samples'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    expect(find.text('Salvo neste aparelho'), findsNothing);
  });

  testWidgets('failed confirmation hides saved label and keeps recovery alert',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final confirmation = Completer<void>();
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord())
        .thenAnswer((_) => confirmation.future);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    updates.add(AudioActivity('00:05:50', 0,
        status: 'paused', recoveryWarnings: const ['incomplete']));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    updates.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    expect(find.text('Salvo neste aparelho'), findsNothing);
    confirmation.completeError(StateError('confirmation unavailable'));
    await tester.pump();

    expect(find.text('Salvo neste aparelho'), findsNothing);
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
    updates.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    expect(find.text('Salvo neste aparelho'), findsNothing);
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
    updates.addError(StateError('native event failed'));
    await tester.pump();
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
    expect(
        find.bySemanticsIdentifier('audio-recovery-warning'), findsOneWidget);
    expect(find.textContaining('Não foi possível confirmar o salvamento'),
        findsOneWidget);
  });

  for (final status in ['paused', 'resuming']) {
    testWidgets('$status stop failure stays on the page with guidance',
        (tester) async {
      final updates = StreamController<AudioActivity>.broadcast();
      addTearDown(updates.close);
      final controller = _Controller();
      when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
      when(() => controller.startAudioRecord()).thenAnswer((_) async {});
      when(() => controller.stopAudioRecord()).thenThrow(
          PlatformException(code: 'finalization', message: 'Disk unavailable'));
      await tester.pumpWidget(
          MaterialApp(home: AudioRecordPage(controller: controller)));
      updates.add(AudioActivity('00:05:50', 0, status: status));
      await tester.pump();

      await tester.tap(find.bySemanticsIdentifier('audio-stop'));
      await tester.pump();
      expect(find.byType(AudioRecordPage), findsOneWidget);
      expect(find.textContaining('Não foi possível confirmar o salvamento'),
          findsOneWidget);
      verify(() => controller.stopAudioRecord()).called(1);
    });
  }

  testWidgets('start without a native session can close without saving',
      (tester) async {
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('permission denied'));
    when(() => controller.stopAudioRecord())
        .thenThrow(StateError('no session'));
    when(() => controller.closeWithoutSaving())
        .thenAnswer((_) async => navigator.pop(false));
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    verifyNever(() => controller.stopAudioRecord());
  });

  testWidgets('failed start keeps the route when microphone cleanup fails',
      (tester) async {
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    var closes = 0;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('native start uncertain'));
    when(() => controller.closeWithoutSaving()).thenAnswer((_) async {
      if (++closes == 1) throw StateError('microphone still active');
      navigator.pop(false);
    });
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verifyNever(() => navigator.pop(false));
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
    await tester.tap(find.text('Fechar sem confirmar salvamento'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    expect(closes, 2);
  });

  testWidgets('failed stop retains recovery warning and offers a safe exit',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord())
        .thenThrow(PlatformException(code: 'finalization'));
    when(() => controller.closeWithoutSaving())
        .thenAnswer((_) async => navigator.pop(false));
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    updates.add(AudioActivity('00:05:50', 0,
        status: 'paused', recoveryWarnings: const ['incomplete']));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    expect(
        find.bySemanticsIdentifier('audio-recovery-warning'), findsOneWidget);
    expect(find.text('Fechar sem confirmar salvamento'), findsOneWidget);
    verify(() => controller.stopAudioRecord()).called(1);
    updates.add(AudioActivity('00:05:50', 0, status: 'failed'));
    await tester.pump();
    expect(
        find.bySemanticsIdentifier('audio-recovery-warning'), findsOneWidget);
    expect(find.text('Salvamento não confirmado'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verifyNever(() => navigator.pop(false));
    verifyNever(() => controller.stopAudioRecord());
    await tester.tap(find.text('Fechar sem confirmar salvamento'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
  });

  testWidgets('paused guidance fits the full page at 200 percent text scale',
      (tester) async {
    tester.view.physicalSize = const Size(320, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2)),
      child: AudioRecordPage(controller: controller),
    )));
    expect(tester.takeException(), isNull, reason: 'initial layout');
    updates.add(AudioActivity('00:05:50', 0, status: 'paused'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Gravação interrompida. Pare e inicie uma nova gravação.'),
        findsOneWidget);
  });

  testWidgets('recording and interruptions expose only stop, not gap details',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord()).thenAnswer((_) async {});
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    final activity = AudioActivity('00:05:50', 0,
        status: 'recording',
        gaps: const [
          AudioGap(start: '2026-01-01T10:00:00Z', bounds: 'estimated')
        ]);
    updates.add(activity);
    await tester.pump();

    expect(find.bySemanticsIdentifier('audio-stop'), findsOneWidget);
    expect(find.text('Pausar gravação'), findsNothing);
    expect(find.text('Retomar gravação'), findsNothing);
    expect(find.textContaining('Trechos sem áudio'), findsNothing);
    expect(find.textContaining('Horários declarados'), findsNothing);
    expect(find.textContaining('Lacuna'), findsNothing);
    expect(activity.gaps.single.start, '2026-01-01T10:00:00Z');

    updates.add(AudioActivity('00:05:50', 0,
        status: 'interrupted', gaps: activity.gaps));
    await tester.pump();
    expect(find.textContaining('Lacuna'), findsNothing);
    expect(find.bySemanticsIdentifier('audio-stop'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    verify(() => controller.stopAudioRecord()).called(1);
    await updates.close();
  });
}
