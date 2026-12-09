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
  int _generation = 0;
  int _loadGeneration = 0;
  int? _pausingGeneration;
  bool _finishedWhilePausing = false;
  int? _stoppingGeneration;
  bool _finishedWhileStopping = false;
  bool _disposed = false;
  OnFinished? _onFinished;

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
        final previousGeneration = _generation;
        _stoppingGeneration = previousGeneration;
        _finishedWhileStopping = false;
        final generation = ++_generation;
        try {
          await _player.stop();
        } catch (_) {
          if (!_disposed && generation == _generation) {
            _generation = previousGeneration;
            if (_finishedWhileStopping) _onFinished?.call();
          }
          rethrow;
        } finally {
          if (_stoppingGeneration == previousGeneration) {
            _stoppingGeneration = null;
            _finishedWhileStopping = false;
          }
        }
        sourceReleased = true;
        _onFinished = null;
        if (_disposed ||
            generation != _generation ||
            loadGeneration != _loadGeneration) {
          return left(PlaybackSourceLostFailure());
        }
        await _clearStaging();
        // iOS selects a decoder by suffix. Historical .aac/.cached files can
        // contain MP4, so give only the disposable playback copy a true suffix.
        final handle = await file.open();
        final List<int> header;
        try {
          header = await handle.read(12);
        } finally {
          await handle.close();
        }
        final extension = header.length >= 8 &&
                String.fromCharCodes(header.sublist(4, 8)) == 'ftyp'
            ? 'm4a'
            : header.length >= 12 &&
                    String.fromCharCodes(header.sublist(0, 4)) == 'RIFF' &&
                    String.fromCharCodes(header.sublist(8, 12)) == 'WAVE'
                ? 'wav'
                : 'aac';
        directory = await file.parent.createTemp('playback-');
        _staging.add(directory);
        final copy = await file.copy('${directory.path}/audio.$extension');
        if (_disposed ||
            generation != _generation ||
            loadGeneration != _loadGeneration) {
          return left(PlaybackSourceLostFailure());
        }
        await _player.setFilePath(copy.path);
        if (_disposed ||
            generation != _generation ||
            loadGeneration != _loadGeneration) {
          return left(PlaybackSourceLostFailure());
        }
        _onFinished = onFinished;
        _play(generation);
        directory = null; // Retained until the player releases the source.
        if (_disposed ||
            generation != _generation ||
            loadGeneration != _loadGeneration) {
          return left(PlaybackSourceLostFailure());
        }
        return right(audio);
      } catch (error, stack) {
        logError(error, stack);
        return left(
            sourceReleased ? PlaybackSourceLostFailure() : FileSystemFailure());
      } finally {
        if (directory != null) {
          _staging.remove(directory);
          if (await directory.exists()) await directory.delete(recursive: true);
        }
      }
    });
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    ++_loadGeneration;
    final previousGeneration = _generation;
    _pausingGeneration = previousGeneration;
    _finishedWhilePausing = false;
    ++_generation;
    try {
      await _player.pause();
    } catch (_) {
      if (!_disposed && _generation == previousGeneration + 1) {
        _generation = previousGeneration;
        if (_finishedWhilePausing) _onFinished?.call();
      }
      rethrow;
    } finally {
      if (_pausingGeneration == previousGeneration) {
        _pausingGeneration = null;
        _finishedWhilePausing = false;
      }
    }
  }

  @override
  Future<void> resume({OnPlaybackError? onError}) async {
    if (_disposed) return;
    ++_loadGeneration;
    _play(++_generation, onError: onError);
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
      if (!_disposed && generation == _generation) {
        if (onError != null) {
          onError(error);
        } else {
          _onFinished?.call();
        }
      }
    }));
  }

  Future<void> _clearStaging() async {
    for (final directory in _staging.toList()) {
      if (await directory.exists()) await directory.delete(recursive: true);
      _staging.remove(directory);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    _onFinished = null;
    await _player.dispose();
    await _clearStaging();
  }
}
