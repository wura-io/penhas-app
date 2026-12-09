import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recording fixtures wait for recording state, not removed pause button',
      () async {
    for (final name in [
      'native-audio-offline',
      'native-audio-fixture-start',
      'native-audio-fixture-stop',
      'ios-native-record-start',
    ]) {
      final flow = await File('e2e/maestro/$name.yaml').readAsString();
      expect(flow, contains('id: audio-state-recording'), reason: name);
      expect(flow, isNot(contains('id: audio-pause')), reason: name);
    }
  });
}
