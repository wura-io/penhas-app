import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:dartz/dartz.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobx/mobx.dart' as mobx;
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/entities/valid_fiel.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/audio_play_services.dart';
import 'package:penhas/app/core/managers/audio_sync_manager.dart';
import 'package:penhas/app/features/authentication/presentation/shared/page_progress_indicator.dart';
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/audios_repository.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_play_tile_entity.dart';
import 'package:penhas/app/features/help_center/domain/states/audio_tile_action.dart';
import 'package:penhas/app/features/help_center/domain/states/audios_state.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_controller.dart';

import '../../../../../utils/json_util.dart';

class MockAudiosRepository extends Mock implements IAudiosRepository {}

class MockAudioPlayServices extends Mock implements IAudioPlayServices {}

class MockAudioSyncManager extends Mock implements IAudioSyncManager {}

class AudioEntityFake extends Fake implements AudioEntity {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockAudiosRepository audiosRepository;
  late MockAudioPlayServices audioPlayServices;
  late MockAudioSyncManager audioSyncManager;
  late AudioEntity audioReference;

  late AudiosController sut;
  late Map<String, dynamic> jsonData;

  // Pulls the tile list out of the freezed [AudiosState] union (or fails).
  List<AudioPlayTileEntity> loadedTiles(AudiosState state) => state.when(
        initial: () => fail('expected loaded state, got initial'),
        loaded: (audios, _) => audios,
        error: (message) => fail('expected loaded state, got error: $message'),
      );

  setUpAll(() {
    registerFallbackValue(AudioEntityFake());
  });

  group(AudiosController, () {
    setUp(() async {
      audioPlayServices = MockAudioPlayServices();
      audiosRepository = MockAudiosRepository();
      audioSyncManager = MockAudioSyncManager();

      jsonData = await JsonUtil.getJson(from: 'audios/audios_fetch.json');

      audioReference = AudioEntity(
        audioDuration: '123456',
        canPlay: true,
        createdAt: DateTime(2023, 2, 3, 14, 44),
        id: '123',
        isRequestGranted: true,
        isRequested: true,
      );

      // No pending uploads unless a test overrides it.
      when(() => audioSyncManager.pendingUploads())
          .thenAnswer((_) async => <Map<String, String>>[]);
      when(() => audiosRepository.fetch())
          .thenAnswer((_) async => right(AudioModel.fromJson(jsonData)));

      sut = AudiosController(
        audioPlayServices: audioPlayServices,
        audiosRepository: audiosRepository,
        audioSyncManager: audioSyncManager,
      );
    });

    test('delete removes the audio and reloads the list', () async {
      // arrange
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));

      // act
      await sut.delete(audioReference);

      // assert
      verify(() => audiosRepository.delete(audioReference)).called(1);
      verify(() => audiosRepository.fetch()).called(1);
    });

    test('opening options notifies MobX observers with default write policy',
        () async {
      final changes = <AudioTileAction>[];
      final dispose = mobx.reaction<AudioTileAction>(
          (_) => sut.actionSheetState, changes.add);
      addTearDown(dispose);

      await sut.loadPage();
      final tile = loadedTiles(sut.currentState).first;
      tile.onActionSheet(tile.audio);
      await Future<void>.delayed(Duration.zero);

      expect(changes, [AudioTileAction.actionSheet(tile.audio)]);
    });

    test('delete waits for the refreshed list before completing', () async {
      final refreshed = Completer<Either<Failure, AudioModel>>();
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch()).thenAnswer((_) => refreshed.future);

      var completed = false;
      final deletion = sut.delete(audioReference).then((_) => completed = true);
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      refreshed.complete(right(const AudioModel(audioList: [], message: '')));
      await deletion;
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('delete failure keeps the loaded audio and reports an error',
        () async {
      sut.currentState = AudiosState.loaded(
        [
          AudioPlayTileEntity(
            audio: audioReference,
            description: '',
            onPlayAudio: (_) {},
            onActionSheet: (_) {},
          )
        ],
        '',
      );
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => left(ServerFailure()));

      await expectLater(
          sut.delete(audioReference),
          throwsA(isA<AudioDeleteFailure>().having(
              (failure) => failure.message,
              'message',
              'O servidor está com problema neste momento, tente novamente.')));
      expect(loadedTiles(sut.currentState), hasLength(1));
      verifyNever(() => audiosRepository.fetch());
    });

