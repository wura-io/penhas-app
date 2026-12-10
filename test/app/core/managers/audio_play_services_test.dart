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

class _Directory extends Mock implements Directory {}

class _File extends Mock implements File {}

class _RandomAccessFile extends Mock implements RandomAccessFile {}

void main() {
  test('staging cleanup continues if its second existence probe fails',
      () async {
    final failed = _Directory();
    final healthy = _Directory();
    var probes = 0;
    when(() => failed.exists()).thenAnswer((_) async {
      if (++probes == 1) return true;
      throw const FileSystemException('probe unavailable');
    });
    when(() => failed.delete(recursive: true))
        .thenThrow(const FileSystemException('directory busy'));
    when(() => healthy.exists()).thenAnswer((_) async => true);
    when(() => healthy.delete(recursive: true))
        .thenAnswer((_) async => healthy);
    final staged = <Directory>{failed, healthy};

    for (final directory in staged.toList()) {
      await cleanupPlaybackStagingDirectory(directory, staged);
    }

    expect(staged, contains(failed));
    expect(staged, isNot(contains(healthy)));
    verify(() => healthy.delete(recursive: true)).called(1);
  });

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
    when(() => nativePlayer.processingState).thenReturn(ProcessingState.ready);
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

  test('obsolete B stop cannot clear C completion callback', () async {
    AudioEntity recording(String id) => AudioEntity(
        id: id,
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final second = recording('B');
    final third = recording('C');
    when(() => sync.cache(second)).thenAnswer((_) async => right(cached));
    when(() => sync.cache(third)).thenAnswer((_) async => right(cached));
    final stoppingB = Completer<void>();
    final releaseB = Completer<void>();
    var stopCount = 0;
    when(() => nativePlayer.stop()).thenAnswer((_) {
      if (++stopCount == 2) {
        stoppingB.complete();
        return releaseB.future;
      }
      return Future.value();
    });
    final playbackC = Completer<void>();
    var playCount = 0;
    when(() => nativePlayer.play()).thenAnswer(
        (_) => ++playCount == 1 ? completion.future : playbackC.future);
    await player.start(audio);

    final loadingB = player.start(second);
    await stoppingB.future.timeout(const Duration(seconds: 1));
    final pausingA = player.pause();
    var finishedC = 0;
    final loadingC = player.start(third, onFinished: () => finishedC++);
    releaseB.complete();
    await expectLater(pausingA, throwsA(isA<PlaybackSourceLostFailure>()));
    expect((await loadingB).isLeft(), isTrue);
    expect((await loadingC).isRight(), isTrue);
    playbackC.complete();
    await Future<void>.delayed(Duration.zero);

    expect(finishedC, 1);
  });

  test('dispose interrupts an unresolved native source installation', () async {
    final installing = Completer<Duration?>();
    final started = Completer<void>();
    when(() => nativePlayer.setFilePath(any())).thenAnswer((_) {
      started.complete();
      return installing.future;
    });
    when(() => nativePlayer.dispose()).thenAnswer((_) async {
      if (!installing.isCompleted) {
        installing.completeError(StateError('interrupted by disposal'));
      }
    });

    final loading = player.start(audio);
    await started.future.timeout(const Duration(seconds: 1));
    final disposing = player.dispose();
    try {
      await expectLater(
          disposing.timeout(const Duration(milliseconds: 200)), completes);
    } finally {
      if (!installing.isCompleted) {
        installing.completeError(StateError('interrupted during test cleanup'));
      }
      await disposing;
    }
    expect((await loading).isLeft(), isTrue);
    verify(() => nativePlayer.dispose()).called(1);
  });

  test('disposal sweeps the staging copy while file preparation is pending',
      () async {
    final source = _File();
    final handle = _RandomAccessFile();
    final parent = _Directory();
    final staging = _Directory();
    final copying = Completer<void>();
    final copied = Completer<File>();
    var exists = true;
    when(() => sync.cache(audio)).thenAnswer((_) async => right(source));
    when(() => source.open()).thenAnswer((_) async => handle);
    when(() => handle.read(12)).thenAnswer((_) => cached.readAsBytes());
    when(() => handle.close()).thenAnswer((_) async {});
    when(() => source.parent).thenReturn(parent);
    when(() => parent.createTemp(any())).thenAnswer((_) async => staging);
    when(() => staging.path).thenReturn('${directory.path}/playback-copy');
    when(() => source.copy(any())).thenAnswer((_) {
      copying.complete();
      return copied.future;
    });
    when(() => staging.exists()).thenAnswer((_) async => exists);
    when(() => staging.delete(recursive: true)).thenAnswer((_) async {
      exists = false;
      return staging;
    });

    final loading = player.start(audio);
    await copying.future.timeout(const Duration(seconds: 1));
    try {
      await player.dispose().timeout(const Duration(milliseconds: 200));
      expect(exists, isFalse);
      exists = true; // A late copy can recreate the folder after disposal.
    } finally {
      copied.complete(source);
      expect((await loading).isLeft(), isTrue);
    }
    expect(exists, isFalse);
    verifyNever(() => nativePlayer.setFilePath(any()));
  });

  test('late second copy is cleaned even behind a blocked native install',
      () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final installing = Completer<Duration?>();
    final installStarted = Completer<void>();
    when(() => nativePlayer.setFilePath(any())).thenAnswer((_) {
      installStarted.complete();
      return installing.future;
    });
    final source = _File();
    final handle = _RandomAccessFile();
    final parent = _Directory();
    final staged = _Directory();
    final copyStarted = Completer<void>();
    final copied = Completer<File>();
    var exists = true;
    when(() => sync.cache(other)).thenAnswer((_) async => right(source));
    when(() => source.open()).thenAnswer((_) async => handle);
    when(() => handle.read(12)).thenAnswer((_) => cached.readAsBytes());
    when(() => handle.close()).thenAnswer((_) async {});
    when(() => source.parent).thenReturn(parent);
    when(() => parent.createTemp(any())).thenAnswer((_) async => staged);
    when(() => staged.path).thenReturn('${directory.path}/late-copy');
    when(() => source.copy(any())).thenAnswer((_) {
      copyStarted.complete();
      return copied.future;
    });
    when(() => staged.exists()).thenAnswer((_) async => exists);
    when(() => staged.delete(recursive: true)).thenAnswer((_) async {
      exists = false;
      return staged;
    });

    final first = player.start(audio);
    await installStarted.future;
    final second = player.start(other);
    await copyStarted.future;
    await player.dispose();
    expect(exists, isFalse);
    exists = true; // The in-flight copy recreates the directory.
    copied.complete(source);
    try {
      expect((await second.timeout(const Duration(milliseconds: 200))).isLeft(),
          isTrue);
      expect(exists, isFalse);
      expect((await first.timeout(const Duration(milliseconds: 200))).isLeft(),
          isTrue);
    } finally {
      installing.completeError(StateError('installation canceled'));
    }
    verify(() => nativePlayer.setFilePath(any())).called(1);
  });

  test('a second dispose retries a staging deletion still failing on exit',
      () async {
    final source = _File();
    final handle = _RandomAccessFile();
    final parent = _Directory();
    final staged = _Directory();
    var exists = true;
    var deletes = 0;
    when(() => sync.cache(audio)).thenAnswer((_) async => right(source));
    when(() => source.open()).thenAnswer((_) async => handle);
    when(() => handle.read(12)).thenAnswer((_) => cached.readAsBytes());
    when(() => handle.close()).thenAnswer((_) async {});
    when(() => source.parent).thenReturn(parent);
    when(() => parent.createTemp(any())).thenAnswer((_) async => staged);
    when(() => staged.path).thenReturn('${directory.path}/transient-copy');
    when(() => source.copy(any())).thenAnswer((_) async => cached);
    when(() => staged.exists()).thenAnswer((_) async => exists);
    when(() => staged.delete(recursive: true)).thenAnswer((_) async {
      if (++deletes <= 2) {
        throw const FileSystemException('temporary directory busy');
      }
      exists = false;
      return staged;
    });

    expect((await player.start(audio)).isRight(), isTrue);
    await player.dispose();
    expect(exists, isTrue);
    await player.dispose();
    expect(exists, isFalse);
    expect(deletes, 3);
    verify(() => nativePlayer.dispose()).called(1);
  });

  test('dispose retries a transient staging deletion before returning',
      () async {
    final source = _File();
    final handle = _RandomAccessFile();
    final parent = _Directory();
    final staged = _Directory();
    var exists = true;
    var deletes = 0;
    when(() => sync.cache(audio)).thenAnswer((_) async => right(source));
    when(() => source.open()).thenAnswer((_) async => handle);
    when(() => handle.read(12)).thenAnswer((_) => cached.readAsBytes());
    when(() => handle.close()).thenAnswer((_) async {});
    when(() => source.parent).thenReturn(parent);
    when(() => parent.createTemp(any())).thenAnswer((_) async => staged);
    when(() => staged.path).thenReturn('${directory.path}/retry-on-exit');
    when(() => source.copy(any())).thenAnswer((_) async => cached);
    when(() => staged.exists()).thenAnswer((_) async => exists);
    when(() => staged.delete(recursive: true)).thenAnswer((_) async {
      if (++deletes == 1) {
        throw const FileSystemException('temporary directory busy');
      }
      exists = false;
      return staged;
    });

    expect((await player.start(audio)).isRight(), isTrue);
    await player.dispose();
    expect(exists, isFalse);
    expect(deletes, 2);
    verify(() => nativePlayer.dispose()).called(1);
  });

  test('installed copy remains until native disposal confirms release',
      () async {
    final installing = Completer<Duration?>();
    final installStarted = Completer<void>();
    final nativeDisposal = Completer<void>();
    when(() => nativePlayer.setFilePath(any())).thenAnswer((_) {
      installStarted.complete();
      return installing.future;
    });
    when(() => nativePlayer.dispose()).thenAnswer((_) => nativeDisposal.future);

    final loading = player.start(audio);
    await installStarted.future;
    final staged = File(verify(() => nativePlayer.setFilePath(captureAny()))
            .captured
            .single as String)
        .parent;
    final disposing = player.dispose();
    try {
      expect(
          (await loading.timeout(const Duration(milliseconds: 200))).isLeft(),
          isTrue);
      installing.complete(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      expect(await staged.exists(), isTrue);
    } finally {
      nativeDisposal.complete();
      await disposing;
    }
    expect(await staged.exists(), isFalse);
  });

  test('queued playback controls cancel before pending installation settles',
      () async {
    final installing = Completer<Duration?>();
    final installStarted = Completer<void>();
    when(() => nativePlayer.setFilePath(any())).thenAnswer((_) {
      installStarted.complete();
      return installing.future;
    });
    final loading = player.start(audio);
    await installStarted.future;
    final pausing =
        expectLater(player.pause(), throwsA(isA<PlaybackSourceLostFailure>()));
    final resuming =
        expectLater(player.resume(), throwsA(isA<PlaybackSourceLostFailure>()));

    await player.dispose();
    try {
      await pausing.timeout(const Duration(milliseconds: 200));
      await resuming.timeout(const Duration(milliseconds: 200));
      expect(
          (await loading.timeout(const Duration(milliseconds: 200))).isLeft(),
          isTrue);
    } finally {
      installing.completeError(StateError('late native cancellation'));
    }
  });

  test('preparation cleanup does not wait for native disposal', () async {
    final source = _File();
    final handle = _RandomAccessFile();
    final parent = _Directory();
    final staged = _Directory();
    final copying = Completer<void>();
    final copied = Completer<File>();
    final nativeDisposal = Completer<void>();
    var exists = true;
    when(() => sync.cache(audio)).thenAnswer((_) async => right(source));
    when(() => source.open()).thenAnswer((_) async => handle);
    when(() => handle.read(12)).thenAnswer((_) => cached.readAsBytes());
    when(() => handle.close()).thenAnswer((_) async {});
    when(() => source.parent).thenReturn(parent);
    when(() => parent.createTemp(any())).thenAnswer((_) async => staged);
    when(() => staged.path).thenReturn('${directory.path}/in-progress');
    when(() => source.copy(any())).thenAnswer((_) {
      copying.complete();
      return copied.future;
    });
    when(() => staged.exists()).thenAnswer((_) async => exists);
    when(() => staged.delete(recursive: true)).thenAnswer((_) async {
      exists = false;
      return staged;
    });
    when(() => nativePlayer.dispose()).thenAnswer((_) => nativeDisposal.future);

    final loading = player.start(audio);
    await copying.future;
    final disposing = player.dispose();
    try {
      await untilCalled(() => nativePlayer.dispose());
      expect(exists, isFalse);
    } finally {
      nativeDisposal.complete();
      await disposing;
      copied.complete(source);
      expect((await loading).isLeft(), isTrue);
    }
  });

  for (final fails in [false, true]) {
    test(
        'dispose ${fails ? 'fails promptly' : 'finishes promptly'} even if native installation stays pending',
        () async {
      final installing = Completer<Duration?>();
      final started = Completer<void>();
      var disposeCalls = 0;
      when(() => nativePlayer.setFilePath(any())).thenAnswer((_) {
        started.complete();
        return installing.future;
      });
      when(() => nativePlayer.dispose()).thenAnswer((_) async {
        if (fails && ++disposeCalls == 1) {
          throw StateError('native dispose failed');
        }
      });

      final loading = player.start(audio);
      await started.future.timeout(const Duration(seconds: 1));
      final staged = File(verify(() => nativePlayer.setFilePath(captureAny()))
              .captured
              .single as String)
          .parent;
      final disposing = player.dispose();
      try {
        if (fails) {
          await expectLater(
              disposing.timeout(const Duration(milliseconds: 200)),
              throwsStateError);
        } else {
          await expectLater(
              disposing.timeout(const Duration(milliseconds: 200)), completes);
        }
        expect(
            (await loading.timeout(const Duration(milliseconds: 200))).isLeft(),
            isTrue);
        expect(await staged.exists(), fails);
      } finally {
        installing.completeError(StateError('installation canceled'));
        await loading;
        await disposing.then<void>((_) {}, onError: (Object _) {});
      }
      if (fails) await player.dispose();
      verify(() => nativePlayer.stop()).called(1);
      expect(await staged.exists(), isFalse);
    });
  }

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

  test('successful pause reports an earlier playback error', () async {
    var finished = 0;
    final pausing = Completer<void>();
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);
    await player.start(audio, onFinished: () => finished++);
    final paused = player.pause();
    await untilCalled(() => nativePlayer.pause());
    completion.completeError(StateError('decoder failed'));
    await Future<void>.delayed(Duration.zero);
    pausing.complete();
    await paused;
    expect(finished, 1);
  });

  test('natural completion during pause reports the finished source', () async {
    var finished = 0;
    final pausing = Completer<void>();
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);
    await player.start(audio, onFinished: () => finished++);
    final paused = player.pause();
    await untilCalled(() => nativePlayer.pause());
    when(() => nativePlayer.processingState)
        .thenReturn(ProcessingState.completed);
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    pausing.complete();
    await paused;
    expect(finished, 1);
  });

  test('completed player reports finish even if play future resolves later',
      () async {
    var finished = 0;
    final pausing = Completer<void>();
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);
    await player.start(audio, onFinished: () => finished++);
    final paused = player.pause();
    await untilCalled(() => nativePlayer.pause());
    when(() => nativePlayer.processingState)
        .thenReturn(ProcessingState.completed);
    pausing.complete();
    await paused;
    expect(finished, 1);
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
    verify(() => nativePlayer.stop()).called(3);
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

  test('failed pause delivers play rejection observed during pause', () async {
    final pausing = Completer<void>();
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    final pause = expectLater(player.pause(), throwsStateError);
    completion.completeError(StateError('play rejected'));
    await Future<void>.delayed(Duration.zero);
    pausing.completeError(StateError('pause rejected'));

    await pause;
    expect(finished, 1);
  });

  test('failed stop delivers play rejection observed during replacement',
      () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(other)).thenAnswer((_) async => right(cached));
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    final stopStarted = Completer<void>();
    final stopping = Completer<void>();
    when(() => nativePlayer.stop()).thenAnswer((_) {
      stopStarted.complete();
      return stopping.future;
    });
    final replacement = player.start(other);
    await stopStarted.future;
    completion.completeError(StateError('play rejected'));
    await Future<void>.delayed(Duration.zero);
    stopping.completeError(StateError('stop rejected'));
    expect((await replacement).isLeft(), isTrue);
    expect(finished, 1);
  });

  test('failed stop then failed pause leave A completion attached', () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(other)).thenAnswer((_) async => right(cached));
    var finished = 0;
    await player.start(audio, onFinished: () => finished++);
    final stopping = Completer<void>();
    final stopStarted = Completer<void>();
    final pausing = Completer<void>();
    when(() => nativePlayer.stop()).thenAnswer((_) {
      stopStarted.complete();
      return stopping.future;
    });
    when(() => nativePlayer.pause()).thenAnswer((_) => pausing.future);

    final replacement = player.start(other);
    await stopStarted.future;
    final pause = player.pause();
    stopping.completeError(StateError('stop did not change A'));
    expect((await replacement).isLeft(), isTrue);
    pausing.completeError(StateError('pause did not change A'));
    await expectLater(pause, throwsStateError);
    completion.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 1);
  });

  test('obsolete B stop cannot clear the completion callback of C', () async {
    final b = AudioEntity(
        id: 'B',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    final c = AudioEntity(
        id: 'C',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(b)).thenAnswer((_) async => right(cached));
    when(() => sync.cache(c)).thenAnswer((_) async => right(cached));
    await player.start(audio);
    final stoppingB = Completer<void>();
    final stopBStarted = Completer<void>();
    final cInstalled = Completer<void>();
    var stops = 0;
    when(() => nativePlayer.stop()).thenAnswer((_) {
      if (++stops == 1) {
        stopBStarted.complete();
        return stoppingB.future;
      }
      return Future<void>.value();
    });
    when(() => nativePlayer.setFilePath(any())).thenAnswer((_) async {
      if (!cInstalled.isCompleted) cInstalled.complete();
      return const Duration(seconds: 1);
    });
    final cFinished = Completer<void>();
    when(() => nativePlayer.play()).thenAnswer((_) => cFinished.future);
    var finished = 0;
    final replacingB = player.start(b);
    await stopBStarted.future;
    final replacingC = player.start(c, onFinished: () => finished++);
    await Future.any([
      cInstalled.future,
      Future<void>.delayed(const Duration(milliseconds: 100)),
    ]);
    await Future<void>.delayed(Duration.zero);
    stoppingB.complete();
    expect((await replacingB).isLeft(), isTrue);
    expect((await replacingC).isRight(), isTrue);
    cFinished.complete();
    await Future<void>.delayed(Duration.zero);
    expect(finished, 1);
  });

  test('resume cannot play B while B replaces a paused A', () async {
    final other = AudioEntity(
        id: 'other',
        audioDuration: '1s',
        createdAt: DateTime(2026),
        canPlay: true,
        isRequested: false,
        isRequestGranted: false);
    when(() => sync.cache(other)).thenAnswer((_) async => right(cached));
    when(() => nativePlayer.pause()).thenAnswer((_) async {
      completion.complete();
    });
    await player.start(audio);
    await player.pause();
    final installing = Completer<Duration?>();
    final installStarted = Completer<void>();
    String? replacementPath;
    when(() => nativePlayer.setFilePath(any())).thenAnswer((invocation) {
      replacementPath = invocation.positionalArguments.first as String;
      installStarted.complete();
      return installing.future;
    });
    final cleanupStop = Completer<void>();
    final cleanupStarted = Completer<void>();
    var stops = 0;
    when(() => nativePlayer.stop()).thenAnswer((_) {
      if (++stops == 2) {
        cleanupStarted.complete();
        return cleanupStop.future;
      }
      return Future<void>.value();
    });

    final replacement = player.start(other);
    await installStarted.future;
    final resume =
        expectLater(player.resume(), throwsA(isA<PlaybackSourceLostFailure>()));
    installing.complete(const Duration(seconds: 1));
    await cleanupStarted.future;
    expect(await File(replacementPath!).exists(), isTrue);
    cleanupStop.complete();
    final result = await replacement;
    result.fold((failure) => expect(failure, isA<PlaybackSourceLostFailure>()),
        (_) => fail('B should have been canceled'));
    await resume;
    expect(await File(replacementPath!).exists(), isFalse);
    verify(() => nativePlayer.play()).called(1);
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
