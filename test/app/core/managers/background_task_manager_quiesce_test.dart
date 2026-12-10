import 'dart:async';

import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/managers/background_task_manager.dart';
import 'package:penhas/app/core/managers/impl/background_task_manager.dart';

class _Service extends Mock implements FlutterBackgroundService {}

class _Task extends BackgroundTask {
  final started = Completer<void>();
  final release = Completer<void>();
  int runs = 0;

  @override
  Future<bool> execute() async {
    runs++;
    if (!started.isCompleted) started.complete();
    await release.future;
    return true;
  }
}

class _Registry extends IBackgroundTaskRegistry {
  const _Registry(this.task);

  final _Task task;

  @override
  TaskDefinition definitionByName(String taskName) =>
      TaskDefinition(taskProvider: () => task);
}

void main() {
  test('quiescing waits for active work and rejects subsequent tasks',
      () async {
    final task = _Task();
    final events = StreamController<Map<String, dynamic>?>();
    addTearDown(events.close);
    final service = _Service();
    when(() => service.on('executeTask')).thenAnswer((_) => events.stream);
    final manager = BackgroundTaskManager(
      registry: _Registry(task),
      service: service,
    );
    manager.runPendingTasks();
    events.add({'taskName': 'pending'});
    await task.started.future.timeout(const Duration(seconds: 1));

    var finished = false;
    final quiescing = manager.quiesce().then((_) => finished = true);
    events.add({'taskName': 'new'});
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    task.release.complete();
    await quiescing;
    expect(task.runs, 1);
  });

  test('quiescing waits for a service start and prevents late scheduling',
      () async {
    final start = Completer<bool>();
    final service = _Service();
    when(() => service.startService()).thenAnswer((_) => start.future);
    final manager = BackgroundTaskManager(
      registry: _Registry(_Task()),
      service: service,
    );
    manager.schedule('pending');
    final quiescing = manager.quiesce();
    var finished = false;
    quiescing.then((_) => finished = true);
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    start.complete(true);
    await quiescing;
    manager.schedule('new');
    await Future<void>.delayed(Duration.zero);
    verifyNever(() => service.invoke('pending'));
    verifyNever(() => service.invoke('new'));
    verify(() => service.startService()).called(1);
  });
}
