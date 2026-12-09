import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:dartz/dartz.dart';
import 'package:mobx/mobx.dart';
import 'package:penhas_native_audio/penhas_native_audio.dart';

import '../../../../core/entities/valid_fiel.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/managers/audio_play_services.dart';
import '../../../../core/managers/audio_sync_manager.dart';
import '../../../authentication/presentation/shared/map_failure_message.dart';
import '../../../authentication/presentation/shared/page_progress_indicator.dart';
import '../../data/models/audio_model.dart';
import '../../data/repositories/audios_repository.dart';
import '../../domain/entities/audio_entity.dart';
import '../../domain/entities/audio_play_tile_entity.dart';
import '../../domain/states/audio_playing.dart';
import '../../domain/states/audio_tile_action.dart';
import '../../domain/states/audios_state.dart';

part 'audios_controller.g.dart';

class AudiosController extends _AudiosControllerBase with _$AudiosController {
  AudiosController({
    required IAudiosRepository audiosRepository,
    required IAudioPlayServices audioPlayServices,
    required IAudioSyncManager audioSyncManager,
  }) : super(audiosRepository, audioPlayServices, audioSyncManager);
}

abstract class _AudiosControllerBase with Store, MapFailureMessage {
  _AudiosControllerBase(
    this._audiosRepository,
    this._audioPlayer,
    this._audioSyncManager,
  );

  final IAudioPlayServices _audioPlayer;
  final IAudiosRepository _audiosRepository;
  final IAudioSyncManager _audioSyncManager;
  AudioEntity? _pausedAudio;
  bool _playbackFinished = false;
  bool _playbackBusy = false;
  bool _loadingReplacement = false;
  int _playbackRequest = 0;
  int _loadVersion = 0;
  int _sourceVersion = 0;
  final _pendingAccess = <String>{};
  final _requestedAccess = <String>{};
  StreamSubscription<TaskUpdate>? _taskSubscription;
  StreamSubscription<Map<String, dynamic>>? _nativeSubscription;

  @observable
  ObservableFuture<Either<Failure, AudioModel>>? _fetchProgress;

  @observable
  ObservableFuture<Either<Failure, ValidField>>? _updateProgress;

  @observable
  String? errorMessage = '';

  @observable
  AudiosState currentState = const AudiosState.initial();

  @observable
  AudioTileAction actionSheetState = const AudioTileAction.initial();

  @observable
  AudioPlaying playingAudioState = const AudioPlaying.none();

  @observable
  double pendingProgress = 0.0;

  @computed
  PageProgressState get loadState {
    if (_fetchProgress == null ||
        _fetchProgress!.status == FutureStatus.rejected) {
      return PageProgressState.initial;
    }

    return _fetchProgress!.status == FutureStatus.pending
        ? PageProgressState.loading
        : PageProgressState.loaded;
  }

  @computed
  PageProgressState get updateState {
    if (_updateProgress == null ||
        _updateProgress!.status == FutureStatus.rejected) {
      return PageProgressState.initial;
    }

    return _updateProgress!.status == FutureStatus.pending
        ? PageProgressState.loading
        : PageProgressState.loaded;
  }

  @action
  Future<void> loadPage() async {
    errorMessage = '';
    final version = ++_loadVersion;
    _fetchProgress = ObservableFuture(_audiosRepository.fetch());

    final Either<Failure, AudioModel> response = await _fetchProgress!;
    if (version != _loadVersion) return;
    await response.fold(
      (failure) => handleLoadPageError(failure, version),
      (session) => handleLoadSession(session, version),
    );
  }

  @action
  Future<void> delete(AudioEntity audio) async {
    errorMessage = '';
    _updateProgress = ObservableFuture(_audiosRepository.delete(audio));

    final Either<Failure, ValidField> response = await _updateProgress!;
    response.fold(
      (failure) => errorMessage = mapFailureMessage(failure),
      (session) async => loadPage(),
    );
  }

  void initUpdatesListener() {
    _nativeSubscription ??= PenhasNativeAudio().events.listen((event) {
      if (['upload', 'chunkFinalized', 'signedUpload']
          .contains(event['type'])) {
        loadPage();
      }
    });
    // Listen via the manager's broadcast re-emit — NOT FileDownloader().updates
    // directly (that single-subscription stream is already owned by
    // AudioSyncManager; a second .listen throws and aborts initState).
    _taskSubscription ??= _audioSyncManager.updates.listen((update) {
      if (update is TaskProgressUpdate) {
        pendingProgress = update.progress;
      }
      if (update is TaskStatusUpdate) {
        if (update.status == TaskStatus.complete ||
            update.status == TaskStatus.failed) {
          loadPage();
        }
      }
    });
  }

