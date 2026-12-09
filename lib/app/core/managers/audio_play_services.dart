import 'dart:async';
import 'dart:io';

import 'package:dartz/dartz.dart';
import 'package:just_audio/just_audio.dart';

import '../../features/help_center/domain/entities/audio_entity.dart';
import '../../shared/logger/log.dart';
import '../error/failures.dart';
import 'audio_sync_manager.dart';

typedef OnFinished = void Function();
typedef OnPlaybackError = void Function(Object error);

Future<void> cleanupPlaybackStagingDirectory(
    Directory directory, Set<Directory> staging) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
    staging.remove(directory);
  } catch (error, stack) {
    logError(error, stack);
    try {
      if (!await directory.exists()) staging.remove(directory);
    } catch (probeError, probeStack) {
      logError(probeError, probeStack);
    }
  }
}

abstract class IAudioPlayServices {
  Future<Either<Failure, AudioEntity>> start(
    AudioEntity audio, {
    OnFinished? onFinished,
  });
  Future<void> pause();
  Future<void> resume({OnPlaybackError? onError});
  Future<void> dispose();
}

class AudioPlayServices implements IAudioPlayServices {
  AudioPlayServices(
      {required IAudioSyncManager audioSyncManager, AudioPlayer? player})
      : _audioSyncManager = audioSyncManager,
        _player = player ?? AudioPlayer();

  final IAudioSyncManager _audioSyncManager;
  final AudioPlayer _player;
  final _staging = <Directory>{};
  final _preparing = <Directory>{};
  final _disposedSignal = Completer<void>();
  Future<void> _nativeTail = Future<void>.value();
  Future<void>? _disposing;
  bool _nativeReleased = false;
  String? _installedAudioId;
  int _generation = 0;
  int _loadGeneration = 0;
  int? _pausingGeneration;
  bool _finishedWhilePausing = false;
  void Function()? _errorDuringPause;
  int? _stoppingGeneration;
  bool _finishedWhileStopping = false;
  void Function()? _errorDuringStop;
  bool _disposed = false;
  OnFinished? _onFinished;

  Future<T> _withPlayer<T>(Future<T> Function() action) {
    final result = _nativeTail.then((_) => action());
    _nativeTail =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return Future.any<T>([
      result,
      _disposedSignal.future.then<T>((_) => throw PlaybackSourceLostFailure()),
    ]);
  }

