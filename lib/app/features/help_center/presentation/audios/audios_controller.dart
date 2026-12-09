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

class AudioDeleteRefreshFailure implements Exception {
  AudioDeleteRefreshFailure([this.cause]);

  final Object? cause;
}

class AudioDeleteFailure implements Exception {
  AudioDeleteFailure(this.message);

  final String message;
}

class AudioErrorNotice {
  const AudioErrorNotice(this.message, {this.audio, this.fromDeletion = false});

  final String message;
  final AudioEntity? audio;
  final bool fromDeletion;
  String? get audioId => audio?.id;
  bool get fromAudio => audio != null;
}

class AudiosController extends _AudiosControllerBase with _$AudiosController {
  AudiosController({
    required IAudiosRepository audiosRepository,
    required IAudioPlayServices audioPlayServices,
    required IAudioSyncManager audioSyncManager,
    Duration deleteRefreshTimeout = const Duration(seconds: 30),
  }) : super(audiosRepository, audioPlayServices, audioSyncManager,
            deleteRefreshTimeout);
}

abstract class _AudiosControllerBase with Store, MapFailureMessage {
  _AudiosControllerBase(
    this._audiosRepository,
    this._audioPlayer,
    this._audioSyncManager,
    this._deleteRefreshTimeout,
  );

  final IAudioPlayServices _audioPlayer;
  final IAudiosRepository _audiosRepository;
  final IAudioSyncManager _audioSyncManager;
  final Duration _deleteRefreshTimeout;
  StreamSubscription<TaskUpdate>? _taskSubscription;
  StreamSubscription<Map<String, dynamic>>? _nativeSubscription;
  int _loadVersion = 0;
  Future<bool>? _latestReload;
  Completer<void>? _superseded;
  List<AudioPlayTileEntity> _lastPendingTiles = [];
  bool _disposed = false;
  bool _deleteRefreshPending = false;
  bool _deleteReplacementStarted = false;
  bool _listenerRefreshQueued = false;

  @observable
  ObservableFuture<Either<Failure, AudioModel>>? _fetchProgress;

  @observable
  ObservableFuture<Either<Failure, ValidField>>? _updateProgress;

  @observable
  String? errorMessage = '';

  @observable
  AudioErrorNotice? lastError;

  void publishError(String message,
      {AudioEntity? audio, bool fromDeletion = false}) {
    errorMessage = message;
    lastError =
        AudioErrorNotice(message, audio: audio, fromDeletion: fromDeletion);
  }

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
    if (_disposed) return;
    final version = _loadVersion + 1;
    try {
      _reloadPage();
      await _awaitLatestReload();
    } catch (_) {
      if (!_disposed && version == _loadVersion) {
        publishError('Não foi possível atualizar as gravações.');
      }
    }
  }

  Future<bool> _reloadPage() {
    if (_disposed) throw StateError('Audios controller was disposed');
    final previous = _superseded;
    _superseded = Completer<void>();
    final version = ++_loadVersion;
    final result = _latestReload = _loadForVersion(version);
    previous?.complete();
    return result;
  }

  Future<bool> _awaitLatestReload() async {
    final replaced = Object();
    while (true) {
      if (_disposed) return false;
      final version = _loadVersion;
      late final Object outcome;
      try {
        outcome = await Future.any<Object>([
          _latestReload!.then<Object>((value) => value),
          _superseded!.future.then<Object>((_) => replaced),
        ]);
      } catch (_) {
        if (version != _loadVersion) continue;
        rethrow;
      }
      if (version != _loadVersion) continue;
      if (identical(outcome, replaced)) continue;
      return outcome as bool;
    }
  }

  Future<bool> _loadForVersion(int version) async {
    try {
      lastError = null;
      errorMessage = '';
      _fetchProgress = ObservableFuture(_audiosRepository.fetch());

      final Either<Failure, AudioModel> response = await _fetchProgress!;
      if (version != _loadVersion) {
        if (_disposed) return false;
        return _latestReload!;
      }
      await response.fold(
        (failure) => handleLoadPageError(failure, version),
        (session) => handleLoadSession(session, version),
      );
      if (version != _loadVersion) {
        if (_disposed) return false;
        return _latestReload!;
      }
      return response.isRight();
    } catch (_) {
      if (version != _loadVersion) {
        if (_disposed) return false;
        return _latestReload!;
      }
      rethrow;
    }
  }

  @action
  Future<void> delete(AudioEntity audio) async {
    lastError = null;
    errorMessage = '';
    _updateProgress = ObservableFuture(_audiosRepository.delete(audio));

    final Either<Failure, ValidField> response = await _updateProgress!;
    await response.fold(
      (failure) async {
        final message = mapFailureMessage(failure);
        publishError(message, fromDeletion: true);
        throw AudioDeleteFailure(message);
      },
      (session) async {
        _deleteRefreshPending = true;
        try {
          _reloadPage();
          if (!await _awaitLatestReload().timeout(_deleteRefreshTimeout)) {
            throw AudioDeleteRefreshFailure();
          }
        } catch (error) {
          if (error is TimeoutException) {
            final pending = _superseded;
            _superseded = Completer<void>();
            ++_loadVersion;
            _latestReload = Future<bool>.value(false);
            _fetchProgress = null;
            pending?.complete();
          }
          if (error is AudioDeleteRefreshFailure) rethrow;
          throw AudioDeleteRefreshFailure(error);
        } finally {
          _deleteRefreshPending = false;
          _deleteReplacementStarted = false;
          if (_listenerRefreshQueued) {
            _listenerRefreshQueued = false;
            if (!_disposed) _refreshFromListener();
          }
        }
      },
    );
  }

  void initUpdatesListener() {
    _nativeSubscription ??= PenhasNativeAudio().events.listen((event) {
      if (['upload', 'chunkFinalized', 'signedUpload']
          .contains(event['type'])) {
        _refreshFromListener();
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
          _refreshFromListener();
        }
      }
    });
  }

  void _refreshFromListener() {
    if (_deleteRefreshPending) {
      if (!_deleteReplacementStarted) {
        _deleteReplacementStarted = true;
        unawaited(_reloadPage()
            .then<void>((_) {}, onError: (Object _, StackTrace __) {}));
      } else {
        _listenerRefreshQueued = true;
      }
      return;
    }
    unawaited(loadPage());
  }

  void dispose() {
    _disposed = true;
    ++_loadVersion;
    if (!(_superseded?.isCompleted ?? true)) _superseded!.complete();
    _taskSubscription?.cancel();
    _nativeSubscription?.cancel();
    _audioPlayer.dispose();
  }
}

