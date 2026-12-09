import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/sound_record_widget.dart';

void main() {
  testWidgets('enlarged duration stays scaled outside the fixed stop circle',
      (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SoundRecordWidget(
              audioActivity: AudioActivity('00:05:50', 0, status: 'recording')),
        ),
      ),
    ));
    final duration = find.text('00:05:50');
    final circle = find.byType(Ink);

    expect(tester.takeException(), isNull);
    expect(find.ancestor(of: duration, matching: find.byType(FittedBox)),
        findsNothing);
    expect(tester.getTopLeft(duration).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(circle).dy));
  });

  testWidgets('paused instruction has readable contrast on the page',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SoundRecordWidget(
            audioActivity: AudioActivity('00:12', 0, status: 'paused')),
      ),
    ));
    final context = tester.element(find.byType(SoundRecordWidget));
    final scheme = Theme.of(context).colorScheme;
    final color = tester
        .widget<Text>(find
            .text('Gravação interrompida. Pare e inicie uma nova gravação.'))
        .style!
        .color!;
    final lighter = [
      color.computeLuminance(),
      scheme.surface.computeLuminance()
    ].reduce((a, b) => a > b ? a : b);
    final darker = [color.computeLuminance(), scheme.surface.computeLuminance()]
        .reduce((a, b) => a < b ? a : b);
    expect((lighter + 0.05) / (darker + 0.05), greaterThanOrEqualTo(4.5));
  });

  testWidgets('paused instruction fits at 200 percent text scale',
      (tester) async {
    tester.view.physicalSize = const Size(320, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2)),
      child: SingleChildScrollView(
        child: SoundRecordWidget(
          audioActivity: AudioActivity('00:12', 0, status: 'paused'),
          onPressed: () {},
        ),
      ),
    ))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Gravação interrompida. Pare e inicie uma nova gravação.'),
        findsOneWidget);
  });

  testWidgets('paused instruction does not activate the stop control',
      (tester) async {
    var stops = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SoundRecordWidget(
                audioActivity: AudioActivity('00:12', 0, status: 'paused'),
                onPressed: () => stops++))));
    await tester.tap(
        find.text('Gravação interrompida. Pare e inicie uma nova gravação.'));
    expect(stops, 0);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    expect(stops, 1);
  });

  testWidgets('resumed recording keeps gap metadata out of the user screen',
      (tester) async {
    final activity =
        AudioActivity('00:05:50', 0, status: 'recording', gapCount: 1);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SoundRecordWidget(audioActivity: activity),
      ),
    ));
    expect(find.text('Gravando'), findsOneWidget);
    expect(find.text('1 lacuna na gravação'), findsNothing);
    expect(activity.gapCount, 1);
  });

  testWidgets(
      'recovered recording asks for user action instead of showing live capture',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SoundRecordWidget(
          audioActivity:
              AudioActivity('00:05:50', 0, status: 'needs_user_action'),
        ),
      ),
    ));
    expect(find.text('Gravação interrompida. Inicie uma nova gravação.'),
        findsOneWidget);
    expect(find.text('Gravando'), findsNothing);
    expect(find.text('00:05:50'), findsOneWidget);
    await tester.pumpAndSettle();
  });
}
