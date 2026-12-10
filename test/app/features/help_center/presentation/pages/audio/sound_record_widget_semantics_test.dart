import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controls.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/sound_record_widget.dart';
import 'package:penhas/app/shared/design_system/colors.dart';
import 'package:penhas/app/shared/utils/date_time_format.dart';

/// The Maestro flows in `e2e/maestro/` select these identifiers, so each one
/// must reach the platform semantics tree as its own node. A merged subtree
/// exposes only the parent label and the flows fail on Android.
void main() {
  Future<void> show(WidgetTester tester, String status) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SoundRecordWidget(
              audioActivity: AudioActivity('00:05:50', 0, status: status),
              onPressed: () {},
            ),
          ),
        ),
      );

  testWidgets('exposes duration and state as their own semantics nodes',
      (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, 'recording');

    expect(tester.getSemantics(find.bySemanticsIdentifier('audio-duration')),
        matchesSemantics(identifier: 'audio-duration', label: '00:05:50'));
    expect(
        tester
            .getSemantics(find.bySemanticsIdentifier('audio-state-recording')),
        matchesSemantics(
            identifier: 'audio-state-recording',
            label: 'Gravando',
            isLiveRegion: true));

    handle.dispose();
  });

  testWidgets('keeps the stop control reachable by identifier and label',
      (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, 'recording');

    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-stop')),
        matchesSemantics(
            identifier: 'audio-stop',
            label: 'Parar gravação',
            isButton: true,
            hasTapAction: true));

    handle.dispose();
  });

  testWidgets('active states show stop and stopped state shows close',
      (tester) async {
    var stops = 0;
    final handle = tester.ensureSemantics();
    for (final status in ['recording', 'paused', 'interrupted', 'resuming']) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SoundRecordWidget(
            audioActivity: AudioActivity('00:05:50', 0, status: status),
            onPressed: () => stops++,
          ),
        ),
      ));
      expect(find.byIcon(Icons.stop), findsOneWidget);
      expect(find.byIcon(Icons.mic), findsNothing);
      expect(find.text('Parar gravação'), findsOneWidget);
      expect(
          tester.getSemantics(find.bySemanticsIdentifier('audio-stop')),
          matchesSemantics(
              identifier: 'audio-stop',
              label: 'Parar gravação',
              isButton: true,
              hasTapAction: true));
      await tester.tap(find.text('Parar gravação'));
    }
    expect(stops, 4);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SoundRecordWidget(
          audioActivity: AudioActivity('00:05:50', 0, status: 'stopped'),
          onPressed: () => stops++,
        ),
      ),
    ));
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(find.text('Parar gravação'), findsNothing);
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-stop')),
        matchesSemantics(
            identifier: 'audio-stop',
            label: 'Fechar gravação',
            isButton: true,
            hasTapAction: true));
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    expect(stops, 5);
    handle.dispose();
  });

  testWidgets('stop control is readable and status fits at 200% text size',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SoundRecordWidget(
            audioActivity: AudioActivity('00:05:50', 0,
                status: 'interrupted', gapCount: 2),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('Gravação interrompida'), findsOneWidget);
    expect(find.text('2 lacunas na gravação'), findsOneWidget);
    final ink = tester.widget<Ink>(find.byType(Ink));
    expect((ink.decoration! as BoxDecoration).color,
        DesignSystemColors.bluishPurple);
  });

  testWidgets('recording pulse leaves room before the pause control',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          SoundRecordWidget(
            audioActivity: AudioActivity('00:05:50', 0, status: 'recording'),
            onPressed: () {},
          ),
          OutlinedButton(
              onPressed: () {}, child: const Text('Pausar gravação')),
        ]),
      ),
    ));
    final circle = tester.getRect(find.byType(Ink));
    final pause = tester.getRect(find.byType(OutlinedButton));
    expect(pause.top - circle.bottom, greaterThanOrEqualTo(60));
  });

  testWidgets('stop fits in a 72dp control at 200% text size', (tester) async {
    var stops = 0;
    tester.view.physicalSize = const Size(72, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SoundRecordWidget(
              audioActivity:
                  AudioActivity('00:05:50', 0, status: 'interrupted'),
              onPressed: () => stops++,
            ),
          ),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    final circle = tester.getRect(find.byType(Ink));
    expect(circle.size, const Size(72, 72));
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-stop')).rect.size,
        circle.size);
    expect(find.bySemanticsIdentifier('audio-duration'), findsOneWidget);
    final label = find.text('Parar gravação').hitTestable();
    expect(label, findsOneWidget);
    await tester.tap(label);
    expect(stops, 1);
  });

  testWidgets('119dp and 120dp labels fit and remain tappable at 200% text',
      (tester) async {
    var stops = 0;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    for (final width in [119.0, 120.0]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SoundRecordWidget(
                audioActivity:
                    AudioActivity('00:05:50', 0, status: 'interrupted'),
                onPressed: () => stops++,
              ),
            ),
          ]),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byType(Ink)).size, Size(width, width));
      final label = find.text('Parar gravação');
      expect(label.hitTestable(), findsOneWidget);
      await tester.tap(label.hitTestable());
      expect(stops, width == 119 ? 1 : 2);
      expect(
          tester
              .getSemantics(find.bySemanticsIdentifier('audio-stop'))
              .rect
              .size,
          Size(width, width));
    }
  });

  testWidgets('112dp label stays outside the circle and is not a Tab stop',
      (tester) async {
    var stops = 0;
    tester.view.physicalSize = const Size(112, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          SoundRecordWidget(
            audioActivity: AudioActivity('00:05:50', 0, status: 'interrupted'),
            onPressed: () => stops++,
          ),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull);
    final circle = tester.getRect(find.byType(Ink));
    final label = find.text('Parar gravação');
    expect(tester.getRect(label).top, greaterThanOrEqualTo(circle.bottom));
    final labelButton = tester.widget<InkWell>(
        find.ancestor(of: label, matching: find.byType(InkWell)));
    expect(labelButton.canRequestFocus, isFalse);
    await tester.tap(label.hitTestable());
    expect(stops, 1);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    expect(stops, 2);
  });

  testWidgets('recording pulse grows and still clears the pause button',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          SoundRecordWidget(
            audioActivity: AudioActivity('00:00:02', 0, status: 'recording'),
            onPressed: () {},
          ),
          OutlinedButton(
              onPressed: () {}, child: const Text('Pausar gravação')),
        ]),
      ),
    ));
    final initial =
        (tester.widget<Ink>(find.byType(Ink)).decoration! as BoxDecoration)
            .boxShadow!
            .last
            .spreadRadius;
    await tester.pump(const Duration(seconds: 1));
    final animated =
        (tester.widget<Ink>(find.byType(Ink)).decoration! as BoxDecoration)
            .boxShadow!
            .last
            .spreadRadius;
    expect(animated, greaterThan(initial));
    final circle = tester.getRect(find.byType(Ink));
    final pause = tester.getRect(find.byType(OutlinedButton));
    expect(pause.top - circle.bottom, greaterThanOrEqualTo(animated));
  });

  testWidgets('renames the state node when the native state changes',
      (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, 'paused');

    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-state-paused')),
        matchesSemantics(
            identifier: 'audio-state-paused',
            label: 'Gravação pausada',
            isLiveRegion: true));
    expect(find.bySemanticsIdentifier('audio-state-recording'), findsNothing);

    handle.dispose();
  });

  testWidgets('exposes pause and gap controls as their own nodes',
      (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AudioRecordControls(
          activity:
              AudioActivity('00:05:50', 0, status: 'recording', gaps: const [
            AudioGap(
                start: '2026-01-01T10:00:00Z',
                end: '2026-01-01T10:00:03Z',
                bounds: 'estimated'),
          ]),
          onPause: () {},
          onResume: () {},
        ),
      ),
    ));

    // One tappable node carries the identifier and the label, so the flows
    // tap the control itself and not a neighbouring text block.
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-pause')),
        matchesSemantics(
            identifier: 'audio-pause',
            label: 'Pausar gravação',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true));
    expect(find.text('Pausar gravação'), findsOneWidget);
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-gap-1')),
        matchesSemantics(
            identifier: 'audio-gap-1',
            // One node holds the whole gap block, with the instants in the
            // device time zone.
            label: 'Lacuna 1 — limites estimados\n'
                'Início declarado: ${formatDeclaredInstant('2026-01-01T10:00:00Z')}\n'
                'Fim declarado: ${formatDeclaredInstant('2026-01-01T10:00:03Z')}'));

    handle.dispose();
  });
}
