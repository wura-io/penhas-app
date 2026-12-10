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

  testWidgets('terminal event cannot claim a save after confirmation fails',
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
    updates.add(AudioActivity('00:05:50', 0, status: 'recording'));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    updates.add(AudioActivity('00:05:50', 0, status: 'stopped'));
    await tester.pump();
    expect(find.text('Salvo neste aparelho'), findsNothing);
    expect(find.text('Confirmando salvamento'), findsOneWidget);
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
    expect(find.text('Sair sem confirmar salvamento'), findsOneWidget);
  });

  testWidgets('repeated stop taps wait for completion; failure blocks retry',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    final controller = _Controller();
    final stopped = Completer<void>();
    var attempts = 0;
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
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
    expect(
        find.text('Não foi possível confirmar o salvamento.'), findsOneWidget);
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsNothing);

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verifyNever(() => controller.stopAudioRecord());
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
    when(() => controller.dispose()).thenAnswer((_) async {});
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

  testWidgets('back navigation stays blocked until failed start cleanup ends',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final cleaning = Completer<void>();
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('microphone unavailable'));
    when(() => controller.dispose()).thenAnswer((_) => cleaning.future);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();

    final pop = find.byWidgetPredicate((widget) => widget is PopScope);
    expect(tester.widget<PopScope>(pop).canPop, isFalse);
    cleaning.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<PopScope>(pop).canPop, isTrue);
  });

  testWidgets('second system back cannot pop a failed start during stop',
      (tester) async {
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    final cleaning = Completer<void>();
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('microphone unavailable'));
    when(() => controller.dispose()).thenAnswer((_) => cleaning.future);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('Previous route'))));
    unawaited(navigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => AudioRecordPage(controller: controller))));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(AudioRecordPage), findsOneWidget);
    cleaning.complete();
    await tester.pumpAndSettle();
    final popScope = find.byWidgetPredicate((widget) => widget is PopScope);
    expect(tester.widget<PopScope>(popScope).canPop, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(AudioRecordPage), findsOneWidget);
    verify(() => navigator.pop(false)).called(1);
  });

  testWidgets('failed start can exit after a route covered its cleanup',
      (tester) async {
    final starting = Completer<void>();
    final stopping = Completer<void>();
    final cleaning = Completer<void>();
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenAnswer((_) => starting.future);
    when(() => controller.stopAudioRecord()).thenAnswer((_) => stopping.future);
    when(() => controller.dispose()).thenAnswer((_) => cleaning.future);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('Previous route'))));
    unawaited(navigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => AudioRecordPage(controller: controller))));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    starting.completeError(StateError('microphone denied'));
    await tester.pump();
    stopping.completeError(StateError('nothing saved'));
    await tester.pump();

    unawaited(navigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Covering route')))));
    await tester.pumpAndSettle();
    cleaning.complete();
    await tester.pumpAndSettle();
    expect(find.text('Covering route'), findsOneWidget);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    final popScope = find.byWidgetPredicate((widget) => widget is PopScope);
    expect(tester.widget<PopScope>(popScope).canPop, isTrue);
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pumpAndSettle();
    verify(() => navigator.pop(false)).called(1);
  });

  testWidgets('recording failure notice cannot leak to another route',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final controller = _Controller();
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('microphone unavailable'));
    when(() => controller.dispose()).thenAnswer((_) async {});
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível iniciar a gravação.'), findsOneWidget);

    final page = tester.element(find.byType(AudioRecordPage));
    unawaited(Navigator.of(page).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Outra rota')))));
    await tester.pumpAndSettle();
    expect(find.text('Outra rota'), findsOneWidget);
    expect(find.text('Não foi possível iniciar a gravação.'), findsNothing);
  });

  for (final succeeds in [true, false]) {
    testWidgets(
        'stop while start is pending ${succeeds ? 'waits for capture' : 'exits without saving'}',
        (tester) async {
      final updates = StreamController<AudioActivity>.broadcast();
      addTearDown(updates.close);
      final starting = Completer<void>();
      final controller = _Controller();
      final navigator = _Navigator();
      Modular.navigatorDelegate = navigator;
      when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
      when(() => controller.startAudioRecord())
          .thenAnswer((_) => starting.future);
      when(() => controller.stopAudioRecord())
          .thenAnswer((_) => starting.future);
      when(() => controller.dispose()).thenAnswer((_) async {});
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
        starting.completeError(StateError('microphone denied'));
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
    when(() => controller.dispose()).thenAnswer((_) async {});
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

  testWidgets('exit after stop fails waits for a pending start cleanup',
      (tester) async {
    final starting = Completer<void>();
    final stopping = Completer<void>();
    final cleaning = Completer<void>();
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenAnswer((_) => starting.future);
    when(() => controller.stopAudioRecord()).thenAnswer((_) => stopping.future);
    when(() => controller.dispose()).thenAnswer((_) => cleaning.future);
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    stopping.completeError(StateError('stop failed before start'));
    await tester.pump();
    expect(find.text('Sair sem confirmar salvamento'), findsOneWidget);

    await tester.tap(find.text('Sair sem confirmar salvamento'));
    await tester.pump();
    verifyNever(() => controller.dispose());
    verifyNever(() => navigator.pop(false));

    starting.completeError(StateError('start failed'));
    await tester.pump();
    verify(() => controller.dispose()).called(1);
    expect(find.text('Sair sem confirmar salvamento'), findsNothing);
    cleaning.complete();
    await tester.pumpAndSettle();
    verify(() => navigator.pop(false)).called(1);
  });

  testWidgets('failed finalization can exit without claiming a saved audio',
      (tester) async {
    final updates = StreamController<AudioActivity>.broadcast();
    addTearDown(updates.close);
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity).thenAnswer((_) => updates.stream);
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord())
        .thenThrow(StateError('finalization failed'));
    when(() => controller.dispose()).thenAnswer((_) async {});
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    updates.add(AudioActivity('00:05:50', 0));
    await tester.pump();

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    expect(find.text('Sair sem confirmar salvamento'), findsOneWidget);
    await tester.tap(find.text('Sair sem confirmar salvamento'));
    await tester.pump();
    verify(() => controller.dispose()).called(1);
    verify(() => navigator.pop(false)).called(1);
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsNothing);
  });

  testWidgets('failed cleanup keeps the unconfirmed recording page open',
      (tester) async {
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord()).thenAnswer((_) async {});
    when(() => controller.stopAudioRecord())
        .thenThrow(StateError('finalization failed'));
    var cleanups = 0;
    when(() => controller.dispose()).thenAnswer((_) async {
      if (++cleanups == 1) throw StateError('microphone still active');
    });
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();
    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();

    await tester.tap(find.text('Sair sem confirmar salvamento'));
    await tester.pump();
    verifyNever(() => navigator.pop(false));
    expect(find.text('Sair sem confirmar salvamento'), findsOneWidget);

    await tester.tap(find.text('Sair sem confirmar salvamento'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    expect(cleanups, 2);
  });

  testWidgets('failed start cleanup must be retried before leaving',
      (tester) async {
    final controller = _Controller();
    final navigator = _Navigator();
    Modular.navigatorDelegate = navigator;
    when(() => controller.audioActivity)
        .thenAnswer((_) => const Stream<AudioActivity>.empty());
    when(() => controller.startAudioRecord())
        .thenThrow(StateError('partial start'));
    var cleanups = 0;
    when(() => controller.dispose()).thenAnswer((_) async {
      if (++cleanups == 1) throw StateError('microphone still active');
    });
    await tester
        .pumpWidget(MaterialApp(home: AudioRecordPage(controller: controller)));
    await tester.pump();
    final pop = find.byWidgetPredicate((widget) => widget is PopScope);
    expect(tester.widget<PopScope>(pop).canPop, isFalse);

    await tester.tap(find.bySemanticsIdentifier('audio-stop'));
    await tester.pump();
    verify(() => navigator.pop(false)).called(1);
    expect(cleanups, 2);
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
    addTearDown(updates.close);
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
  });
}
