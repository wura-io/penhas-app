import 'dart:async';

import 'package:flutter_modular/flutter_modular.dart';
import 'package:mobx/mobx.dart';

import '../../../../../core/managers/audio_record_services.dart';
import '../../../../../shared/logger/log.dart';
import '../../../../authentication/presentation/shared/map_failure_message.dart';

part 'audio_record_controller.g.dart';

class AudioRecordController extends _AudioRecordController
    with _$AudioRecordController {
  AudioRecordController({
    required IAudioRecordServices audioServices,
  }) : super(audioServices);
}

abstract class _AudioRecordController with Store, MapFailureMessage {
  _AudioRecordController(this._audioServices);

  final IAudioRecordServices _audioServices;

  @action
  Future<void> startAudioRecord() async {
    return _audioServices.start();
  }

  @action
  Future<void> stopAudioRecord() async {
    await _audioServices.stop();
    unawaited(_releaseService());
    Modular.to.pop(true);
  }

  Stream<AudioActivity> get audioActivity => _audioServices.onProgress;

  Future<void> _releaseService() async {
    try {
      await _audioServices.dispose();
    } catch (error, stack) {
      logError(error, stack);
    }
  }

  Future<void> dispose() async {
    await _audioServices.stop();
    await _audioServices.dispose();
  }

  Future<void> closeWithoutSaving() async {
    try {
      await _audioServices.dispose();
    } catch (_) {
      // Resource cleanup must not trap the user after an unconfirmed stop.
    }
    Modular.to.pop(false);
  }
}
