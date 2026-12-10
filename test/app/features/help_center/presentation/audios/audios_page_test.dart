import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/audio_play_services.dart';
import 'package:penhas/app/core/managers/audio_sync_manager.dart';
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/audios_repository.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_play_tile_entity.dart';
import 'package:penhas/app/features/help_center/domain/states/audios_state.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_controller.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_page.dart';

void main() {
  late AudiosController mockController;

  setUpAll(() async {
    // AudioPlayWidget formats the recording date with the pt_BR locale, which
    // GlobalMaterialLocalizations loads at runtime but the bare MaterialApp in
    // these tests does not — initialize it explicitly.
    await initializeDateFormatting('pt_BR');
    registerFallbackValue(_Audio());

    mockController = _MockAudiosController();
    when(() => mockController.loadPage()).thenAnswer((_) => Future.value());
  });

  testWidgets('Audios Page Initial Load', (tester) async {
    // arrange
    when(() => mockController.currentState)
        .thenReturn(const AudiosState.initial());
    final appBar = find.text('Minhas gravações');

    // act
    await tester.pumpWidget(
      MaterialApp(
        home: AudiosPage(
          controller: mockController,
        ),
      ),
    );

    // assert
    expect(appBar, findsOneWidget);
  });

  testWidgets('Audios Page With State Loaded', (tester) async {
    // arrange
    const audioDuration = '1m30s';
    const message = 'Você tem 1 áudio gravado';
    const description = 'Toque no ícone para solicitar o áudio';
    DateTime date = DateTime(2023, 2, 3, 14, 44);

    AudioEntity audioReference = AudioEntity(
      audioDuration: audioDuration,
      canPlay: true,
      createdAt: date,
      id: '123',
      isRequestGranted: true,
      isRequested: true,
    );

    List<AudioPlayTileEntity> audiosList = [
      AudioPlayTileEntity(
        audio: audioReference,
        description: description,
        onPlayAudio: (audioReference) {},
        onActionSheet: (audioReference) {},
      )
    ];

    when(() => mockController.currentState)
        .thenReturn(AudiosState.loaded(audiosList, message));

    final messageWidget = find.text(message);
    final audioDurationWidget = find.text(audioDuration);
    final audioDescriptionWidget = find.text(description);

    // act
    await tester.pumpWidget(
      MaterialApp(
        home: AudiosPage(
          controller: mockController,
        ),
      ),
    );

    // assert
    expect(messageWidget, findsOneWidget);
    expect(audioDurationWidget, findsOneWidget);
    expect(audioDescriptionWidget, findsOneWidget);
  });

  testWidgets('shows one separated play hint above mixed recording states',
      (tester) async {
    final now = DateTime(2026, 12, 9);
    AudioPlayTileEntity tile(String id, bool canPlay, String description,
            {TileUploadStatus? uploadStatus}) =>
        AudioPlayTileEntity(
          audio: AudioEntity(
            audioDuration: '0m10s',
            canPlay: canPlay,
            createdAt: now,
            id: id,
            isRequestGranted: canPlay,
            isRequested: canPlay,
          ),
          description: description,
          onPlayAudio: (_) {},
          onActionSheet: (_) {},
          uploadStatus: uploadStatus,
        );

    when(() => mockController.currentState).thenReturn(AudiosState.loaded([
      tile('first', true, ''),
      tile('pending', false, 'Aguardando rede para enviar',
          uploadStatus: TileUploadStatus.waitingNetwork),
      tile('locked', false, 'Aguardando autorização'),
      tile('second', true, ''),
    ], 'Suas gravações'));
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: mockController)));

    final hint = find.text('Toque no botão de play para ouvir uma gravação.');
    expect(hint, findsOneWidget);
    expect(find.text('Aguardando rede para enviar'), findsOneWidget);
    expect(find.text('Aguardando autorização'), findsOneWidget);
    expect(tester.getTopLeft(hint).dy,
        greaterThan(tester.getBottomLeft(find.text('Suas gravações')).dy));
    expect(
        tester.getBottomLeft(hint).dy,
        lessThan(
            tester.getTopLeft(find.text('Aguardando rede para enviar')).dy));
  });

  testWidgets('long server message and hint scroll with the recordings',
      (tester) async {
    tester.view.physicalSize = const Size(320, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final audio = AudioEntity(
        id: 'recording',
        audioDuration: '',
        createdAt: null,
        canPlay: true,
        isRequested: true,
        isRequestGranted: true);
    final tile = AudioPlayTileEntity(
        audio: audio,
        description: '',
        onPlayAudio: (_) {},
        onActionSheet: (_) {});
    when(() => mockController.currentState).thenReturn(AudiosState.loaded(
        [tile], List.filled(15, 'Mensagem longa').join(' ')));

    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
        child: AudiosPage(controller: mockController),
      ),
    ));

    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView), const Offset(0, -450));
    await tester.pumpAndSettle();
    final hint = find.text('Toque no botão de play para ouvir uma gravação.');
    expect(hint, findsOneWidget);
    expect(find.ancestor(of: hint, matching: find.byType(ListView)),
        findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Ouvir áudio'), findsOneWidget);
  });

  testWidgets('refreshed metadata keeps the active recording marked playing',
      (tester) async {
    final repository = _Repository();
    final player = _Player();
    final sync = _Sync();
    var recording = AudioEntity(
      id: 'session',
      audioDuration: '1m',
      createdAt: DateTime(2026),
      canPlay: true,
      isRequested: false,
      isRequestGranted: false,
    );
    when(() => repository.fetch()).thenAnswer((_) async =>
        right(AudioModel(audioList: [recording], message: 'Gravações')));
    when(() => sync.pendingUploads())
        .thenAnswer((_) async => <Map<String, String>>[]);
    when(() => player.start(any(), onFinished: any(named: 'onFinished')))
        .thenAnswer((_) async => right(recording));
    when(() => player.dispose()).thenAnswer((_) async {});
    final controller = _Controller(
      audiosRepository: repository,
      audioPlayServices: player,
      audioSyncManager: sync,
    );
    await tester
        .pumpWidget(MaterialApp(home: AudiosPage(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvir áudio'));
    await tester.pump();
    expect(find.byTooltip('Pausar áudio'), findsOneWidget);

    recording = AudioEntity(
      id: 'session',
      audioDuration: '2m',
      createdAt: DateTime(2026),
      canPlay: true,
      isRequested: false,
      isRequestGranted: false,
    );
    await controller.loadPage();
    await tester.pump();
    expect(find.text('2m'), findsOneWidget);
    expect(find.byTooltip('Pausar áudio'), findsOneWidget);
  });

  testWidgets('saved destination shows confirmation and upload state',
      (tester) async {
    final pending = AudioPlayTileEntity(
      audio: AudioEntity(
        audioDuration: null,
        canPlay: false,
        createdAt: DateTime(2026, 12, 9),
        id: 'pending-1',
        isRequestGranted: false,
        isRequested: false,
      ),
      description: 'Salvo neste aparelho · envio pendente',
      onPlayAudio: (_) {},
      onActionSheet: (_) {},
      uploadStatus: TileUploadStatus.waitingNetwork,
    );
    when(() => mockController.currentState)
        .thenReturn(AudiosState.loaded([pending], 'Suas gravações'));
    await tester.pumpWidget(MaterialApp(
        home: AudiosPage(
      controller: mockController,
      showSavedMessage: true,
    )));
    await tester.pump();

    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsOneWidget);
    expect(find.text('Salvo neste aparelho · envio pendente'), findsOneWidget);
  });

  testWidgets('saved confirmation disappears when leaving recordings',
      (tester) async {
    when(() => mockController.currentState)
        .thenReturn(const AudiosState.initial());
    await tester.pumpWidget(MaterialApp(
        home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => AudiosPage(
                    controller: mockController,
                    showSavedMessage: true,
                  ))),
          child: const Text('Abrir gravações'),
        ),
      ),
    )));
    await tester.tap(find.text('Abrir gravações'));
    await tester.pumpAndSettle();
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Abrir gravações'), findsOneWidget);
    expect(
        find.text('Áudio gravado e salvo em Minhas gravações'), findsNothing);
  });

  testWidgets('Audios Page With State Error', (tester) async {
    // arrange
    const messageError = 'Message error';

    when(() => mockController.currentState)
        .thenReturn(const AudiosState.error(messageError));

    final messageWidget = find.text(messageError);

    //act
    await tester.pumpWidget(
      MaterialApp(
        home: AudiosPage(
          controller: mockController,
        ),
      ),
    );
    // assert
    expect(messageWidget, findsOneWidget);
  });
}

class _MockAudiosController extends Mock implements AudiosController {}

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
