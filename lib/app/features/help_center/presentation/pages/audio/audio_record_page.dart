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
  bool _startFailed = false;
  StreamSubscription? _streamSubscription;
  AudioRecordController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) async {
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
    });

    _streamSubscription = controller.audioActivity.listen((event) {
      if (!mounted) return;
      setState(() {
        _audioActivity = event;
      });
    }, onError: (_) {
      if (!mounted) return;
      setState(() => _audioActivity = AudioActivity('', 0, status: 'error'));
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
    if (_stopping) return;
    if (_startFailed) {
      Modular.to.pop(false);
      return;
    }
    setState(() => _stopping = true);
    try {
      await controller.stopAudioRecord();
    } catch (_) {
      if (!mounted) return;
      setState(() => _stopping = false);
      showSnackBar(
        scaffoldKey: _scaffoldKey,
        message: 'Não foi possível salvar o áudio. Tente novamente.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _startFailed,
      onPopInvokedWithResult: (didPop, result) async {
        if (!didPop) await _stop();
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
            ],
          ),
        ),
      ),
    );
  }
}
