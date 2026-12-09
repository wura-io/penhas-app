import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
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