    test('old pending upload lookup cannot restore a deleted recording',
        () async {
      final oldPending = Completer<List<Map<String, String>>>();
      final freshPending = Completer<List<Map<String, String>>>();
      final freshStarted = Completer<void>();
      var pendingCalls = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) {
        if (++pendingCalls == 1) return oldPending.future;
        freshStarted.complete();
        return freshPending.future;
      });
      var fetches = 0;
      when(() => audiosRepository.fetch()).thenAnswer((_) async => right(
          AudioModel(
              audioList: ++fetches == 1 ? [audioReference] : [],
              message: 'Lista atual')));
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));

      final older = sut.loadPage();
      await untilCalled(() => audioSyncManager.pendingUploads());
      final deletion = sut.delete(audioReference);
      await freshStarted.future;
      freshPending.complete([]);
      await deletion;
      expect(loadedTiles(sut.currentState), isEmpty);

      oldPending.complete([]);
      await older;
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('a superseded failing pending lookup cannot fail the deletion',
        () async {
      final stalePending = Completer<List<Map<String, String>>>();
      var calls = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer(
          (_) => ++calls == 1 ? stalePending.future : Future.value([]));
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));

      final deletion = sut.delete(audioReference);
      await untilCalled(() => audioSyncManager.pendingUploads());
      await sut.loadPage();
      stalePending.completeError(StateError('stale native queue'));
      await deletion;
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('a stale synchronous fetch error cannot defeat its replacement',
        () async {
      final newerStarted = Completer<void>();
      var fetches = 0;
      when(() => audiosRepository.fetch()).thenAnswer((_) {
        if (++fetches == 1) {
          scheduleMicrotask(() {
            unawaited(sut.loadPage());
            newerStarted.complete();
          });
          throw StateError('obsolete fetch failed');
        }
        return Future.value(
            right(const AudioModel(audioList: [], message: 'Atualizado')));
      });

      await sut.loadPage();
      await newerStarted.future;
      expect(loadedTiles(sut.currentState), isEmpty);
      expect(sut.errorMessage, isEmpty);
    });

    test('delete waits for replacement reload rather than reporting failure',
        () async {
      final stalePending = Completer<List<Map<String, String>>>();
      final currentPending = Completer<List<Map<String, String>>>();
      final currentStarted = Completer<void>();
      var calls = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) {
        if (++calls == 1) return stalePending.future;
        currentStarted.complete();
        return currentPending.future;
      });
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));

      final deletion = sut.delete(audioReference);
      await untilCalled(() => audioSyncManager.pendingUploads());
      final replacement = sut.loadPage();
      await currentStarted.future;
      stalePending.complete([]);
      var completed = false;
      final settled = deletion.then((_) => completed = true);
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      currentPending.complete([]);
      await replacement;
      await settled;
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('replacement can confirm deletion while old queue lookup hangs',
        () async {
      final stalePending = Completer<List<Map<String, String>>>();
      final replacementStarted = Completer<void>();
      var calls = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) {
        if (++calls == 1) return stalePending.future;
        replacementStarted.complete();
        return Future.value([]);
      });
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));
      final deletion = sut.delete(audioReference);
      await untilCalled(() => audioSyncManager.pendingUploads());
      final newer = sut.loadPage();
      await replacementStarted.future;
      await newer;

      try {
        await expectLater(
            deletion.timeout(const Duration(milliseconds: 200)), completes);
        expect(loadedTiles(sut.currentState), isEmpty);
      } finally {
        stalePending.complete([]);
        await deletion.catchError((Object _) {});
      }
    });

    test('pull refresh finishes after a replacement without stale queue data',
        () async {
      final stalePending = Completer<List<Map<String, String>>>();
      final currentPending = Completer<List<Map<String, String>>>();
      final currentStarted = Completer<void>();
      var reads = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) {
        if (++reads == 1) return stalePending.future;
        currentStarted.complete();
        return currentPending.future;
      });
      final staleRefresh = sut.loadPage();
      await untilCalled(() => audioSyncManager.pendingUploads());
      final replacement = sut.loadPage();
      await currentStarted.future;
      var finished = false;
      final observed = staleRefresh.then((_) => finished = true);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      currentPending.complete([]);
      await replacement;

      try {
        await expectLater(
            observed.timeout(const Duration(milliseconds: 200)), completes);
      } finally {
        stalePending.complete([]);
        await staleRefresh;
      }
    });

    test('delete resolving after disposal starts no new reload', () async {
      final pendingDelete = Completer<Either<Failure, ValidField>>();
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) => pendingDelete.future);
      when(() => audioPlayServices.dispose()).thenAnswer((_) async {});
      final deletion = sut.delete(audioReference);
      sut.dispose();
      pendingDelete.complete(right(const ValidField(message: '')));

      await expectLater(deletion, throwsA(isA<AudioDeleteRefreshFailure>()));
      verifyNever(() => audiosRepository.fetch());
    });

    test('failed queue read preserves previously shown pending upload tiles',
        () async {
      var reads = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) async {
        if (++reads == 1) {
          return [
            {'taskId': 'pending', 'status': 'action_required'}
          ];
        }
        throw StateError('queue unavailable');
      });
      await sut.loadPage();
      expect(loadedTiles(sut.currentState).first.uploadStatus,
          TileUploadStatus.actionRequired);
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));

      await sut.loadPage();
      final tiles = loadedTiles(sut.currentState);
      expect(tiles, hasLength(1));
      expect(tiles.first.uploadStatus, TileUploadStatus.actionRequired);
    });

    test('successful empty queue read clears stale pending fallback', () async {
      var reads = 0;
      when(() => audioSyncManager.pendingUploads()).thenAnswer((_) async {
        if (++reads == 1) {
          return [
            {'taskId': 'old-pending', 'status': 'action_required'}
          ];
        }
        if (reads == 2) return [];
        throw StateError('queue unavailable');
      });
      await sut.loadPage();
      expect(loadedTiles(sut.currentState).first.uploadStatus,
          TileUploadStatus.actionRequired);
      when(() => audiosRepository.fetch())
          .thenAnswer((_) async => left(ServerFailure()));
      await sut.loadPage();
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));

      await sut.loadPage();
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('server list is published even if local pending lookup fails',
        () async {
      sut.currentState = AudiosState.loaded([
        AudioPlayTileEntity(
          audio: audioReference,
          description: '',
          onPlayAudio: (_) {},
          onActionSheet: (_) {},
        )
      ], '');
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) async => right(const AudioModel(audioList: [], message: '')));
      when(() => audioSyncManager.pendingUploads())
          .thenThrow(StateError('local queue unavailable'));

      await expectLater(sut.delete(audioReference),
          throwsA(isA<AudioDeleteRefreshFailure>()));
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('listener reports a current reload error without an uncaught future',
        () async {
      final observedErrors = <String?>[];
      final disposeReaction =
          mobx.reaction<String?>((_) => sut.errorMessage, observedErrors.add);
      addTearDown(disposeReaction);
      const nativeEvents = MethodChannel('penhas/evidence/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativeEvents, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(nativeEvents, null));
      final updates = StreamController<TaskUpdate>.broadcast();
      when(() => audioSyncManager.updates).thenAnswer((_) => updates.stream);
      when(() => audioPlayServices.dispose()).thenAnswer((_) async {});
      when(() => audioSyncManager.pendingUploads())
          .thenThrow(StateError('local queue unavailable'));
      sut.initUpdatesListener();

      updates.add(TaskStatusUpdate(
        UploadTask(
          taskId: 'audio-upload',
          filename: 'audio.aac',
          url: 'https://example.test/upload',
        ),
        TaskStatus.complete,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sut.errorMessage, 'Não foi possível atualizar as gravações.');
      expect(
          observedErrors, contains('Não foi possível atualizar as gravações.'));
      sut.dispose();
      await updates.close();
    });

    test('repeated upload updates cannot postpone a completed deletion',
        () async {
      const nativeEvents = MethodChannel('penhas/evidence/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativeEvents, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(nativeEvents, null));
      final updates = StreamController<TaskUpdate>.broadcast();
      addTearDown(updates.close);
      when(() => audioSyncManager.updates).thenAnswer((_) => updates.stream);
      when(() => audioPlayServices.dispose()).thenAnswer((_) async {});
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      final first = Completer<Either<Failure, AudioModel>>();
      final after = Completer<Either<Failure, AudioModel>>();
      var fetches = 0;
      when(() => audiosRepository.fetch())
          .thenAnswer((_) => ++fetches == 1 ? first.future : after.future);
      sut.initUpdatesListener();
      addTearDown(sut.dispose);
      final deletion = sut.delete(audioReference);
      await untilCalled(() => audiosRepository.fetch());
      for (var i = 0; i < 3; i++) {
        updates.add(TaskStatusUpdate(
            UploadTask(
                taskId: 'chunk-$i',
                filename: 'audio.aac',
                url: 'https://example.test/upload'),
            TaskStatus.complete));
        await Future<void>.delayed(Duration.zero);
      }
      first.complete(right(const AudioModel(audioList: [], message: '')));
      after.complete(right(const AudioModel(audioList: [], message: '')));
      try {
        await deletion.timeout(const Duration(milliseconds: 250));
        expect(fetches, 3);
      } finally {
        if (!after.isCompleted) {
          after.complete(right(const AudioModel(audioList: [], message: '')));
        }
      }
    });

    test('a listener replacement can finish deletion when first reload stalls',
        () async {
      const nativeEvents = MethodChannel('penhas/evidence/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativeEvents, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(nativeEvents, null));
      final updates = StreamController<TaskUpdate>.broadcast();
      addTearDown(updates.close);
      when(() => audioSyncManager.updates).thenAnswer((_) => updates.stream);
      when(() => audioPlayServices.dispose()).thenAnswer((_) async {});
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      final stalled = Completer<Either<Failure, AudioModel>>();
      final replacement = Completer<Either<Failure, AudioModel>>();
      var fetches = 0;
      when(() => audiosRepository.fetch()).thenAnswer(
          (_) => ++fetches == 1 ? stalled.future : replacement.future);
      sut.initUpdatesListener();
      addTearDown(sut.dispose);

      final deletion = sut.delete(audioReference);
      await untilCalled(() => audiosRepository.fetch());
      for (var i = 0; i < 3; i++) {
        updates.add(TaskStatusUpdate(
            UploadTask(
                taskId: 'chunk-$i',
                filename: 'audio.aac',
                url: 'https://example.test/upload'),
            TaskStatus.complete));
        await Future<void>.delayed(Duration.zero);
      }
      try {
        expect(fetches, 2);
        replacement.complete(
            right(const AudioModel(audioList: [], message: 'Atualizado')));
        await deletion.timeout(const Duration(milliseconds: 250));
      } finally {
        if (!replacement.isCompleted) {
          replacement.complete(
              right(const AudioModel(audioList: [], message: 'Atualizado')));
        }
        stalled.complete(
            right(const AudioModel(audioList: [], message: 'Obsoleto')));
      }
      expect(loadedTiles(sut.currentState), isEmpty);
    });

    test('deletion reports incomplete refresh if no reload ever settles',
        () async {
      final stalled = Completer<Either<Failure, AudioModel>>();
      when(() => audiosRepository.fetch()).thenAnswer((_) => stalled.future);
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      sut = AudiosController(
        audiosRepository: audiosRepository,
        audioPlayServices: audioPlayServices,
        audioSyncManager: audioSyncManager,
        deleteRefreshTimeout: const Duration(milliseconds: 30),
      );

      try {
        await expectLater(
          sut.delete(audioReference),
          throwsA(isA<AudioDeleteRefreshFailure>().having(
              (error) => error.cause, 'cause', isA<TimeoutException>())),
        );
        expect(sut.loadState, isNot(PageProgressState.loading));
      } finally {
        stalled.complete(right(const AudioModel(audioList: [], message: '')));
      }
      await Future<void>.delayed(Duration.zero);
      expect(sut.currentState, const AudiosState.initial());
    });

    test('failed listener replacement reports only the deletion refresh error',
        () async {
      const nativeEvents = MethodChannel('penhas/evidence/events');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativeEvents, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(nativeEvents, null));
      final updates = StreamController<TaskUpdate>.broadcast();
      addTearDown(updates.close);
      when(() => audioSyncManager.updates).thenAnswer((_) => updates.stream);
      when(() => audioSyncManager.pendingUploads())
          .thenThrow(StateError('uploads unavailable'));
      when(() => audioPlayServices.dispose()).thenAnswer((_) async {});
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      final stalled = Completer<Either<Failure, AudioModel>>();
      var fetches = 0;
      when(() => audiosRepository.fetch()).thenAnswer((_) => ++fetches == 1
          ? stalled.future
          : Future.value(right(const AudioModel(audioList: [], message: ''))));
      sut.initUpdatesListener();
      addTearDown(sut.dispose);

      final deletion = sut.delete(audioReference);
      await untilCalled(() => audiosRepository.fetch());
      updates.add(TaskStatusUpdate(
          UploadTask(
              taskId: 'chunk',
              filename: 'audio.aac',
              url: 'https://example.test/upload'),
          TaskStatus.complete));
      try {
        await expectLater(deletion, throwsA(isA<AudioDeleteRefreshFailure>()));
        expect(sut.lastError, isNull);
      } finally {
        stalled.complete(
            right(const AudioModel(audioList: [], message: 'Obsoleto')));
      }
    });

    test('a successful delete with failed reload reports incomplete refresh',
        () async {
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audiosRepository.fetch())
          .thenAnswer((_) async => left(ServerFailure()));

      await expectLater(sut.delete(audioReference), throwsA(isA<Exception>()));
      verify(() => audiosRepository.delete(audioReference)).called(1);
    });

    test('a failed pending upload lookup is not a failed delete', () async {
      when(() => audiosRepository.delete(any()))
          .thenAnswer((_) async => right(const ValidField(message: '')));
      when(() => audioSyncManager.pendingUploads())
          .thenThrow(StateError('offline queue unavailable'));

      await expectLater(sut.delete(audioReference), throwsA(isA<Exception>()));
      verify(() => audiosRepository.delete(audioReference)).called(1);
    });

    group('loadPage', () {
      test('pending tile can be compared with a playing server recording',
          () async {
        when(() => audioSyncManager.pendingUploads()).thenAnswer(
          (_) async => [
            {'taskId': 'pending', 'status': 'nativePending'}
          ],
        );
        await sut.loadPage();
        final tiles = loadedTiles(sut.currentState);
        expect(tiles.first.audio == tiles.last.audio, isFalse);
      });

      test('audit-only sessions are labeled and cannot be played', () async {
        when(() => audioSyncManager.pendingUploads()).thenAnswer((_) async => [
              {
                'taskId': 'signed:session',
                'kind': 'audit',
                'status': 'nativePending'
              },
              {
                'taskId': 'signed:blocked',
                'kind': 'audit',
                'status': 'action_required'
              },
            ]);
        await sut.loadPage();
        await Future<void>.delayed(Duration.zero);
        final tiles = loadedTiles(sut.currentState);
        expect(tiles[0].description, contains('Registros de auditoria'));
        expect(tiles[1].description, contains('Registros de auditoria'));
        expect(tiles[1].uploadStatus, TileUploadStatus.actionRequired);
        expect(tiles.take(2).every((tile) => !tile.audio.canPlay), isTrue);
      });
      test('projects native retry and action-required queues distinctly',
          () async {
        when(() => audioSyncManager.pendingUploads()).thenAnswer((_) async => [
              {
                'taskId': 'blocked',
                'status': 'action_required',
                'reason': 'credentials'
              },
              {'taskId': 'retry', 'status': 'waiting_retry'},
            ]);
        await sut.loadPage();
        await Future<void>.delayed(Duration.zero);
        final tiles = loadedTiles(sut.currentState);
        expect(tiles[0].description, contains('Entre novamente'));
        expect(tiles[0].uploadStatus, TileUploadStatus.actionRequired);
        expect(tiles[1].description, contains('Nova tentativa'));
      });
      test('emits server audios when there are no pending uploads', () async {
        // act
        await sut.loadPage();

        // assert
        final tiles = loadedTiles(sut.currentState);
        // fixture has 2 audios, no pending uploads were stubbed
        expect(tiles, hasLength(2));
        expect(tiles.every((t) => t.uploadStatus == null), isTrue);
      });

      test('keeps access instructions but does not repeat the play hint',
          () async {
        await sut.loadPage();
        final tiles = loadedTiles(sut.currentState);
        expect(
            tiles
                .where((t) => t.audio.canPlay)
                .every((t) => t.description.isEmpty),
            isTrue);
        expect(
            tiles
                .where((t) => !t.audio.canPlay)
                .every((t) => t.description.isNotEmpty),
            isTrue);
      });

      test('emits an error state when the fetch fails', () async {
        // arrange
        when(() => audiosRepository.fetch())
            .thenAnswer((_) async => left(ServerFailure()));

        // act
        await sut.loadPage();

        // assert
        final isError = sut.currentState.when(
          initial: () => false,
          loaded: (_, __) => false,
          error: (_) => true,
        );
        expect(isError, isTrue);
      });

      test(
        'prepends optimistic tiles for pending uploads before server audios',
        () async {
          // arrange
          when(() => audioSyncManager.pendingUploads()).thenAnswer(
            (_) async => [
              {'taskId': 'running.aac', 'status': 'running', 'progress': '42'},
              {
                'taskId': 'waiting.aac',
                'status': 'enqueued',
                'progress': '0',
              },
            ],
          );

          // act
          await sut.loadPage();

          // assert
          final tiles = loadedTiles(sut.currentState);
          // 2 optimistic + 2 server tiles, optimistic first
          expect(tiles, hasLength(4));

          final uploading = tiles[0];
          expect(uploading.uploadStatus, TileUploadStatus.uploading);
          expect(uploading.audio.createdAt, isNull);
          expect(uploading.uploadProgress, 42);
          expect(uploading.description, contains('Enviando'));
          expect(uploading.description, contains('42%'));

          final waiting = tiles[1];
          expect(waiting.uploadStatus, TileUploadStatus.waitingNetwork);
          expect(waiting.description, contains('Aguardando rede'));

          // server tiles keep their normal (non-upload) state
          expect(tiles[2].uploadStatus, isNull);
          expect(tiles[3].uploadStatus, isNull);
        },
      );
    });

    group('listen', () {
      test('playing a downloadable audio starts the player and flips state',
          () async {
        // arrange — the fixture's first audio has download_granted=1 (canPlay).
        await sut.loadPage();
        final tiles = loadedTiles(sut.currentState);
        final playable = tiles.firstWhere((t) => t.audio.canPlay);

        when(
          () => audioPlayServices.start(
            any(),
            onFinished: any(named: 'onFinished'),
          ),
        ).thenAnswer((_) async => right(playable.audio));

        // act — tap the play button on a playable tile (callback is void)
        playable.onPlayAudio(playable.audio);
        await untilCalled(
          () => audioPlayServices.start(
            any(),
            onFinished: any(named: 'onFinished'),
          ),
        );
        await Future<void>.delayed(Duration.zero); // let the fold settle state

        // assert — player invoked and state reflects playback
        verify(
          () => audioPlayServices.start(
            playable.audio,
            onFinished: any(named: 'onFinished'),
          ),
        ).called(1);

        final playingId = sut.playingAudioState.when(
          none: () => null,
          playing: (audio) => audio.id,
        );
        expect(playingId, playable.audio.id);
      });

      test('tapping a not-yet-granted audio requests access instead of playing',
          () async {
        // arrange — an audio that is neither playable nor already requested
        await sut.loadPage();
        final anyTile = loadedTiles(sut.currentState).first;
        final lockedAudio = AudioEntity(
          id: 'locked',
          audioDuration: '0m10s',
          createdAt: DateTime(2024, 1, 1),
          canPlay: false,
          isRequested: false,
          isRequestGranted: false,
        );

        when(() => audiosRepository.requestAccess(any())).thenAnswer(
          (_) async => right(const ValidField(message: 'Solicitação enviada')),
        );

        // act — reuse a real tile's play callback with the locked audio
        anyTile.onPlayAudio(lockedAudio);
        await untilCalled(() => audiosRepository.requestAccess(any()));

        // assert — goes through request-access, never starts the player
        verify(() => audiosRepository.requestAccess(lockedAudio)).called(1);
        verifyNever(
          () => audioPlayServices.start(
            any(),
            onFinished: any(named: 'onFinished'),
          ),
        );
      });
    });
  });
}
