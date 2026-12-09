import 'dart:async';

import 'package:flutter_modular/flutter_modular.dart';
import 'package:mobx/mobx.dart';

import '../../../../../core/managers/audio_record_services.dart';
import '../../../../../core/managers/native_audio_record_services.dart';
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
  bool _started = false;
  Future<void>? _starting;

  @action
  Future<void> startAudioRecord() async {
    final starting = _audioServices.start();
    _starting = starting;
    try {
      await starting;
      if (identical(_starting, starting)) _started = true;
    } finally {
      if (identical(_starting, starting)) _starting = null;
    }
  }

  @action
  Future<void> stopAudioRecord() async {
    if (!_started && _starting == null) {
      throw StateError('Gravação não iniciada');
    }
    await _audioServices.stop();
    _started = false;
    _starting = null;
    unawaited(_releaseService());
    Modular.to.pushReplacementNamed(
      '/mainboard/helpcenter/audios',
      arguments: true,
    );
  }

  Future<void> _releaseService() async {
    try {
      await _audioServices.dispose();
    } catch (error, stack) {
      logError(error, stack);
    }
  }

  Stream<AudioActivity> get audioActivity => _audioServices.onProgress;
  bool get supportsPause => _audioServices is NativeAudioRecordServices;
  Future<void> pauseAudioRecord() async {
    final service = _audioServices;
    if (service is NativeAudioRecordServices) await service.pause();
  }

  Future<void> resumeAudioRecord() async {
    final service = _audioServices;
    if (service is NativeAudioRecordServices) await service.resume();
  }

  Future<void> dispose() => _audioServices.dispose();
}
