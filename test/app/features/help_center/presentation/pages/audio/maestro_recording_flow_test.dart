import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

Iterable<Map> _commands(List<dynamic> flow) sync* {
  for (final item in flow) {
    if (item is! Map) continue;
    final nested = item['repeat'];
    if (nested is Map && nested['commands'] is List) {
      yield* _commands(nested['commands'] as List<dynamic>);
    } else {
      yield item;
    }
  }
}

bool _waitsForRecording(String flow) {
  final commands = _commands(loadYamlStream(flow).last as List<dynamic>);
  return commands.any((command) {
    final wait = command['extendedWaitUntil'];
    return wait is Map &&
        wait['visible'] is Map &&
        (wait['visible'] as Map)['id'] == 'audio-state-recording';
  });
}

Iterable<String> _ids(dynamic value) sync* {
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key == 'id' && entry.value is String) {
        yield entry.value as String;
      }
      yield* _ids(entry.value);
    }
  } else if (value is List) {
    for (final entry in value) {
      yield* _ids(entry);
    }
  }
}

void main() {
  test('comments and tap selectors cannot satisfy the recording wait', () {
    expect(_waitsForRecording('''
appId: example
---
- tapOn:
    id: audio-state-recording
# - extendedWaitUntil:
#     visible:
#       id: audio-state-recording
'''), isFalse);
  });

  test('recording fixtures wait for recording state, not removed pause button',
      () async {
    for (final name in [
      'native-audio-offline',
      'native-audio-fixture-start',
      'native-audio-fixture-stop',
      'ios-native-record-start',
    ]) {
      final flow = await File('e2e/maestro/$name.yaml').readAsString();
      expect(_waitsForRecording(flow), isTrue, reason: name);
      expect(_ids(loadYamlStream(flow)), isNot(contains('audio-pause')),
          reason: name);
    }
  });
}
