import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/entities/valid_fiel.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/audio_play_services.dart';
import 'package:penhas/app/core/managers/audio_sync_manager.dart';
import 'package:penhas/app/shared/design_system/colors.dart';
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/audios_repository.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/domain/states/audios_state.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_controller.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_page.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_play_widget.dart';

class _Repository extends Mock implements IAudiosRepository {}

class _Player extends Mock implements IAudioPlayServices {}

class _Sync extends Mock implements IAudioSyncManager {}

class _Audio extends Fake implements AudioEntity {}

class _Controller extends AudiosController {
  _Controller({
    required super.audiosRepository,
    required super.audioPlayServices,
    required super.audioSyncManager,
  });

  bool emitErrorOnStateRead = false;

  @override
  AudiosState get currentState {
    if (emitErrorOnStateRead) {
      emitErrorOnStateRead = false;
      publishError('Falha durante build');
    }
    return super.currentState;
  }

  @override
  void initUpdatesListener() {}
}

void main() {
  late _Repository repository;
  late _Player player;
  late _Controller controller;
  late List<AudioEntity> recordings;
  late bool failDelete;
  late bool failRefresh;
  late bool failPendingUploads;

  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
    registerFallbackValue(_Audio());
  });

  setUp(() {
    repository = _Repository();
    failDelete = false;
    failRefresh = false;
    failPendingUploads = false;
    recordings = [
      AudioEntity(
        id: 'recording-id',
        audioDuration: '0m15s',
        createdAt: DateTime(2026, 12, 8, 14, 44),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false,
      ),
    ];
    when(() => repository.fetch()).thenAnswer((_) async => failRefresh
        ? left(ServerFailure())
        : right(AudioModel(audioList: recordings, message: 'Suas gravações')));
    when(() => repository.delete(any())).thenAnswer((_) async {
      if (failDelete) return left(ServerFailure());
      recordings = [];
      return right(const ValidField(message: ''));
    });
    final sync = _Sync();
    when(() => sync.pendingUploads()).thenAnswer((_) async {
      if (failPendingUploads) throw StateError('local queue unavailable');
      return <Map<String, String>>[];
    });
    player = _Player();
    when(() => player.dispose()).thenAnswer((_) async {});
    controller = _Controller(
      audiosRepository: repository,
      audioPlayServices: player,
      audioSyncManager: sync,
    );
  });

  Future<void> openDelete(WidgetTester tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Para solicitar o download'), findsOneWidget);
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
  }

  testWidgets('cancel preserves the recording; confirming deletes then reports',
      (tester) async {
    await openDelete(tester);
    expect(find.text('Cancelar'), findsOneWidget);
    verifyNever(() => repository.delete(any()));
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Mais opções'), findsOneWidget);
    verifyNever(() => repository.delete(any()));

    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    verify(() => repository.delete(any())).called(1);
    expect(find.byTooltip('Mais opções'), findsNothing);
    expect(find.text('Esse áudio foi apagado'), findsOneWidget);
  });

  testWidgets('failed deletion keeps the item and shows an error',
      (tester) async {
    failDelete = true;
    await openDelete(tester);
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    verify(() => repository.delete(any())).called(1);
    expect(find.byTooltip('Mais opções'), findsOneWidget);
    expect(find.text('Esse áudio foi apagado'), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('playback error is shown while the options sheet is open',
      (tester) async {
    final playback = Completer<Either<Failure, AudioEntity>>();
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    expect(find.text('Exportar evidências'), findsOneWidget);

    playback.complete(left(ServerFailure()));
    await tester.pumpAndSettle();

    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.ancestor(
            of: find.text(message), matching: find.byType(BottomSheet)),
        findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
        tester.getSemantics(find.bySemanticsIdentifier('audio-options-error')),
        matchesSemantics(
            identifier: 'audio-options-error',
            label: message,
            isLiveRegion: true));
    semantics.dispose();

    recordings = [
      AudioEntity(
        id: 'recording-id',
        audioDuration: '0m25s',
        createdAt: DateTime(2026, 12, 8, 14, 44),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false,
      ),
    ];
    await controller.loadPage();
    await tester.pumpAndSettle();
    expect(controller.errorMessage, isEmpty);
    expect(
        controller.currentState.maybeWhen(
            loaded: (tiles, _) => tiles.first.audio.audioDuration,
            orElse: () => null),
        '0m25s');
    expect(
        find.ancestor(
            of: find.text(message), matching: find.byType(BottomSheet)),
        findsOneWidget);
  });

  testWidgets('idle audio failure schedules its own feedback frame',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.runAsync(() async {
      controller.publishError(
          'O servidor está com problema neste momento, tente novamente.',
          audio: recordings.first);
      await Future<void>.delayed(Duration.zero);
    });
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(
        find.text(
            'O servidor está com problema neste momento, tente novamente.'),
        findsOneWidget);
  });

  testWidgets('returning route drains queued errors outside the build',
      (tester) async {
    final page = AudiosPage(controller: controller);
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)), child: page)));
    await tester.pumpAndSettle();
    final pageContext = tester.element(find.byType(AudiosPage));
    unawaited(Navigator.of(pageContext).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Outra rota')))));
    await tester.pumpAndSettle();
    controller.publishError('Falha na rota anterior');
    await tester.pump();

    Navigator.of(pageContext).pop();
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(size: Size(401, 800)), child: page)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Falha na rota anterior'), findsOneWidget);
  });

  testWidgets('an error emitted during build is presented after that frame',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    controller.emitErrorOnStateRead = true;
    await controller.loadPage();
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Falha durante build'), findsOneWidget);
  });

  testWidgets('options remain scrollable with playback error on a short screen',
      (tester) async {
    tester.view.physicalSize = const Size(320, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final playback = Completer<Either<Failure, AudioEntity>>();
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    playback.complete(left(ServerFailure()));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.descendant(
            of: find.byType(BottomSheet), matching: find.text(message)),
        findsOneWidget);
    final sheetScroll = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Scrollable));
    expect(sheetScroll, findsOneWidget);
    final deleteButton = find.descendant(
        of: find.byType(BottomSheet), matching: find.text('Apagar'));
    expect(deleteButton.hitTestable(), findsNothing);
    await tester.drag(sheetScroll, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(deleteButton.hitTestable(), findsOneWidget);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    expect(find.text('Apagar gravação?'), findsOneWidget);
  });

  testWidgets('options keep delete above the system navigation area',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();

    final deleteTile = find.ancestor(
        of: find.descendant(
            of: find.byType(BottomSheet), matching: find.text('Apagar')),
        matching: find.byType(ListTile));
    expect(tester.getBottomRight(deleteTile).dy, lessThanOrEqualTo(432));
    await tester
        .tap(find.descendant(of: deleteTile, matching: find.text('Apagar')));
    await tester.pumpAndSettle();
    expect(find.text('Apagar gravação?'), findsOneWidget);
  });

  testWidgets('options for another recording do not repeat an old play error',
      (tester) async {
    recordings.add(AudioEntity(
      id: 'other-recording',
      audioDuration: '0m10s',
      createdAt: DateTime(2026, 12, 8, 14, 45),
      canPlay: true,
      isRequested: false,
      isRequestGranted: false,
    ));
    final playback = Completer<Either<Failure, AudioEntity>>();
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();

    final original = find.byWidgetPredicate((widget) =>
        widget is AudioPlayWidget &&
        widget.audioPlay.audio.id == 'recording-id');
    await tester.tap(
        find.descendant(of: original, matching: find.byTooltip('Ouvir áudio')));
    await tester.pump();
    final other = find.byWidgetPredicate((widget) =>
        widget is AudioPlayWidget &&
        widget.audioPlay.audio.id == 'other-recording');
    await tester.tap(
        find.descendant(of: other, matching: find.byTooltip('Mais opções')));
    await tester.pumpAndSettle();
    final attempted = verify(() =>
            player.start(captureAny(), onFinished: any(named: 'onFinished')))
        .captured;
    expect((attempted.single as AudioEntity).id, 'recording-id');
    expect(
        find.byWidgetPredicate((widget) =>
            widget is AudioPlayWidget &&
            widget.audioPlay.audio.id == 'other-recording' &&
            widget.backgroundColor == DesignSystemColors.blueyGrey),
        findsOneWidget);
    playback.complete(left(ServerFailure()));
    await tester.pumpAndSettle();

    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.ancestor(
            of: find.text(message), matching: find.byType(BottomSheet)),
        findsNothing);
  });

  testWidgets('superseded playback error does not mask this recording',
      (tester) async {
    recordings.add(AudioEntity(
      id: 'other-recording',
      audioDuration: '0m10s',
      createdAt: DateTime(2026, 12, 8, 14, 45),
      canPlay: true,
      isRequested: false,
      isRequestGranted: false,
    ));
    final first = Completer<Either<Failure, AudioEntity>>();
    final second = Completer<Either<Failure, AudioEntity>>();
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((call) {
      final audio = call.positionalArguments.first as AudioEntity;
      return audio.id == 'recording-id' ? first.future : second.future;
    });
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    Finder tile(String id) => find.byWidgetPredicate((widget) =>
        widget is AudioPlayWidget && widget.audioPlay.audio.id == id);
    await tester.tap(find.descendant(
        of: tile('recording-id'), matching: find.byTooltip('Ouvir áudio')));
    await tester.pump();
    await tester.tap(find.descendant(
        of: tile('other-recording'), matching: find.byTooltip('Ouvir áudio')));
    await tester.pump();
    await tester.tap(find.descendant(
        of: tile('other-recording'), matching: find.byTooltip('Mais opções')));
    await tester.pumpAndSettle();
    expect(find.text('Exportar evidências'), findsOneWidget);

    first.complete(left(ServerFailure()));
    await tester.pumpAndSettle();
    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.descendant(
            of: find.byType(BottomSheet), matching: find.text(message)),
        findsNothing);

    second.complete(left(ServerFailure()));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(BottomSheet), matching: find.text(message)),
        findsOneWidget);
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('playback failure just before opening options remains visible',
      (tester) async {
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) async => left(ServerFailure()));
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    verify(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .called(1);
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();

    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.descendant(
            of: find.byType(BottomSheet), matching: find.text(message)),
        findsOneWidget);
  });

  testWidgets('global refresh failure is reported after options close',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    failPendingUploads = true;
    await controller.loadPage();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(
        find.text('Não foi possível atualizar as gravações.'), findsOneWidget);
  });

  testWidgets('independent errors are queued while options are open',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();

    controller.publishError('Falha da primeira gravação');
    await tester.pump();
    controller.publishError('Falha da segunda gravação');
    await tester.pump();
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Falha da primeira gravação'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
        .hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('Falha da segunda gravação'), findsOneWidget);
  });

  testWidgets('error during deletion confirmation appears after cancellation',
      (tester) async {
    await openDelete(tester);
    controller.publishError('Falha durante confirmação');
    await tester.pump();
    expect(find.text('Falha durante confirmação'), findsNothing);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Falha durante confirmação'), findsOneWidget);
    verifyNever(() => repository.delete(any()));
  });

  testWidgets('queued error returns after visiting evidence export',
      (tester) async {
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    controller.publishError('Falha durante exportação');
    await tester.pump();
    await tester.tap(find.text('Exportar evidências'));
    await tester.pumpAndSettle();
    expect(find.text('Baixar e salvar ou compartilhar'), findsOneWidget);
    expect(find.text('Falha durante exportação'), findsNothing);

    Navigator.of(tester.element(find.text('Baixar e salvar ou compartilhar')))
        .pop();
    await tester.pumpAndSettle();
    expect(find.text('Falha durante exportação'), findsOneWidget);
  });

  testWidgets('global error is not attributed to an audio without an ID',
      (tester) async {
    recordings = [
      AudioEntity(
        id: null,
        audioDuration: '0m15s',
        createdAt: DateTime(2026, 12, 8, 14, 44),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false,
      ),
    ];
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    failPendingUploads = true;
    await controller.loadPage();
    await tester.pumpAndSettle();

    expect(
        find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Não foi possível atualizar as gravações.')),
        findsNothing);
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(
        find.text('Não foi possível atualizar as gravações.'), findsOneWidget);
  });

  testWidgets('audio without ID shows its own error without offering playback',
      (tester) async {
    recordings = [
      AudioEntity(
        id: null,
        audioDuration: '0m15s',
        createdAt: DateTime(2026, 12, 8, 14, 44),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false,
      ),
    ];
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Áudio indisponível'), findsOneWidget);
    verifyNever(
        () => player.start(any(), onFinished: any(named: 'onFinished')));
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    controller.publishError(
        'O servidor está com problema neste momento, tente novamente.',
        audio: recordings.single);
    await tester.pumpAndSettle();

    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.descendant(
            of: find.byType(BottomSheet), matching: find.text(message)),
        findsOneWidget);
  });

  testWidgets('non-exportable recording offers a contact alternative',
      (tester) async {
    recordings = [
      AudioEntity(
        id: null,
        audioDuration: '0m15s',
        createdAt: DateTime(2026, 12, 8, 14, 44),
        canPlay: false,
        isRequested: false,
        isRequestGranted: false,
      ),
    ];
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();

    expect(find.textContaining('penhas@azmina.com.br'), findsOneWidget);
    expect(find.text('Exportar evidências'), findsNothing);
    expect(find.text('Apagar'), findsNothing);
  });

  testWidgets('delete failure is not attributed to an in-flight playback',
      (tester) async {
    final playback = Completer<Either<Failure, AudioEntity>>();
    final deleted = Completer<Either<Failure, ValidField>>();
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    when(() => repository.delete(any())).thenAnswer((_) => deleted.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    playback.complete(left(ServerFailure()));
    await tester.pump();
    deleted.complete(left(ServerFailure()));
    await tester.pumpAndSettle();

    expect(controller.lastError?.fromAudio, isFalse);
    expect(controller.lastError?.audioId, isNull);
  });

  testWidgets('unexpected delete exception is not hidden by playback failure',
      (tester) async {
    final deleted = Completer<Either<Failure, ValidField>>();
    final playback = Completer<Either<Failure, AudioEntity>>();
    when(() => repository.delete(any())).thenAnswer((_) => deleted.future);
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar').last);
    await tester.pump();

    playback.complete(left(ServerFailure()));
    await tester.pump();
    deleted.completeError(StateError('repository unavailable'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.text(
            'O servidor está com problema neste momento, tente novamente.'),
        findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
        .hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível apagar o áudio. Tente novamente.'),
        findsOneWidget);
  });

  testWidgets('deleted on server but refresh failed shows an accurate warning',
      (tester) async {
    await openDelete(tester);
    failRefresh = true;
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    verify(() => repository.delete(any())).called(1);
    expect(find.text('Esse áudio foi apagado'), findsNothing);
    expect(find.text('Áudio apagado, mas não foi possível atualizar a lista.'),
        findsOneWidget);
  });

  testWidgets('delete completion cannot reveal its snackbar on another route',
      (tester) async {
    final deleted = Completer<Either<Failure, ValidField>>();
    when(() => repository.delete(any())).thenAnswer((_) => deleted.future);
    await openDelete(tester);
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    final page = tester.element(find.byType(AudiosPage));
    unawaited(Navigator.of(page).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Outra rota')))));
    await tester.pumpAndSettle();
    expect(find.text('Outra rota'), findsOneWidget);

    recordings = [];
    deleted.complete(right(const ValidField(message: '')));
    await tester.pumpAndSettle();
    expect(find.text('Esse áudio foi apagado'), findsNothing);
    expect(find.text('Outra rota'), findsOneWidget);
    Navigator.of(page).pop();
    await tester.pumpAndSettle();
    expect(find.text('Esse áudio foi apagado'), findsNothing);
  });

  testWidgets('playback error during hidden deletion is shown on return',
      (tester) async {
    final deleted = Completer<Either<Failure, ValidField>>();
    final playback = Completer<Either<Failure, AudioEntity>>();
    when(() => repository.delete(any())).thenAnswer((_) => deleted.future);
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) => playback.future);
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    final page = tester.element(find.byType(AudiosPage));
    unawaited(Navigator.of(page).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Outra rota')))));
    await tester.pumpAndSettle();

    playback.complete(left(ServerFailure()));
    await tester.pump();
    Navigator.of(page).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
        find.text(
            'O servidor está com problema neste momento, tente novamente.'),
        findsOneWidget);
    deleted.complete(right(const ValidField(message: '')));
    await tester.pumpAndSettle();
  });

  testWidgets('failed deletion does not leave an error on a hidden route',
      (tester) async {
    final deleted = Completer<Either<Failure, ValidField>>();
    when(() => repository.delete(any())).thenAnswer((_) => deleted.future);
    await openDelete(tester);
    await tester.tap(find.text('Apagar').last);
    await tester.pump();
    final page = tester.element(find.byType(AudiosPage));
    unawaited(Navigator.of(page).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Outra rota')))));
    await tester.pumpAndSettle();

    deleted.complete(left(ServerFailure()));
    await tester.pumpAndSettle();
    Navigator.of(page).pop();
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });
}
