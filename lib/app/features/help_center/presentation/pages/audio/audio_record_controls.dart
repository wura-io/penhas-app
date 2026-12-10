import 'package:flutter/material.dart';

import '../../../../../core/managers/audio_record_services.dart';

class AudioRecordControls extends StatelessWidget {
  const AudioRecordControls({
    super.key,
    this.activity,
  });

  final AudioActivity? activity;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (activity?.recoveryWarnings.isNotEmpty ?? false)
          Semantics(
            container: true,
            identifier: 'audio-recovery-warning',
            child: const Text(
              'Há áudio preservado que precisa de verificação. O envio dos trechos incertos está bloqueado.',
            ),
          ),
      ],
    );
  }
}