extension _AudiosControllerBasePrivate on _AudiosControllerBase {
  Future<void> handleLoadSession(AudioModel session, int version) async {
    final List<AudioPlayTileEntity> audios =
        session.audioList.map((e) => buildTile(e)).toList();

    final List<Map<String, String>> pending;
    try {
      pending = await _audioSyncManager.pendingUploads();
    } catch (_) {
      if (version == _loadVersion) {
        currentState = AudiosState.loaded(
            [..._lastPendingTiles, ...audios], session.message);
      }
      rethrow;
    }
    if (version != _loadVersion) return;
    final optimisticTiles = pending.map(buildPendingTile).toList();
    _lastPendingTiles = optimisticTiles;

    currentState = AudiosState.loaded(
      [...optimisticTiles, ...audios],
      session.message,
    );
  }

  Future<void> handleLoadPageError(Failure failure, int version) async {
    final message = mapFailureMessage(failure);
    final pending = await _audioSyncManager.pendingUploads();
    if (version != _loadVersion) return;
    final optimisticTiles = pending.map(buildPendingTile).toList();
    _lastPendingTiles = optimisticTiles;
    if (pending.isNotEmpty) {
      currentState = AudiosState.loaded(optimisticTiles, message);
      return;
    }
    currentState = AudiosState.error(message);
  }

  Future<void> requestAudio(AudioEntity audio) async {
    lastError = null;
    errorMessage = '';
    void reportFailure(Failure failure) {
      publishError(mapFailureMessage(failure), audio: audio);
    }

    final bool isRequestRequired = !audio.canPlay && !audio.isRequested;
    if (isRequestRequired) {
      final request = await _audiosRepository.requestAccess(audio);
      request.fold(
        reportFailure,
        (session) =>
            actionSheetState = AudioTileAction.notice(session.message!),
      );
    } else if (audio.canPlay) {
      final playingAudio = await _audioPlayer.start(
        audio,
        onFinished: () => playingAudioState = const AudioPlaying.none(),
      );
      playingAudio.fold(
        reportFailure,
        (r) => playingAudioState = AudioPlaying.playing(r),
      );
    }
  }

  AudioPlayTileEntity buildTile(AudioEntity audio) {
    String description = '';
    final bool requireRequestDownloadAudio =
        !audio.canPlay && !audio.isRequested && !audio.isRequestGranted;
    final bool requestGrantedAndCanPlay =
        audio.canPlay && audio.isRequested && audio.isRequestGranted;
    final bool waitingAutorization =
        !audio.canPlay && audio.isRequested && !audio.isRequestGranted;

    if (requireRequestDownloadAudio) {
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
          publishError('Não foi possível retomar o envio.');
        }
      },
      uploadStatus: uploadStatus,
      uploadProgress: double.tryParse(progress),
    );
  }
}
