import 'dart:async';

import 'package:flutter/material.dart';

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
  StreamSubscription? _streamSubscription;
  bool _stopping = false;
  bool _startFailed = false;
  bool _stopFailed = false;
  AudioRecordController get controller => widget.controller;

  Future<void> _stopRecording() async {
    if (_stopping) return;
    _stopping = true;
    var triedClose = false;
    final activity = _audioActivity;
    if (mounted && activity?.status == 'stopped') {
      setState(() => _audioActivity = AudioActivity(
            activity!.time,
            activity.decibels,
            status: 'finalizing',
            recoveryWarnings: activity.recoveryWarnings,
            gaps: activity.gaps,
          ));
    }
    try {
      if (!mounted) return;
      if (_startFailed || _stopFailed) {
        triedClose = true;
        await controller.closeWithoutSaving();
      } else {
        await controller.stopAudioRecord();
      }
    } catch (_) {
      if (!mounted) return;
      if (_startFailed && !triedClose) {
        try {
          await controller.closeWithoutSaving();
          return;
        } catch (_) {
          // A live microphone cannot be dismissed as an unsaved recording.
        }
      }
      setState(() {
        _stopFailed = true;
        _audioActivity = AudioActivity(_audioActivity?.time ?? '', 0,
            status: 'unconfirmed',
            recoveryWarnings:
                _audioActivity?.recoveryWarnings ?? const <String>[]);
      });
      showSnackBar(
        scaffoldKey: _scaffoldKey,
        message: 'Não foi possível confirmar o salvamento da gravação.',
      );
    } finally {
      _stopping = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
      unawaited(_beginRecording());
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
        unawaited(_stopRecording());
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

  Future<void> _beginRecording() async {
    try {
      await controller.startAudioRecord();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _startFailed = true;
        _audioActivity = AudioActivity('', 0, status: 'error');
      });
      showSnackBar(
          scaffoldKey: _scaffoldKey,
          message: 'Não foi possível iniciar a gravação.');
    }
  }

  @override
  void dispose() {
    _streamSubscription?.cancel();
    _streamSubscription = null;

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _stopRecording();
      },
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
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: SoundRecordWidget(
                  audioActivity: _audioActivity,
                  onPressed: _stopFailed ? null : _stopRecording,
                ),
              ),
              AudioRecordControls(activity: _audioActivity),
              if (_stopFailed)
                TextButton(
                  onPressed: _stopRecording,
                  child: const Text('Fechar sem confirmar salvamento'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