  void dispose() {
    _taskSubscription?.cancel();
    _nativeSubscription?.cancel();
    _audioPlayer.dispose();
  }
}

extension _AudiosControllerBasePrivate on _AudiosControllerBase {
  Future<void> handleLoadSession(AudioModel session, int version) async {
    final pending = await _audioSyncManager.pendingUploads();
    if (version != _loadVersion) return;
    for (final audio in session.audioList) {
      if (audio.isRequested || audio.canPlay) {
        _requestedAccess.remove(audio.id);
      }
    }
    final audios = session.audioList.map(buildTile).toList();
    final optimisticTiles = pending.map(buildPendingTile).toList();

    currentState = AudiosState.loaded(
      [...optimisticTiles, ...audios],
      session.message,
    );
  }

  Future<void> handleLoadPageError(Failure failure, int version) async {
    final message = mapFailureMessage(failure);
    final pending = await _audioSyncManager.pendingUploads();
    if (version != _loadVersion) return;
    if (pending.isNotEmpty) {
      currentState =
          AudiosState.loaded(pending.map(buildPendingTile).toList(), message);
      return;
    }
    currentState = AudiosState.error(message);
  }

  Future<void> requestAudio(AudioEntity audio) async {
    errorMessage = '';
    if (audio.id?.trim().isEmpty ?? true) return;
    if (!audio.canPlay && !audio.isRequested) {
      if (_requestedAccess.contains(audio.id) ||
          !_pendingAccess.add(audio.id!)) {
        return;
      }
      try {
        final request = await _audiosRepository.requestAccess(audio);
        request.fold(
          (failure) => errorMessage = mapFailureMessage(failure),
          (session) {
            _requestedAccess.add(audio.id!);
            currentState = currentState.maybeWhen(
              loaded: (tiles, message) => AudiosState.loaded([
                for (final tile in tiles)
                  tile.audio.id == audio.id ? buildTile(tile.audio) : tile,
              ], message),
              orElse: () => currentState,
            );
            actionSheetState = AudioTileAction.notice(
                session.message?.trim().isNotEmpty == true
                    ? session.message!
                    : 'Solicitação enviada');
          },
        );
      } finally {
        _pendingAccess.remove(audio.id);
      }
      return;
    }
    if (!audio.canPlay) return;
    if (_loadingReplacement) {
      ++_playbackRequest;
      _loadingReplacement = false;
      _playbackBusy = false;
    }
    if (_playbackBusy) return;
    final request = ++_playbackRequest;
    _playbackBusy = true;
    try {
      await _performAudioRequest(audio, request);
    } finally {
      if (request == _playbackRequest) {
        _loadingReplacement = false;
        _playbackBusy = false;
      }
    }
  }

  Future<void> _performAudioRequest(AudioEntity audio, int request) async {
    if (audio.canPlay) {
      if (playingAudioState.maybeWhen(
          playing: (current) => audio.id != null && current.id == audio.id,
          orElse: () => false)) {
        final sourceVersion = _sourceVersion;
        try {
          await _audioPlayer.pause();
          if (sourceVersion != _sourceVersion) return;
          _pausedAudio = audio;
          playingAudioState = const AudioPlaying.none();
        } catch (error) {
          if (sourceVersion != _sourceVersion) return;
          if (error is PlaybackSourceLostFailure) {
            _pausedAudio = null;
            _playbackFinished = true;
            ++_sourceVersion;
            playingAudioState = const AudioPlaying.none();
          }
          errorMessage = 'Não foi possível pausar o áudio.';
        }
        return;
      }
      if (audio.id != null && _pausedAudio?.id == audio.id) {
        final sourceVersion = _sourceVersion;
        try {
          var rejected = false;
          await _audioPlayer.resume(onError: (_) {
            if (sourceVersion != _sourceVersion) return;
            rejected = true;
            _pausedAudio = audio;
            playingAudioState = const AudioPlaying.none();
            errorMessage = 'Não foi possível retomar o áudio.';
          });
          if (sourceVersion != _sourceVersion) return;
          if (!_playbackFinished && !rejected) {
            _pausedAudio = null;
            playingAudioState = AudioPlaying.playing(audio);
          }
        } catch (error) {
          if (sourceVersion != _sourceVersion) return;
          if (error is PlaybackSourceLostFailure) {
            ++_sourceVersion;
            _pausedAudio = null;
            _playbackFinished = true;
            playingAudioState = const AudioPlaying.none();
          }
          errorMessage = 'Não foi possível retomar o áudio.';
        }
        return;
      }
      var finished = false;
      final sourceVersion = _sourceVersion;
      _loadingReplacement = true;
      final playingAudio = await _audioPlayer.start(
        audio,
        onFinished: () {
          finished = true;
          _playbackFinished = true;
          ++_sourceVersion;
          _pausedAudio = null;
          playingAudioState = const AudioPlaying.none();
        },
      );
      if (request != _playbackRequest) {
        if (_sourceVersion == sourceVersion) {
          playingAudio.fold((failure) {
            if (failure is PlaybackSourceLostFailure) {
              ++_sourceVersion;
              _pausedAudio = null;
              _playbackFinished = true;
              playingAudioState = const AudioPlaying.none();
            }
          }, (_) {});
        }
        return;
      }
      _loadingReplacement = false;
      playingAudio.fold(
        (failure) {
          if (failure is PlaybackSourceLostFailure) {
            ++_sourceVersion;
            _pausedAudio = null;
            _playbackFinished = true;
            playingAudioState = const AudioPlaying.none();
          }
          errorMessage = mapFailureMessage(failure);
        },
        (r) {
          if (!finished) {
            ++_sourceVersion;
            _playbackFinished = false;
            _pausedAudio = null;
            playingAudioState = AudioPlaying.playing(r);
          }
        },
      );
    }
  }

