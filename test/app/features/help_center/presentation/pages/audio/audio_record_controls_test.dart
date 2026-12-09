import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controls.dart';

void main() {
  testWidgets('shows recovery uncertainty without recording identifiers',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AudioRecordControls(
      activity: AudioActivity('00:00:00', 0,
          status: 'needs_user_action',
          recoveryWarnings: const ['finalization_uncertain']),
    ))));
    expect(
        find.text(
            'Há áudio preservado que precisa de verificação. O envio dos trechos incertos está bloqueado.'),
        findsOneWidget);
    expect(find.text('finalization_uncertain'), findsNothing);
  });

  testWidgets('native gaps remain in the model but not on the screen',
      (tester) async {
    final activity =
        AudioActivity('00:05:50', 0, status: 'interrupted', gaps: const [
      AudioGap(
          start: '2026-01-01T10:00:00Z',
          end: '2026-01-01T10:00:03Z',
          bounds: 'estimated'),
      AudioGap(start: '2026-01-01T10:00:05Z', bounds: 'estimated'),
    ]);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: AudioRecordControls(activity: activity))));
    expect(activity.gapCount, 2);
    expect(activity.gaps.first.end, '2026-01-01T10:00:03Z');
    expect(find.text('Pausar gravação'), findsNothing);
    expect(find.text('Retomar gravação'), findsNothing);
    expect(find.textContaining('Trechos sem áudio'), findsNothing);
    expect(find.textContaining('Horários declarados'), findsNothing);
    expect(find.textContaining('Lacuna'), findsNothing);
  });
}
