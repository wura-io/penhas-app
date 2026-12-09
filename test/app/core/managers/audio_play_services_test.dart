import 'dart:async';
import 'dart:io';

import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/audio_play_services.dart';
import 'package:penhas/app/core/managers/audio_sync_manager.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';

class _Sync extends Mock implements IAudioSyncManager {}

class _Player extends Mock implements AudioPlayer {}

void main() {
  final audio = AudioEntity(
      id: 'audio',
      audioDuration: '1s',
      createdAt: DateTime(2026),
      canPlay: true,
      isRequested: false,
      isRequestGranted: false);
  late _Sync sync;
  late _Player nativePlayer;
  late AudioPlayServices player;
  late Directory directory;
  late File cached;
  late Completer<void> completion;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('penhas-playback-test');
    cached = await File('${directory.path}/audio.cached')
        .writeAsBytes([0xff, 0xf1, 0, 0]);
    sync = _Sync();
    nativePlayer = _Player();
    completion = Completer<void>();
    when(() => sync.cache(audio)).thenAnswer((_) async => right(cached));
    when(() => nativePlayer.stop()).thenAnswer((_) async {});
    when(() => nativePlayer.dispose()).thenAnswer((_) async {});
    when(() => nativePlayer.setFilePath(any()))
        .thenAnswer((_) async => const Duration(seconds: 1));
    when(() => nativePlayer.play()).thenAnswer((_) => completion.future);
    player = AudioPlayServices(audioSyncManager: sync, player: nativePlayer);
  });
  tearDown(() async {
    await player.dispose();
    await directory.delete(recursive: true);
  });

  test('reports decoder failure instead of playing success and retains cache',
      () async {
    when(() => nativePlayer.setFilePath(any()))
        .thenThrow(Exception('Invalid audio'));
    expect((await player.start(audio)).isLeft(), isTrue);
    verifyNever(() => nativePlayer.play());
    expect(await cached.readAsBytes(), [0xff, 0xf1, 0, 0]);
    expect(await directory.list().length, 1);
  });

  test('cache failure does not start playback', () async {
    when(() => sync.cache(audio))
        .thenAnswer((_) async => left(FileSystemFailure()));
    expect((await player.start(audio)).isLeft(), isTrue);
    verifyNever(() => nativePlayer.play());
  });

  test('cache failure for B preserves natural completion of playing A',
      () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(other))
        .thenAnswer((_) async => left(FileSystemFailure()));
    var finished = 0;
    expect((await player.start(audio, onFinished: () => finished++)).isRight(),
        isTrue);
    expect((await player.start(other)).isLeft(), isTrue);

    completion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 1);
  });

  test('failed pause leaves the natural completion callback active', () async {
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    when(() => nativePlayer.pause())
        .thenThrow(StateError('player kept playing'));

    await expectLater(player.pause(), throwsStateError);
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 1);
  });

  test('pausing A cancels a replacement still waiting for B cache', () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final loading = Completer<Either<Failure, File>>();
    when(() => sync.cache(other)).thenAnswer((_) => loading.future);
    when(() => nativePlayer.pause()).thenAnswer((_) async {});

    await player.start(audio);
    final replacement = player.start(other);
    await player.pause();
    loading.complete(right(cached));

    expect((await replacement).isLeft(), isTrue);
    verify(() => nativePlayer.setFilePath(any())).called(1);
    verify(() => nativePlayer.pause()).called(1);
  });

  test('resuming paused A cancels a replacement still waiting for B cache',
      () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final loading = Completer<Either<Failure, File>>();
    when(() => sync.cache(other)).thenAnswer((_) => loading.future);
    when(() => nativePlayer.pause()).thenAnswer((_) async {
      completion.complete();
    });
    await player.start(audio);
    await player.pause();
    final replacement = player.start(other);
    final resumed = Completer<void>();
    when(() => nativePlayer.play()).thenAnswer((_) => resumed.future);
    await player.resume();
    loading.complete(right(cached));

    expect((await replacement).isLeft(), isTrue);
    verify(() => nativePlayer.setFilePath(any())).called(1);
    resumed.complete();
  });

  test('decoder failure after stopping A reports loss of the old source',
      () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(other)).thenAnswer((_) async => right(cached));
    await player.start(audio);
    when(() => nativePlayer.setFilePath(any()))
        .thenThrow(StateError('B cannot be decoded'));

    final result = await player.start(other);
    result.fold(
      (failure) => expect(failure, isA<PlaybackSourceLostFailure>()),
      (_) => fail('B should not play'),
    );
    verify(() => nativePlayer.stop()).called(2);
  });

  test('failed pause delivers completion observed while pause was pending',
      () async {
    final pausing = Completer<void>();
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    final pause = player.pause();
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    pausing.completeError(StateError('pause failed'));

    await expectLater(pause, throwsStateError);
    expect(finished, 1);
  });

  test('pause keeps the source and only finishing resumed playback notifies',
      () async {
    var finished = 0;
    when(() => nativePlayer.pause()).thenAnswer((_) async {
      completion.complete();
    });
    expect((await player.start(audio, onFinished: () => finished++)).isRight(),
        isTrue);
    await player.pause();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 0);

    final resumed = Completer<void>();
    when(() => nativePlayer.play()).thenAnswer((_) => resumed.future);
    await player.resume();
    verify(() => nativePlayer.pause()).called(1);
    verify(() => nativePlayer.setFilePath(any())).called(1);
    verify(() => nativePlayer.play()).called(2);
    resumed.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 1);
  });

  test('asynchronous resume rejection is not reported as natural completion',
      () async {
    when(() => nativePlayer.pause()).thenAnswer((_) async {
      completion.complete();
    });
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    await player.pause();
    final resumed = Completer<void>();
    when(() => nativePlayer.play()).thenAnswer((_) => resumed.future);

    Object? playbackError;
    await player.resume(onError: (error) => playbackError = error);
    resumed.completeError(StateError('decoder rejected resume'));
    await Future<void>.delayed(Duration.zero);

    expect(finished, 0);
    expect(playbackError, isA<StateError>());
  });

  test('switching audio ignores completion of the previous source', () async {
    final nextAudio = AudioEntity(
        id: 'second',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final nextCompletion = Completer<void>();
    when(() => sync.cache(nextAudio)).thenAnswer((_) async => right(cached));
    var firstFinished = 0;
    var secondFinished = 0;

    await player.start(audio, onFinished: () => firstFinished++);
    when(() => nativePlayer.play()).thenAnswer((_) => nextCompletion.future);
    await player.start(nextAudio, onFinished: () => secondFinished++);
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(firstFinished, 0);
    nextCompletion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(secondFinished, 1);
  });

  for (final fixture in {
    'aac': [0xff, 0xf1, 0, 0],
    'm4a': [0, 0, 0, 20, ...'ftyp'.codeUnits, 0, 0, 0, 0],
    'wav': [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WAVE'.codeUnits],
  }.entries) {
    test(
        'uses ${fixture.key} suffix for extensionless cache and releases only copy',
        () async {
      await cached.writeAsBytes(fixture.value);
      var finished = false;
      expect(
          (await player.start(audio, onFinished: () => finished = true))
              .isRight(),
          isTrue);
      final path = verify(() => nativePlayer.setFilePath(captureAny()))
          .captured
          .single as String;
      expect(path, endsWith('.${fixture.key}'));
      expect(await File(path).readAsBytes(), fixture.value);
      expect(finished, isFalse);
      completion.complete();
      await Future<void>.delayed(Duration.zero);
      expect(finished, isTrue);
      await player.dispose();
      expect(await File(path).exists(), isFalse);
      expect(await cached.readAsBytes(), fixture.value);
    });
  }

  test(
      'dispose suppresses delayed completion and cannot restart disposed player',
      () async {
    var finished = false;
    await player.start(audio, onFinished: () => finished = true);
    await player.dispose();
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    expect((await player.start(audio)).isLeft(), isTrue);
    verify(() => nativePlayer.dispose()).called(1);
  });
}