  @override
  Future<Either<Failure, AudioEntity>> start(AudioEntity audio,
      {OnFinished? onFinished}) async {
    if (_disposed) return left(FileSystemFailure());
    final loadGeneration = ++_loadGeneration;
    final cached = await _audioSyncManager.cache(audio);
    return cached.fold((failure) => left(failure), (file) async {
      Directory? directory;
      var sourceReleased = false;
      try {
        if (_disposed || loadGeneration != _loadGeneration) {
          return left(FileSystemFailure());
        }
        // Prepare the disposable copy without interrupting the old source.
        final handle = await file.open();
        final List<int> header;
        try {
          header = await handle.read(12);
        } finally {
          await handle.close();
        }
        // iOS selects a decoder by suffix. Historical .aac/.cached files can
        // contain MP4, so give only the disposable playback copy a true suffix.
        final extension = header.length >= 8 &&
                String.fromCharCodes(header.sublist(4, 8)) == 'ftyp'
            ? 'm4a'
            : header.length >= 12 &&
                    String.fromCharCodes(header.sublist(0, 4)) == 'RIFF' &&
                    String.fromCharCodes(header.sublist(8, 12)) == 'WAVE'
                ? 'wav'
                : 'aac';
        directory = await file.parent.createTemp('playback-');
        _preparing.add(directory);
        if (_disposed || loadGeneration != _loadGeneration) {
          return left(FileSystemFailure());
        }
        final copy = await file.copy('${directory.path}/audio.$extension');
        if (_disposed || loadGeneration != _loadGeneration) {
          return left(FileSystemFailure());
        }
        return await _withPlayer<Either<Failure, AudioEntity>>(() async {
          if (_disposed || loadGeneration != _loadGeneration) {
            return left(FileSystemFailure());
          }
          final previousGeneration = _generation;
          _stoppingGeneration = previousGeneration;
          _finishedWhileStopping = false;
          _errorDuringStop = null;
          final generation = ++_generation;
          try {
            await _player.stop();
          } catch (_) {
            if (!_disposed && generation == _generation) {
              _generation = previousGeneration;
              if (_finishedWhileStopping) {
                _onFinished?.call();
              } else {
                _errorDuringStop?.call();
              }
            }
            rethrow;
          } finally {
            if (_stoppingGeneration == previousGeneration) {
              _stoppingGeneration = null;
              _finishedWhileStopping = false;
              _errorDuringStop = null;
            }
          }
          sourceReleased = true;
          _onFinished = null;
          _installedAudioId = null;
          await _clearStaging();
          if (_disposed || loadGeneration != _loadGeneration) {
            return left(PlaybackSourceLostFailure());
          }
          var installing = false;
          Directory? installedDirectory;
          try {
            installing = true;
            _preparing.remove(directory);
            installedDirectory = directory;
            _staging.add(installedDirectory!);
            directory = null; // Disposal owns a path handed to the decoder.
            await _player.setFilePath(copy.path);
            _installedAudioId = audio.id;
            if (_disposed || loadGeneration != _loadGeneration) {
              throw PlaybackSourceLostFailure();
            }
            _onFinished = onFinished;
            _play(generation);
            return right(audio);
          } catch (_) {
            if (_disposed) {
              _installedAudioId = null;
            } else if (installing) {
              try {
                await _player.stop();
                _installedAudioId = null;
                await cleanupPlaybackStagingDirectory(
                    installedDirectory!, _staging);
              } catch (error, stack) {
                logError(error, stack);
                // The decoder may still hold this path; retain it until dispose.
              }
            }
            rethrow;
          }
        });
      } catch (error, stack) {
        logError(error, stack);
        return left(
            sourceReleased ? PlaybackSourceLostFailure() : FileSystemFailure());
      } finally {
        final staged = directory;
        if (staged != null) {
          _preparing.remove(staged);
          _staging.add(staged);
          await cleanupPlaybackStagingDirectory(staged, _staging);
        }
      }
    });
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    ++_loadGeneration;
    final expectedSource = _installedAudioId;
    await _withPlayer<void>(() async {
      if (_disposed ||
          expectedSource == null ||
          _installedAudioId != expectedSource) {
        throw PlaybackSourceLostFailure();
      }
      final previousGeneration = _generation;
      _pausingGeneration = previousGeneration;
      _finishedWhilePausing = false;
      _errorDuringPause = null;
      ++_generation;
      void Function()? pausedError;
      var completedDuringPause = false;
      try {
        await _player.pause();
        pausedError = _errorDuringPause;
        completedDuringPause = _finishedWhilePausing &&
            _player.processingState == ProcessingState.completed;
      } catch (_) {
        if (!_disposed && _generation == previousGeneration + 1) {
          _generation = previousGeneration;
          if (_finishedWhilePausing) {
            _onFinished?.call();
          } else {
            _errorDuringPause?.call();
          }
        }
        rethrow;
      } finally {
        if (_pausingGeneration == previousGeneration) {
          _pausingGeneration = null;
          _finishedWhilePausing = false;
          _errorDuringPause = null;
        }
      }
      if (!_disposed && _generation == previousGeneration + 1) {
        if (pausedError != null) {
          pausedError();
        } else if (completedDuringPause) {
          _onFinished?.call();
        }
      }
    });
  }

  @override
  Future<void> resume({OnPlaybackError? onError}) async {
    if (_disposed) return;
    ++_loadGeneration;
    final expectedSource = _installedAudioId;
    await _withPlayer<void>(() async {
      if (_disposed ||
          expectedSource == null ||
          _installedAudioId != expectedSource) {
        throw PlaybackSourceLostFailure();
      }
      _play(++_generation, onError: onError);
    });
  }

  void _play(int generation, {OnPlaybackError? onError}) {
    unawaited(_player.play().then((_) {
      if (_disposed) return;
      if (generation == _generation) {
        _onFinished?.call();
      } else if (generation == _pausingGeneration) {
        _finishedWhilePausing = true;
      } else if (generation == _stoppingGeneration) {
        _finishedWhileStopping = true;
      }
    }).catchError((Object error, StackTrace stack) {
      logError(error, stack);
      if (_disposed) return;
      void deliverError() {
        if (onError != null) {
          onError(error);
        } else {
          _onFinished?.call();
        }
      }

      if (generation == _generation) {
        deliverError();
      } else if (generation == _pausingGeneration) {
        _errorDuringPause = deliverError;
      } else if (generation == _stoppingGeneration) {
        _errorDuringStop = deliverError;
      }
    }));
  }

  Future<void> _clearStaging() async {
    for (final directory in _staging.toList()) {
      await cleanupPlaybackStagingDirectory(directory, _staging);
    }
  }

  @override
  Future<void> dispose() {
    if (!_disposed) {
      _disposed = true;
      _disposedSignal.complete();
      ++_loadGeneration;
      ++_generation;
      _onFinished = null;
    }
    if (_disposing != null) return _disposing!;
    late final Future<void> tracked;
    tracked = (() async {
      for (final directory in _preparing.toList()) {
        await cleanupPlaybackStagingDirectory(directory, _preparing);
      }
      if (!_nativeReleased) {
        await _player.dispose();
        _nativeReleased = true;
      }
      await _clearStaging();
      if (_staging.isNotEmpty) await _clearStaging();
    })()
        .whenComplete(() {
      if (identical(_disposing, tracked)) _disposing = null;
    });
    _disposing = tracked;
    return tracked;
  }
}
