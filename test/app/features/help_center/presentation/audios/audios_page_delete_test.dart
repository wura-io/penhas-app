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
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/audios_repository.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_controller.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_page.dart';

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

  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
    registerFallbackValue(_Audio());
  });

  setUp(() {
    repository = _Repository();
    failDelete = false;
    failRefresh = false;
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
    when(() => sync.pendingUploads())
        .thenAnswer((_) async => <Map<String, String>>[]);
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
    expect(find.textContaining('Para solicitar o download'), findsNothing);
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

    await controller.loadPage();
    await tester.pumpAndSettle();
    expect(
        find.ancestor(
            of: find.text(message), matching: find.byType(BottomSheet)),
        findsOneWidget);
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
    final sheetScroll = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Scrollable));
    expect(sheetScroll, findsOneWidget);
    await tester.drag(sheetScroll, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.text('Apagar').last).dy, lessThan(240));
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
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) async => left(ServerFailure()));
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ouvir áudio').first);
    await tester.pump();
    await tester.tap(find.byTooltip('Mais opções').last);
    await tester.pumpAndSettle();

    const message =
        'O servidor está com problema neste momento, tente novamente.';
    expect(
        find.ancestor(
            of: find.text(message), matching: find.byType(BottomSheet)),
        findsNothing);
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
