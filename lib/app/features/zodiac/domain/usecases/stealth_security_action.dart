import 'dart:async';

import '../../../../core/entities/user_location.dart';
import '../../../../core/managers/audio_record_services.dart';
import '../../../../core/managers/location_services.dart';
import '../../../../shared/logger/log.dart';
import '../../../../shared/widgets/request_location_permission_content_widget.dart';
import '../../../help_center/data/repositories/guardian_repository.dart';

class StealthSecurityAction {
  StealthSecurityAction({
    required ILocationServices locationService,
    required IAudioRecordServices audioServices,
    required IGuardianRepository guardianRepository,
  })  : _audioServices = audioServices,
        _locationService = locationService,
        _guardianRepository = guardianRepository;

  final ILocationServices _locationService;
  final IAudioRecordServices _audioServices;
  final IGuardianRepository _guardianRepository;
  StreamController<bool>? _streamController = StreamController.broadcast();
  StreamSubscription<AudioActivity>? _nativeStateSubscription;
  bool _recordingStarted = false;
  bool _nativeStartAttempted = false;
  bool _disposing = false;
  Future<void>? _pendingStart;
  Future<void>? _pendingStop;
  int _startVersion = 0;
  int _stopVersion = 0;

  Stream<bool> get isRunning => _streamController!.stream;

  Future<void> start() {
    if (_disposing) return Future<void>.value();
    _streamController ??= StreamController.broadcast();
    final pending = _pendingStart;
    if (pending != null &&
        (_pendingStop == null || _stopVersion != _startVersion)) {
      return pending;
    }
    ++_startVersion;
    final stopping = _pendingStop;
    late final Future<void> started;
    started = (() async {
      if (stopping != null) await stopping;
      if (_disposing) return;
      if (_nativeStartAttempted && !_recordingStarted) {
        await _audioServices.stop();
        _nativeStartAttempted = false;
      }
      if (!_recordingStarted) await _beginRecording();
    })()
        .whenComplete(() {
      if (identical(_pendingStart, started)) _pendingStart = null;
    });
    _pendingStart = started;
    return started;
  }

  Future<void> _beginRecording() async {
    final location = await _getCurrentLocation();
    if (_disposing) return;
    await _triggerGuardian(location);
    if (_disposing) return;
    await _startAudioRecord();
    _recordingStarted = true;
    _streamController?.add(true);
  }

  Future<void> stop() {
    final pending = _pendingStop;
    if (pending != null && _stopVersion == _startVersion) return pending;
    final starting = _pendingStart;
    late final Future<void> stopped;
    stopped = _finishRecording(starting).whenComplete(() {
      if (identical(_pendingStop, stopped)) _pendingStop = null;
    });
    _pendingStop = stopped;
    _stopVersion = _startVersion;
    return stopped;
  }

  Future<void> _finishRecording(Future<void>? starting) async {
    try {
      await starting;
    } catch (_) {
      if (!_nativeStartAttempted && !_recordingStarted) return;
    }
    if (!_nativeStartAttempted && !_recordingStarted) return;
    await _audioServices.stop();
    _recordingStarted = false;
    _nativeStartAttempted = false;
    _streamController?.add(false);
  }

  Future<void> dispose() async {
    _disposing = true;
    try {
      await stop();
    } catch (error, stack) {
      logError(error, stack);
    }
    await _nativeStateSubscription?.cancel();
    try {
      await _audioServices.dispose();
    } catch (error, stack) {
      logError(error, stack);
    }

    try {
      if (_streamController != null) {
        _streamController!.close();
        _streamController = null;
      }
    } catch (e, stack) {
      logError(e, stack);
    }
  }

  Future<UserLocationEntity> _getCurrentLocation() async {
    final hasPermission = await _hasLocationPermission();

    if (hasPermission) {
      return _parseCurrentLocation();
    }

    return const UserLocationEntity();
  }

  Future<UserLocationEntity> _parseCurrentLocation() async {
    final location = await _locationService.currentLocation();

    return location.fold((l) {
      logError(l);
      return const UserLocationEntity();
    }, (r) => _formatCoordinates(r));
  }

  Future<void> _triggerGuardian(UserLocationEntity location) async {
    await _guardianRepository.alert(location);
  }

  Future<void> _startAudioRecord() async {
    _nativeStateSubscription ??= _audioServices.onProgress.listen((activity) {
      if (activity.status == 'failed') {
        _recordingStarted = false;
        _nativeStartAttempted = false;
      } else if (activity.status == 'stopped') {
        _recordingStarted = false;
      }
      if ([
        'stopped',
        'error',
        'failed',
        'needs_user_action',
        'interrupted',
        'paused'
      ].contains(activity.status)) {
        _streamController?.add(false);
      } else if (activity.status == 'recording') {
        _streamController?.add(true);
      }
    });
    _nativeStartAttempted = true;
    return _audioServices.start();
  }

  Future<bool> _hasLocationPermission() async {
    await _locationService.requestPermission(
      title: 'O guardião precisa da sua localização',
      description: const RequestLocationPermissionContentWidget(),
    );

    return _locationService.isPermissionGranted();
  }

  UserLocationEntity _formatCoordinates(UserLocationEntity? location) {
    if (location != null) {
      return UserLocationEntity(
          accuracy: location.accuracy,
          latitude: double.parse(location.latitude.toStringAsFixed(7)),
          longitude: double.parse(location.longitude.toStringAsFixed(7)));
    }
    return const UserLocationEntity();
  }
}
