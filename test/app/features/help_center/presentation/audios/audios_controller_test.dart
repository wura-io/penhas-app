import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/entities/valid_fiel.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/audio_play_services.dart';
import 'package:penhas/app/core/managers/audio_sync_manager.dart';
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/data/repositories/audios_repository.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_play_tile_entity.dart';
import 'package:penhas/app/features/help_center/domain/states/audio_playing.dart';
import 'package:penhas/app/features/help_center/domain/states/audios_state.dart';
import 'package:penhas/app/features/help_center/presentation/audios/audios_controller.dart';

import '../../../../../utils/json_util.dart';

class MockAudiosRepository extends Mock implements IAudiosRepository {}

class MockAudioPlayServices extends Mock implements IAudioPlayServices {}

class MockAudioSyncManager extends Mock implements IAudioSyncManager {}

class AudioEntityFake extends Fake implements AudioEntity {}

void main() {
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

    group('loadPage', () {
      test('late older fetch cannot undo a newer server confirmation',
          () async {
        final first = (jsonData['rows'] as List).first as Map<String, dynamic>;
        final meta = first['meta'] as Map<String, dynamic>;
        meta['download_granted'] = 0;
        meta['requested_by_user'] = 0;
        final oldResponse = AudioModel.fromJson(jsonData);
        meta['requested_by_user'] = 1;
        final confirmedResponse = AudioModel.fromJson(jsonData);
        final oldFetch = Completer<Either<Failure, AudioModel>>();
        final newFetch = Completer<Either<Failure, AudioModel>>();
        var calls = 0;
        when(() => audiosRepository.fetch()).thenAnswer(
            (_) => ++calls == 1 ? oldFetch.future : newFetch.future);

        final loadingOld = sut.loadPage();
        final loadingNew = sut.loadPage();
        newFetch.complete(right(confirmedResponse));
        await loadingNew;
        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
        oldFetch.complete(right(oldResponse));
        await loadingOld;
        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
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
      test('selecting a different recording replaces a pending download',
          () async {
        await sut.loadPage();
        final first =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final second = AudioEntity(
          id: 'new-recording',
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: true,
          isRequested: false,
          isRequestGranted: false,
        );
        final pending = Completer<Either<Failure, AudioEntity>>();
        when(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).thenAnswer((invocation) {
          final selected = invocation.positionalArguments.first as AudioEntity;
          return selected.id == first.audio.id
              ? pending.future
              : Future.value(right(selected));
        });

        first.onPlayAudio(first.audio);
        await Future<void>.delayed(Duration.zero);
        first.onPlayAudio(second);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.start(second,
            onFinished: any(named: 'onFinished'))).called(1);
        expect(sut.playingAudioState, AudioPlaying.playing(second));
        pending.complete(right(first.audio));
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, AudioPlaying.playing(second));
      });

      test('same tile pauses and resumes, completion resets it', () async {
        await sut.loadPage();
        final playable = loadedTiles(sut.currentState)
            .firstWhere((tile) => tile.audio.canPlay);
        late OnFinished finished;
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((invocation) async {
          finished = invocation.namedArguments[#onFinished] as OnFinished;
          return right(playable.audio);
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {});

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, AudioPlaying.playing(playable.audio));
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, const AudioPlaying.none());
        verify(() => audioPlayServices.pause()).called(1);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, AudioPlaying.playing(playable.audio));
        verify(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .called(1);
        verify(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).called(1);
        finished();
        expect(sut.playingAudioState, const AudioPlaying.none());
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).called(1);
      });

      test('failed replacement keeps paused source resumable', () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final audio = playable.audio;
        final other = AudioEntity(
          id: 'other',
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: true,
          isRequested: false,
          isRequestGranted: false,
        );
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((invocation) async {
          final audio = invocation.positionalArguments.first as AudioEntity;
          return audio.id == other.id
              ? left(FileSystemFailure())
              : right(audio);
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {});

        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(other);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);

        verify(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .called(1);
        verify(() => audioPlayServices.start(audio,
            onFinished: any(named: 'onFinished'))).called(1);
      });

      for (final paused in [false, true]) {
        test('replacement losing ${paused ? 'paused' : 'playing'} A clears A',
            () async {
          await sut.loadPage();
          final playable =
              loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
          final other = AudioEntity(
              id: 'other',
              audioDuration: '1s',
              createdAt: DateTime(2026),
              canPlay: true,
              isRequested: false,
              isRequestGranted: false);
          when(() => audioPlayServices.start(any(),
                  onFinished: any(named: 'onFinished')))
              .thenAnswer((invocation) async {
            final audio = invocation.positionalArguments.first as AudioEntity;
            return audio.id == other.id
                ? left(PlaybackSourceLostFailure())
                : right(audio);
          });
          when(() => audioPlayServices.pause()).thenAnswer((_) async {});
          when(() => audioPlayServices.resume(onError: any(named: 'onError')))
              .thenAnswer((_) async {});

          playable.onPlayAudio(playable.audio);
          await Future<void>.delayed(Duration.zero);
          if (paused) {
            playable.onPlayAudio(playable.audio);
            await Future<void>.delayed(Duration.zero);
          }
          playable.onPlayAudio(other);
          await Future<void>.delayed(Duration.zero);
          expect(sut.playingAudioState, const AudioPlaying.none());
          playable.onPlayAudio(playable.audio);
          await Future<void>.delayed(Duration.zero);
          verify(() => audioPlayServices.start(playable.audio,
              onFinished: any(named: 'onFinished'))).called(2);
          verifyNever(
              () => audioPlayServices.resume(onError: any(named: 'onError')));
        });
      }

      test('pausing A during B loading cancels B without losing A state',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final audio = playable.audio;
        final other = AudioEntity(
          id: 'other',
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: true,
          isRequested: false,
          isRequestGranted: false,
        );
        final loading = Completer<Either<Failure, AudioEntity>>();
        when(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).thenAnswer((invocation) {
          final audio = invocation.positionalArguments.first as AudioEntity;
          return audio.id == other.id
              ? loading.future
              : Future.value(right(audio));
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {});

        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(other);
        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.pause()).called(1);
        expect(sut.playingAudioState, const AudioPlaying.none());
        loading.complete(right(other));
        await Future<void>.delayed(Duration.zero);

        expect(sut.playingAudioState, const AudioPlaying.none());
        playable.onPlayAudio(audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .called(1);
      });

      test('a canceled replacement that already stopped A clears paused A',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final other = AudioEntity(
            id: 'other',
            audioDuration: '1s',
            createdAt: DateTime(2026),
            canPlay: true,
            isRequested: false,
            isRequestGranted: false);
        final replacing = Completer<Either<Failure, AudioEntity>>();
        when(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).thenAnswer((invocation) {
          final audio = invocation.positionalArguments.first as AudioEntity;
          return audio.id == other.id
              ? replacing.future
              : Future.value(right(audio));
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {});

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(other);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        replacing.complete(left(PlaybackSourceLostFailure()));
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);

        verify(() => audioPlayServices.start(playable.audio,
            onFinished: any(named: 'onFinished'))).called(2);
        verifyNever(
            () => audioPlayServices.resume(onError: any(named: 'onError')));
      });

      test('late pause cannot restore A after replacement releases its source',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final other = AudioEntity(
            id: 'other',
            audioDuration: '1s',
            createdAt: DateTime(2026),
            canPlay: true,
            isRequested: false,
            isRequestGranted: false);
        final replacing = Completer<Either<Failure, AudioEntity>>();
        final pausing = Completer<void>();
        when(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished'))).thenAnswer((invocation) {
          final audio = invocation.positionalArguments.first as AudioEntity;
          return audio.id == other.id
              ? replacing.future
              : Future.value(right(audio));
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) => pausing.future);
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {});

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(other);
        playable.onPlayAudio(playable.audio);
        replacing.complete(left(PlaybackSourceLostFailure()));
        await Future<void>.delayed(Duration.zero);
        pausing.complete();
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);

        verify(() => audioPlayServices.start(playable.audio,
            onFinished: any(named: 'onFinished'))).called(2);
        verifyNever(
            () => audioPlayServices.resume(onError: any(named: 'onError')));
      });

      for (final operation in ['pause', 'resume']) {
        test('$operation losing the source forces a new start on next tap',
            () async {
          await sut.loadPage();
          final playable =
              loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
          when(() => audioPlayServices.start(any(),
                  onFinished: any(named: 'onFinished')))
              .thenAnswer((_) async => right(playable.audio));
          when(() => audioPlayServices.pause()).thenAnswer((_) async {
            if (operation == 'pause') throw PlaybackSourceLostFailure();
          });
          when(() => audioPlayServices.resume(onError: any(named: 'onError')))
              .thenAnswer((_) async => throw PlaybackSourceLostFailure());

          playable.onPlayAudio(playable.audio);
          await Future<void>.delayed(Duration.zero);
          if (operation == 'resume') {
            playable.onPlayAudio(playable.audio);
            await Future<void>.delayed(Duration.zero);
          }
          playable.onPlayAudio(playable.audio);
          await Future<void>.delayed(Duration.zero);
          expect(sut.playingAudioState, const AudioPlaying.none());
          playable.onPlayAudio(playable.audio);
          await Future<void>.delayed(Duration.zero);
          verify(() => audioPlayServices.start(playable.audio,
              onFinished: any(named: 'onFinished'))).called(2);
        });
      }

      test('a late pause cannot overwrite a newer source', () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final other = AudioEntity(
            id: 'other',
            audioDuration: '1s',
            createdAt: DateTime(2026),
            canPlay: true,
            isRequested: false,
            isRequestGranted: false);
        final pausing = Completer<void>();
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((invocation) async =>
                right(invocation.positionalArguments.first as AudioEntity));
        when(() => audioPlayServices.pause()).thenAnswer((_) => pausing.future);

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        playable.onPlayAudio(other);
        await Future<void>.delayed(Duration.zero);
        verifyNever(() => audioPlayServices.start(other,
            onFinished: any(named: 'onFinished')));
        pausing.complete();
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(other);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, AudioPlaying.playing(other));
      });

      test('completion during resume is not overwritten by resumed state',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        late OnFinished finished;
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((invocation) async {
          finished = invocation.namedArguments[#onFinished] as OnFinished;
          return right(playable.audio);
        });
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((_) async {
          finished();
        });

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);

        expect(sut.playingAudioState, const AudioPlaying.none());
      });

      test('asynchronous resume error is shown and source can be retried',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((_) async => right(playable.audio));
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        late OnPlaybackError reject;
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((invocation) async {
          reject = invocation.namedArguments[#onError] as OnPlaybackError;
        });

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, AudioPlaying.playing(playable.audio));
        reject(StateError('decoder failed'));

        expect(sut.playingAudioState, const AudioPlaying.none());
        expect(sut.errorMessage, 'Não foi possível retomar o áudio.');
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .called(2);
      });

      test('rejection before resume returns does not publish playing',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((_) async => right(playable.audio));
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});
        when(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .thenAnswer((invocation) async {
          (invocation.namedArguments[#onError]
              as OnPlaybackError)(StateError('rejected'));
        });

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, const AudioPlaying.none());
        expect(sut.errorMessage, 'Não foi possível retomar o áudio.');
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audioPlayServices.resume(onError: any(named: 'onError')))
            .called(2);
      });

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

      test('audio without an event ID never requests access', () async {
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        final invalid = AudioEntity(
          id: null,
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: false,
          isRequested: false,
          isRequestGranted: false,
        );
        when(() => audiosRepository.requestAccess(any()))
            .thenAnswer((_) async => right(const ValidField(message: 'ok')));

        tile.onPlayAudio(invalid);
        await Future<void>.delayed(Duration.zero);
        verifyNever(() => audiosRepository.requestAccess(any()));
      });

      test('granted audio without an event ID cannot start or request access',
          () async {
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        final grantedWithoutId = AudioEntity(
          id: null,
          audioDuration: '1s',
          createdAt: DateTime(2026),
          canPlay: true,
          isRequested: false,
          isRequestGranted: true,
        );

        tile.onPlayAudio(grantedWithoutId);
        await Future<void>.delayed(Duration.zero);
        verifyNever(() => audioPlayServices.start(any(),
            onFinished: any(named: 'onFinished')));
        verifyNever(() => audiosRepository.requestAccess(any()));
        expect(sut.playingAudioState, const AudioPlaying.none());
      });

      test('an access request does not block pausing a playing recording',
          () async {
        await sut.loadPage();
        final playable =
            loadedTiles(sut.currentState).firstWhere((t) => t.audio.canPlay);
        final locked = AudioEntity(
            id: 'locked',
            audioDuration: '1s',
            createdAt: DateTime(2026),
            canPlay: false,
            isRequested: false,
            isRequestGranted: false);
        final access = Completer<Either<Failure, ValidField>>();
        when(() => audiosRepository.requestAccess(locked))
            .thenAnswer((_) => access.future);
        when(() => audioPlayServices.start(any(),
                onFinished: any(named: 'onFinished')))
            .thenAnswer((_) async => right(playable.audio));
        when(() => audioPlayServices.pause()).thenAnswer((_) async {});

        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        playable.onPlayAudio(locked);
        playable.onPlayAudio(playable.audio);
        await Future<void>.delayed(Duration.zero);
        expect(sut.playingAudioState, const AudioPlaying.none());
        verify(() => audioPlayServices.pause()).called(1);
        access.complete(right(const ValidField(message: 'Solicitado')));
        await Future<void>.delayed(Duration.zero);
      });

      test('two taps on a locked recording send only one access request',
          () async {
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        final locked = AudioEntity(
            id: 'locked',
            audioDuration: '1s',
            createdAt: DateTime(2026),
            canPlay: false,
            isRequested: false,
            isRequestGranted: false);
        final access = Completer<Either<Failure, ValidField>>();
        when(() => audiosRepository.requestAccess(locked))
            .thenAnswer((_) => access.future);

        tile.onPlayAudio(locked);
        tile.onPlayAudio(locked);
        await Future<void>.delayed(Duration.zero);
        verify(() => audiosRepository.requestAccess(locked)).called(1);
        access.complete(right(const ValidField(message: 'Solicitado')));
        await Future<void>.delayed(Duration.zero);
      });

      test('successful access request cannot be repeated from a stale tile',
          () async {
        final first = (jsonData['rows'] as List).first as Map<String, dynamic>;
        final meta = first['meta'] as Map<String, dynamic>;
        meta['download_granted'] = 0;
        meta['requested_by_user'] = 0;
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        final locked = tile.audio;
        expect(locked.canPlay, isFalse);
        expect(locked.isRequested, isFalse);
        when(() => audiosRepository.requestAccess(locked)).thenAnswer(
            (_) async => right(const ValidField(message: 'Solicitado')));

        tile.onPlayAudio(locked);
        await Future<void>.delayed(Duration.zero);
        tile.onPlayAudio(locked);
        await Future<void>.delayed(Duration.zero);

        verify(() => audiosRepository.requestAccess(locked)).called(1);
        final updated = loadedTiles(sut.currentState).first.audio;
        expect(updated.isRequested, isTrue);
        expect(loadedTiles(sut.currentState).first.description,
            contains('Aguardando autorização'));
      });

      test('empty successful response confirms access without a message',
          () async {
        final first = (jsonData['rows'] as List).first as Map<String, dynamic>;
        final meta = first['meta'] as Map<String, dynamic>;
        meta['download_granted'] = 0;
        meta['requested_by_user'] = 0;
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        when(() => audiosRepository.requestAccess(any()))
            .thenAnswer((_) async => right(const ValidField()));

        tile.onPlayAudio(tile.audio);
        await Future<void>.delayed(Duration.zero);

        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
        expect(
            sut.actionSheetState
                .maybeWhen(notice: (message) => message, orElse: () => null),
            'Solicitação enviada');
        tile.onPlayAudio(tile.audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audiosRepository.requestAccess(any())).called(1);
      });

      test('pending reload cannot overwrite access requested during lookup',
          () async {
        final first = (jsonData['rows'] as List).first as Map<String, dynamic>;
        final meta = first['meta'] as Map<String, dynamic>;
        meta['download_granted'] = 0;
        meta['requested_by_user'] = 0;
        await sut.loadPage();
        final tile = loadedTiles(sut.currentState).first;
        final pending = Completer<List<Map<String, String>>>();
        final waiting = Completer<void>();
        when(() => audioSyncManager.pendingUploads()).thenAnswer((_) {
          waiting.complete();
          return pending.future;
        });
        when(() => audiosRepository.requestAccess(any()))
            .thenAnswer((_) async => right(const ValidField(message: 'ok')));

        final reloading = sut.loadPage();
        await waiting.future;
        tile.onPlayAudio(tile.audio);
        await Future<void>.delayed(Duration.zero);
        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
        pending.complete([]);
        await reloading;

        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
      });

      test('server-confirmed request releases local marker for later retries',
          () async {
        final first = (jsonData['rows'] as List).first as Map<String, dynamic>;
        final meta = first['meta'] as Map<String, dynamic>;
        meta['download_granted'] = 0;
        meta['requested_by_user'] = 0;
        when(() => audiosRepository.requestAccess(any()))
            .thenAnswer((_) async => right(const ValidField(message: 'ok')));
        await sut.loadPage();
        final initial = loadedTiles(sut.currentState).first;
        initial.onPlayAudio(initial.audio);
        await Future<void>.delayed(Duration.zero);

        meta['requested_by_user'] = 1;
        await sut.loadPage();
        expect(loadedTiles(sut.currentState).first.audio.isRequested, isTrue);
        meta['requested_by_user'] = 0;
        await sut.loadPage();
        final retry = loadedTiles(sut.currentState).first;
        expect(retry.audio.isRequested, isFalse);
        retry.onPlayAudio(retry.audio);
        await Future<void>.delayed(Duration.zero);
        verify(() => audiosRepository.requestAccess(any())).called(2);
      });
    });
  });
}
