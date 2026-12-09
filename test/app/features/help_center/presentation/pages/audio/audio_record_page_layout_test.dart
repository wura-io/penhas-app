import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_record_services.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_controller.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_record_page.dart';

class _Controller extends Mock implements AudioRecordController {}

class _AudioServices extends Mock implements IAudioRecordServices {}

class _AudioRouteModule extends Module {
  _AudioRouteModule(this.controller);
  final AudioRecordController controller;

  @override
  List<ModularRoute> get routes => [
        ChildRoute('/', child: (_, __) => const Scaffold(body: Text('Início'))),
        ChildRoute('/record',
            child: (_, __) => AudioRecordPage(controller: controller)),
      ];
}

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
    expect(stop.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(stop).dx, greaterThanOrEqualTo(0));
    expect(tester.getBottomRight(stop).dx, lessThanOrEqualTo(320));
    expect(tester.getTopLeft(stop).dy, greaterThanOrEqualTo(0));
    expect(tester.getBottomRight(stop).dy, lessThanOrEqualTo(720));
    expect(find.text('Gravação interrompida'), findsOneWidget);
    expect(find.text('2 lacunas na gravação'), findsOneWidget);
    final circle = tester.getRect(find.byType(Ink));
    expect(circle.width, circle.height);
    expect(tester.getSemantics(stop).rect.size, circle.size);
    expect(tester.getSemantics(find.bySemanticsIdentifier('audio-duration')),
        matchesSemantics(identifier: 'audio-duration', label: '00:05:50'));
    expect(tester.getRect(find.text('00:05:50')).top,
        greaterThanOrEqualTo(circle.bottom));
    expect(tester.getRect(find.text('Gravação interrompida')).top,
        greaterThanOrEqualTo(circle.bottom));
    await tester.ensureVisible(find.text('Gravação interrompida'));
    expect(find.text('Gravação interrompida').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Gravação interrompida'));
    verifyNever(() => controller.stopAudioRecord());
    await tester.ensureVisible(stop);
    await tester.pump();
    expect(stop.hitTestable(), findsOneWidget);
    await tester.tap(stop.hitTestable());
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
    events.add(AudioActivity('00:05:50', 0, status: 'recording'));
    await tester.pump();
    await tester.pump();
    expect(find.bySemanticsIdentifier('audio-state-recording'), findsOneWidget);
    expect(find.byIcon(Icons.stop), findsOneWidget);
    events.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    await tester.pump();
    expect(find.bySemanticsIdentifier('audio-state-stopped'), findsOneWidget);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-stop')),
        matchesSemantics(
            identifier: 'audio-stop',
            label: 'Fechar gravação',
            isButton: true,
            hasTapAction: true));
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    verify(() => controller.stopAudioRecord()).called(1);
  });

  testWidgets('stopped control closes the actual recording route',
      (tester) async {
    final events = StreamController<AudioActivity>.broadcast();
    addTearDown(events.close);
    final services = _AudioServices();
    when(() => services.onProgress).thenAnswer((_) => events.stream);
    when(() => services.start()).thenAnswer((_) async {});
    when(() => services.stop()).thenAnswer((_) async {});
    when(() => services.dispose()).thenAnswer((_) async {});
    final controller = AudioRecordController(audioServices: services);
    Modular.init(_AudioRouteModule(controller));
    addTearDown(Modular.destroy);
    await tester.pumpWidget(MaterialApp.router(
      routeInformationParser: Modular.routeInformationParser,
      routerDelegate: Modular.routerDelegate,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Início'), findsOneWidget);
    unawaited(Modular.to.pushNamed('/record'));
    await tester.pumpAndSettle();
    events.add(AudioActivity('00:05:50', 0, status: 'recording'));
    await tester.pump();
    events.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    await tester.pump();
    expect(find.bySemanticsIdentifier('audio-state-stopped'), findsOneWidget);

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pumpAndSettle();
    expect(find.text('Início'), findsOneWidget);
    expect(find.byType(AudioRecordPage), findsNothing);
    verify(() => services.stop()).called(1);
    verify(() => services.dispose()).called(1);
  });
}
