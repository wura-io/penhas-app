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
  late Animation<double> _animation;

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
    final desiredDiameter = (MediaQuery.textScalerOf(context).scale(35) * 4.5)
        .clamp(200.0, double.infinity);
    final status = widget.audioActivity?.status ?? 'starting';
    final canStop =
        ['recording', 'paused', 'interrupted', 'resuming'].contains(status);
    final durationText = widget.audioActivity?.time ?? '';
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
    return LayoutBuilder(builder: (context, constraints) {
      final narrow = desiredDiameter > constraints.maxWidth;
      final diameter = narrow ? constraints.maxWidth : desiredDiameter;
      final durationOutside = narrow || enlargedDuration;
      final compact = diameter <
          (42 + MediaQuery.textScalerOf(context).scale(14) * 3 * 1.4)
              .clamp(160.0, double.infinity);
      final duration = Semantics(
        container: true,
        identifier: 'audio-duration',
        child: Text(
          durationText,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Lato',
            fontSize: 35,
            color: narrow ? DesignSystemColors.darkIndigo : Colors.white,
          ),
        ),
      );
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              container: true,
              identifier: 'audio-stop',
              label: canStop ? 'Parar gravação' : 'Fechar gravação',
              button: widget.onPressed != null,
              onTap: widget.onPressed,
              explicitChildNodes: true,
              child: InkWell(
                excludeFromSemantics: true,
                onTap: widget.onPressed,
                child: AnimatedBuilder(
                  animation: _animationController,
                  builder: (context, child) => Ink(
                    width: diameter,
                    height: diameter,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: DesignSystemColors.bluishPurple,
                      boxShadow: status != 'recording'
                          ? []
                          : [
                              for (int i = 1; i <= 5; i++)
                                BoxShadow(
                                  color: DesignSystemColors.easterPurple
                                      .withValues(
                                          alpha:
                                              _animationController.value / 2),
                                  spreadRadius: i * _animation.value,
                                )
                            ],
                    ),
                    child: child,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(canStop ? Icons.stop : Icons.mic,
                          color: Colors.white, size: 42),
                      if (canStop && !compact)
                        const ExcludeSemantics(
                          child: Text('Parar gravação',
                              style:
                                  TextStyle(color: Colors.white, fontSize: 14)),
                        ),
                      if (!durationOutside && durationText.isNotEmpty) duration,
                    ],
                  ),
                ),
              ),
            ),
            if (canStop && compact)
              InkWell(
                excludeFromSemantics: true,
                canRequestFocus: false,
                onTap: widget.onPressed,
                child: const ExcludeSemantics(
                  child: Text('Parar gravação',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: DesignSystemColors.darkIndigo, fontSize: 14)),
                ),
              ),
            if (durationOutside && durationText.isNotEmpty) duration,
            Semantics(
              container: true,
              identifier: 'audio-state-$status',
              liveRegion: true,
              child: Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: DesignSystemColors.darkIndigo, fontSize: 14)),
            ),
            if (status != 'recording' &&
                (widget.audioActivity?.gapCount ?? 0) > 0)
              Semantics(
                container: true,
                child: Text(
                  widget.audioActivity!.gapCount == 1
                      ? '1 lacuna na gravação'
                      : '${widget.audioActivity!.gapCount} lacunas na gravação',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: DesignSystemColors.darkIndigo, fontSize: 12),
                ),
              ),
            if (status == 'recording') const SizedBox(height: 60),
          ],
        ),
      );
    });
  }
}