  AudioPlayTileEntity buildTile(AudioEntity audio) {
    if (_requestedAccess.contains(audio.id) &&
        !audio.canPlay &&
        !audio.isRequested) {
      audio = AudioEntity(
        id: audio.id,
        audioDuration: audio.audioDuration,
        createdAt: audio.createdAt,
        canPlay: audio.canPlay,
        isRequested: true,
        isRequestGranted: audio.isRequestGranted,
      );
    }
    String description = '';
    final bool requireRequestDownloadAudio =
        !audio.canPlay && !audio.isRequested && !audio.isRequestGranted;
    final bool requestGrantedAndCanPlay =
        audio.canPlay && audio.isRequested && audio.isRequestGranted;
    final bool waitingAutorization =
        !audio.canPlay && audio.isRequested && !audio.isRequestGranted;

    if (audio.id?.trim().isEmpty ?? true) {
      description = 'Gravação indisponível';
    } else if (requireRequestDownloadAudio) {
      description = 'Toque no ícone para solicitar o audio';
    } else if (requestGrantedAndCanPlay) {
      description = 'Audio liberado, toque no play para ouvir';
    } else if (waitingAutorization) {
      description = 'Aguardando autorização para realizar o download do audio';
    } else if (audio.canPlay) {
      description = 'Toque no botão de play para iniciar o audio';
    }

    return AudioPlayTileEntity(
      audio: audio,
      description: description,
      onPlayAudio: (audio) async => requestAudio(audio),
      onActionSheet: (audio) async =>
          actionSheetState = AudioTileAction.actionSheet(audio),
    );
  }

  AudioPlayTileEntity buildPendingTile(Map<String, String> pending) {
    final progress = pending['progress'] ?? '0';
    final status = pending['status'];
    final uploadStatus = status == 'running'
        ? TileUploadStatus.uploading
        : status == 'action_required'
            ? TileUploadStatus.actionRequired
            : status == 'waiting_retry'
                ? TileUploadStatus.waitingRetry
                : TileUploadStatus.waitingNetwork;

    return AudioPlayTileEntity(
      audio: AudioEntity(
        id: pending['taskId'] ?? '',
        audioDuration: null,
        createdAt: DateTime.now(),
        canPlay: false,
        isRequested: false,
        isRequestGranted: false,
      ),
      description:
          (pending['kind'] == 'audit' ? 'Registros de auditoria · ' : '') +
              (status == 'action_required'
                  ? pending['reason'] == 'credentials'
                      ? 'Envio requer ação · Entre novamente na sua conta'
                      : 'Envio requer ação · arquivo preservado'
                  : status == 'waiting_retry'
                      ? 'Nova tentativa agendada · arquivo preservado'
                      : status == 'running'
                          ? 'Enviando áudio... $progress%'
                          : status == 'nativePending'
                              ? 'Salvo neste aparelho · envio pendente'
                              : status == 'interrupted'
                                  ? 'Gravação interrompida · arquivo preservado'
                                  : 'Aguardando rede para enviar'),
      onPlayAudio: (_) {},
      onActionSheet: (_) async {
        try {
          await PenhasNativeAudio().retry();
          await loadPage();
        } catch (_) {
          errorMessage = 'Não foi possível retomar o envio.';
        }
      },
      uploadStatus: uploadStatus,
      uploadProgress: double.tryParse(progress),
    );
  }
}
