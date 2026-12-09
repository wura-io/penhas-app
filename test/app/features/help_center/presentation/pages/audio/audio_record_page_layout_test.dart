import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_page.dart';

class _Controller extends Mock implements AudioRecordController {}

void main() {
  testWidgets('stop remains visible and tappable at 320dp and 200% text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final events = StreamController<AudioActivity>.broadcast();
    addTearDown(events.close);
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => events.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord()).thenAnswer((_) async {});
    when(() => controller.supportsPause).thenReturn(false);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: AudioRecordPage(controller: controller),
    ));
    await tester.pump();
    events
        .add(AudioActivity('00:05:50', 0, status: 'interrupted', gapCount: 2));
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    final stop = find.bySemanticsIdentifier('audio-stop');
    expect(stop, findsOneWidget);
    expect(tester.getTopLeft(stop).dx, greaterThanOrEqualTo(0));
    expect(tester.getBottomRight(stop).dx, lessThanOrEqualTo(320));
    expect(find.text('Gravação interrompida'), findsOneWidget);
    expect(find.text('2 lacunas na gravação'), findsOneWidget);
    final circle = tester.getRect(find.byType(Ink));
    expect(circle.width, circle.height);
    expect(tester.getSemantics(stop).rect.size, circle.size);
    expect(tester.getRect(find.text('00:05:50')).top,
        greaterThanOrEqualTo(circle.bottom));
    expect(tester.getRect(find.text('Gravação interrompida')).top,
        greaterThanOrEqualTo(circle.bottom));
    await tester.ensureVisible(find.text('Gravação interrompida'));
    await tester.tap(find.text('Gravação interrompida'));
    verifyNever(() => controller.stopAudioRecord());
    await tester.ensureVisible(find.byType(InkWell));
    await tester.pump();
    await tester.tap(find.byType(InkWell));
    verify(() => controller.stopAudioRecord()).called(1);
  });

  testWidgets('stopped control invokes the close action', (tester) async {
    final events = StreamController<AudioActivity>.broadcast();
    addTearDown(events.close);
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => events.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord()).thenAnswer((_) async {});
    when(() => controller.supportsPause).thenReturn(false);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();
    events.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    verify(() => controller.stopAudioRecord()).called(1);
  });
}
