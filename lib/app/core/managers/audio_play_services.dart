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
      try {
        if (_disposed || loadGeneration != _loadGeneration) {
          return left(FileSystemFailure());
        }
        final generation = ++_generation;
        _onFinished = null;
        await _player.stop();
        if (_disposed || generation != _generation) {
          return left(FileSystemFailure());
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
        if (_disposed || generation != _generation) {
          return left(FileSystemFailure());
        }
        await _player.setFilePath(copy.path);
        if (_disposed || generation != _generation) {
          return left(FileSystemFailure());
        }
        _onFinished = onFinished;
        _play(generation);
        directory = null; // Retained until the player releases the source.
        return right(audio);
      } catch (error, stack) {
        logError(error, stack);
        return left(FileSystemFailure());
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
    final previousGeneration = _generation;
    ++_generation;
    try {
      await _player.pause();
    } catch (_) {
      if (!_disposed && _generation == previousGeneration + 1) {
        _generation = previousGeneration;
      }
      rethrow;
    }
  }

  @override
  Future<void> resume({OnPlaybackError? onError}) async {
    if (_disposed) return;
    _play(++_generation, onError: onError);
  }

  void _play(int generation, {OnPlaybackError? onError}) {
    unawaited(_player.play().then((_) {
      if (!_disposed && generation == _generation) _onFinished?.call();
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
