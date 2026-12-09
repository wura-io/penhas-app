import 'package:flutter/material.dart';

import '../../../../../core/managers/audio_record_services.dart';
import '../../../../../shared/design_system/colors.dart';

class SoundRecordWidget extends StatefulWidget {
  const SoundRecordWidget({super.key, this.audioActivity, this.onPressed});

  final AudioActivity? audioActivity;
  final VoidCallback? onPressed;

  @override
  State<SoundRecordWidget> createState() => _SoundRecordWidgetState();
}

class _SoundRecordWidgetState extends State<SoundRecordWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animationController =
      AnimationController(vsync: this, duration: const Duration(seconds: 2));
  late Animation _animation;

  @override
  void initState() {
    _animation = Tween(begin: 0.0, end: 12.0).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );
    _updateAnimation();
    super.initState();
  }

  void _updateAnimation() {
    if (widget.audioActivity?.status == 'recording') {
      _animationController.repeat(reverse: true);
    } else {
      _animationController.stop();
    }
  }

  @override
  void didUpdateWidget(covariant SoundRecordWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.audioActivity?.status != widget.audioActivity?.status) {
      _updateAnimation();
    }
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.audioActivity?.status ?? 'starting';
    final duration = widget.audioActivity?.time ?? '';
    final enlargedDuration = MediaQuery.textScalerOf(context).scale(35) > 50;
    final label = switch (status) {
      'recording' => 'Gravando',
      'paused' => 'Gravação interrompida. Pare e inicie uma nova gravação.',
      'stopped' => 'Salvo neste aparelho',
      'finalizing' => 'Confirmando salvamento',
      'unconfirmed' => 'Salvamento não confirmado',
      'needs_user_action' => 'Gravação interrompida. Inicie uma nova gravação.',
      'interrupted' => 'Gravação interrompida',
      'resuming' => 'Preparando gravação',
      'failed' || 'error' => 'Falha na gravação',
      'idle' => 'Gravação não iniciada',
      _ => 'Iniciando gravação',
    };
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            identifier: 'audio-stop',
            label:
                status == 'recording' ? 'Encerrar gravação' : 'Fechar gravação',
            button: true,
            // The tap lives here, and InkWell is kept out of the semantics tree:
            // its own node would absorb the duration/state children and the
            // `e2e/maestro` flows would only see this label.
            onTap: () => widget.onPressed?.call(),
            explicitChildNodes: true,
            child: InkWell(
              excludeFromSemantics: true,
              onTap: () => widget.onPressed?.call(),
              child: Ink(
                width: 200,
                height: 200,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: DesignSystemColors.easterPurple,
                  boxShadow: status != 'recording'
                      ? []
                      : [
                          for (int i = 1; i <= 5; i++)
                            BoxShadow(
                              color: DesignSystemColors.easterPurple.withValues(
                                  alpha: _animationController.value / 2),
                              spreadRadius: i * _animation.value as double,
                            )
                        ],
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    const Icon(
                      Icons.mic,
                      color: Colors.white,
                      size: 42,
                    ),
                    if (duration.isNotEmpty && !enlargedDuration)
                      Semantics(
                        container: true,
                        identifier: 'audio-duration',
                        child: SizedBox(
                          width: 180,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              duration,
                              style: const TextStyle(
                                fontFamily: 'Lato',
                                fontSize: 35.0,
                                color: Colors.white,
                                fontWeight: FontWeight.normal,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (status != 'paused')
                      Semantics(
                        container: true,
                        identifier: 'audio-state-$status',
                        liveRegion: true,
                        child: Text(label,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14)),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (duration.isNotEmpty && enlargedDuration)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                container: true,
                identifier: 'audio-duration',
                child: Text(
                  duration,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Lato',
                    fontSize: 35,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          if (status == 'paused')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                container: true,
                identifier: 'audio-state-paused',
                liveRegion: true,
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
