import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_page.dart';

class _Controller extends Mock implements AudioRecordController {}

void main() {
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
      expect(find.textContaining('Não foi possível salvar a gravação'),
          findsOneWidget);
      verify(() => controller.stopAudioRecord()).called(1);
    });
  }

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
