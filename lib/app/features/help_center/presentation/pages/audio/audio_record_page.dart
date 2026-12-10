import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import '../../../../../core/managers/audio_record_services.dart';
import '../../../../../shared/design_system/colors.dart';
import '../../../../authentication/presentation/shared/snack_bar_handler.dart';
import 'audio_record_controller.dart';
import 'audio_record_controls.dart';
import 'sound_record_widget.dart';

class AudioRecordPage extends StatefulWidget {
  const AudioRecordPage({
    super.key,
    required this.controller,
  });

  final AudioRecordController controller;

  @override
  State<AudioRecordPage> createState() => _AudioRecordState();
}

class _AudioRecordState extends State<AudioRecordPage> with SnackBarHandler {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  AudioActivity? _audioActivity;
  bool _changingRecording = false;
  bool _stopping = false;
  bool _stopFailed = false;
  bool _startFailed = false;
  bool _startCleanupDone = false;
  Future<void>? _starting;
  StreamSubscription? _streamSubscription;
  AudioRecordController get controller => widget.controller;

  Future<void> _beginRecording() async {
    try {
      await controller.startAudioRecord();
    } catch (_) {
      if (mounted) {
        setState(() {
          _startFailed = true;
          _audioActivity = AudioActivity('', 0, status: 'error');
        });
      }
      try {
        await controller.dispose();
      } catch (_) {
        if (mounted) {
          showSnackBar(
              scaffoldKey: _scaffoldKey,
              message:
                  'Não foi possível encerrar a gravação. Tente novamente.');
        }
        return;
      }
      if (!mounted) return;
      setState(() => _startCleanupDone = true);
      showSnackBar(
          scaffoldKey: _scaffoldKey,
          message: 'Não foi possível iniciar a gravação.');
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
      _starting = _beginRecording();
    });

    _streamSubscription = controller.audioActivity.listen((event) {
      if (!mounted) return;
      setState(() {
        final warnings = event.recoveryWarnings.isEmpty
            ? _audioActivity?.recoveryWarnings ?? const <String>[]
            : event.recoveryWarnings;
        _audioActivity = AudioActivity(event.time, event.decibels,
            status: _stopFailed
                ? 'unconfirmed'
                : event.status == 'stopped'
                    ? 'finalizing'
                    : event.status,
            recoveryWarnings: warnings,
            gaps: event.gaps);
      });
      if (event.status == 'stopped' &&
          !_stopping &&
          !_startFailed &&
          !_stopFailed) {
        unawaited(_stop());
      }
    }, onError: (_) {
      if (!mounted) return;
      setState(() => _audioActivity = AudioActivity(
          _audioActivity?.time ?? '', 0,
          status: _stopFailed ? 'unconfirmed' : 'error',
          recoveryWarnings:
              _audioActivity?.recoveryWarnings ?? const <String>[]));
    });
  }

  @override
  void dispose() {
    _streamSubscription?.cancel();
    _streamSubscription = null;

    super.dispose();
  }

  Future<void> _changeRecording(Future<void> Function() action) async {
    if (_changingRecording) return;
    setState(() => _changingRecording = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        showSnackBar(
          scaffoldKey: _scaffoldKey,
          message:
              'Não foi possível alterar a gravação. Confira o estado exibido.',
        );
      }
    } finally {
      if (mounted) setState(() => _changingRecording = false);
    }
  }

  Future<void> _stop() async {
    if (_stopping || _stopFailed) return;
    setState(() {
      _stopping = true;
      final activity = _audioActivity;
      if (activity?.status == 'stopped') {
        _audioActivity = AudioActivity(activity!.time, activity.decibels,
            status: 'finalizing',
            recoveryWarnings: activity.recoveryWarnings,
            gaps: activity.gaps);
      }
    });
    try {
      if (!mounted) return;
      if (_startFailed) {
        await _leaveAfterStartFailure();
        return;
      }
      await controller.stopAudioRecord();
    } catch (_) {
      if (!mounted) return;
      if (_startFailed) {
        await _leaveAfterStartFailure();
        return;
      }
      setState(() {
        _stopping = false;
        _stopFailed = true;
        _audioActivity = AudioActivity(_audioActivity?.time ?? '', 0,
            status: 'unconfirmed',
            recoveryWarnings:
                _audioActivity?.recoveryWarnings ?? const <String>[]);
      });
      showSnackBar(
        scaffoldKey: _scaffoldKey,
        message: 'Não foi possível confirmar o salvamento.',
      );
    }
  }

  Future<void> _leaveAfterStartFailure() async {
    await _starting;
    if (!mounted) return;
    if (!_startCleanupDone) {
      try {
        await controller.dispose();
      } catch (_) {
        if (!mounted) return;
        setState(() => _stopping = false);
        showSnackBar(
            scaffoldKey: _scaffoldKey,
            message: 'Não foi possível encerrar a gravação. Tente novamente.');
        return;
      }
      if (!mounted) return;
      setState(() => _startCleanupDone = true);
    }
    if (ModalRoute.of(context)?.isCurrent == true) {
      Modular.to.pop(false);
    } else {
      setState(() => _stopping = false);
    }
  }

  Future<void> _leaveWithoutConfirmation() async {
    await _starting;
    if (!mounted) return;
    if (_startFailed) {
      if (ModalRoute.of(context)?.isCurrent == true) Modular.to.pop(false);
      return;
    }
    try {
      await controller.dispose();
    } catch (_) {
      if (mounted) {
        showSnackBar(
            scaffoldKey: _scaffoldKey,
            message: 'Não foi possível encerrar a gravação. Tente novamente.');
      }
      return;
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Modular.to.pop(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _startFailed && _startCleanupDone && !_stopping,
      onPopInvokedWithResult: (didPop, result) async {
        if (!didPop) await _stop();
      },
      child: ScaffoldMessenger(
        child: Scaffold(
          key: _scaffoldKey,
          appBar: AppBar(
            backgroundColor: DesignSystemColors.ligthPurple,
            foregroundColor: DesignSystemColors.white,
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                SizedBox(
                  height: 280,
                  child: SoundRecordWidget(
                    audioActivity: _audioActivity,
                    onPressed: _stop,
                  ),
                ),
                AudioRecordControls(
                  activity: _audioActivity,
                  busy: _changingRecording,
                  onPause: controller.supportsPause
                      ? () => _changeRecording(controller.pauseAudioRecord)
                      : null,
                  onResume: controller.supportsPause
                      ? () => _changeRecording(controller.resumeAudioRecord)
                      : null,
                ),
                if (_stopFailed && !_startFailed)
                  TextButton(
                    onPressed: _leaveWithoutConfirmation,
                    child: const Text('Sair sem confirmar salvamento'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
