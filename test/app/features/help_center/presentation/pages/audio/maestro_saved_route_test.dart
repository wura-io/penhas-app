import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recording flows visit saved list before expecting the start control',
      () async {
    for (final name in [
      'native-audio',
      'native-audio-offline',
      'native-audio-fixture-stop',
    ]) {
      final flow = await File('e2e/maestro/$name.yaml').readAsString();
      final stoppedAt =
          RegExp(r'id:\s*"?audio-stop"?').firstMatch(flow)?.start ?? -1;
      expect(stoppedAt, greaterThanOrEqualTo(0), reason: name);
      final destination = flow.substring(stoppedAt);
      final savedAt = destination.indexOf('Minhas gravações');
      expect(savedAt, greaterThanOrEqualTo(0), reason: name);
      final startAt =
          RegExp(r'id:\s*"?audio-start"?').firstMatch(destination)?.start ?? -1;
      expect(startAt, greaterThan(savedAt), reason: name);
    }
  });
}
