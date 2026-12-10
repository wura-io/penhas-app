import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_play_tile_entity.dart';
import 'package:penhas/app/features/help_center/presentation/pages/audio/audio_play_widget.dart';

void main() {
  // The widget formats the recording date with the pt_BR locale; at runtime
  // GlobalMaterialLocalizations loads it, but the bare MaterialApp below does
  // not, so initialize it explicitly for the tests.
  setUpAll(() => initializeDateFormatting('pt_BR'));

  AudioEntity audio(
          {DateTime? createdAt, int? recordingNumber, bool canPlay = false}) =>
      AudioEntity(
        id: 'event.aac',
        audioDuration: '1m30s',
        createdAt: createdAt,
        recordingNumber: recordingNumber,
        canPlay: canPlay,
        isRequested: false,
        isRequestGranted: false,
      );

  Future<void> pump(WidgetTester tester, AudioPlayTileEntity tile,
      {bool isPlaying = false}) {
    return tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioPlayWidget(
            audioPlay: tile,
            isPlaying: isPlaying,
            backgroundColor: Colors.transparent,
          ),
        ),
      ),
    );
  }

  group(AudioPlayWidget, () {
    testWidgets('shows captured sequence and local date with time',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final captured = DateTime(2023, 2, 3, 14, 44);
      await pump(
        tester,
        AudioPlayTileEntity(
          audio: audio(createdAt: captured, recordingNumber: 3),
          description:
              'Aguardando autorização para realizar o download do áudio',
          onPlayAudio: (_) {},
          onActionSheet: (_) {},
        ),
      );
      expect(find.text('Gravação 3'), findsOneWidget);
      expect(find.text(DateFormat.yMd('pt_BR').add_Hm().format(captured)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('playable control reflects play, pause and resumed playback',
        (tester) async {
      var taps = 0;
      final tile = AudioPlayTileEntity(
        audio: audio(canPlay: true),
        description: 'Áudio disponível',
        onPlayAudio: (_) => taps++,
        onActionSheet: (_) {},
      );

      await pump(tester, tile);
      expect(find.byTooltip('Ouvir áudio'), findsOneWidget);
      expect(find.byIcon(Icons.play_circle_filled), findsOneWidget);
      await tester.tap(find.byTooltip('Ouvir áudio'));
      await pump(tester, tile, isPlaying: true);
      expect(find.byTooltip('Pausar áudio'), findsOneWidget);
      expect(find.byIcon(Icons.pause_circle_filled), findsOneWidget);
      await tester.tap(find.byTooltip('Pausar áudio'));
      expect(taps, 2);
      await pump(tester, tile);
      expect(find.byIcon(Icons.play_circle_filled), findsOneWidget);
    });

    testWidgets('granted recording without ID cannot request or play',
        (tester) async {
      var taps = 0;
      final invalid = AudioEntity(
          id: null,
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: false,
          isRequested: false,
          isRequestGranted: false);
      final tile = AudioPlayTileEntity(
        audio: invalid,
        description: 'Gravação indisponível',
        onPlayAudio: (_) => taps++,
        onActionSheet: (_) {},
      );

      await pump(tester, tile);
      expect(find.byTooltip('Áudio indisponível'), findsOneWidget);
      final control = tester.widget<IconButton>(find.byType(IconButton).first);
      expect(control.onPressed, isNull);
      expect(taps, 0);
    });

    testWidgets('requested recording cannot submit another access request',
        (tester) async {
      var taps = 0;
      final requested = AudioEntity(
          id: 'recording',
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: false,
          isRequested: true,
          isRequestGranted: false);
      final tile = AudioPlayTileEntity(
          audio: requested,
          description: 'Aguardando autorização',
          onPlayAudio: (_) => taps++,
          onActionSheet: (_) {});

      await pump(tester, tile);
      expect(find.byTooltip('Aguardando autorização'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byType(IconButton).first).onPressed,
          isNull);
      expect(taps, 0);
    });

    testWidgets('uploading tile shows spinner, progress bar and no controls',
        (tester) async {
      final tile = AudioPlayTileEntity(
        audio: audio(),
        description: 'Enviando áudio... 42%',
        onPlayAudio: (_) {},
        onActionSheet: (_) {},
        uploadStatus: TileUploadStatus.uploading,
        uploadProgress: 42,
      );

      await pump(tester, tile);

      expect(find.text('Enviando áudio... 42%'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, closeTo(0.42, 0.0001));

      // a pending tile is not playable and exposes no action menu
      expect(find.byIcon(Icons.play_circle_filled), findsNothing);
      expect(find.byIcon(Icons.save_alt), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets('waitingNetwork tile shows cloud_off and no progress bar',
        (tester) async {
      final tile = AudioPlayTileEntity(
        audio: audio(),
        description: 'Aguardando rede para enviar',
        onPlayAudio: (_) {},
        onActionSheet: (_) {},
        uploadStatus: TileUploadStatus.waitingNetwork,
      );

      await pump(tester, tile);

      expect(find.text('Aguardando rede para enviar'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    });

    testWidgets('confirmed tile shows the action menu and no upload indicators',
        (tester) async {
      final tile = AudioPlayTileEntity(
        audio: audio(),
        description: 'Toque no ícone para solicitar o audio',
        onPlayAudio: (_) {},
        onActionSheet: (_) {},
      );

      await pump(tester, tile);

      expect(find.byIcon(Icons.more_vert), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.cloud_off), findsNothing);
    });

    testWidgets('confirmed tile renders recording date and time (pt_BR)',
        (tester) async {
      final createdAt = DateTime(2023, 2, 3, 14, 44);
      final tile = AudioPlayTileEntity(
        audio: audio(createdAt: createdAt),
        description: 'Toque no ícone para solicitar o audio',
        onPlayAudio: (_) {},
        onActionSheet: (_) {},
      );

      await pump(tester, tile);

      expect(
        find.text(DateFormat.yMd('pt_BR').add_Hm().format(createdAt)),
        findsOneWidget,
      );
    });

    testWidgets('tile without createdAt renders no date and does not crash',
        (tester) async {
      final tile = AudioPlayTileEntity(
        audio: audio(),
        description: 'Enviando áudio... 10%',
        onPlayAudio: (_) {},
        onActionSheet: (_) {},
        uploadStatus: TileUploadStatus.uploading,
        uploadProgress: 10,
      );

      await pump(tester, tile);

      expect(tester.takeException(), isNull);
      expect(find.textContaining('/'), findsNothing);
      expect(find.textContaining('Gravação '), findsNothing);
    });
  });
}
