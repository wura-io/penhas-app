import 'dart:async';
import 'dart:developer';

import 'package:flutter_background_service/flutter_background_service.dart';

import '../../../shared/logger/log.dart';
import '../background_task_manager.dart';
import '../background_task_registry.dart';

class BackgroundTaskManager extends IBackgroundTaskManager {
  BackgroundTaskManager({
    IBackgroundTaskRegistry registry = const BackgroundTaskRegistry(),
    FlutterBackgroundService? service,
  })  : _registry = registry,
        _service = service ?? FlutterBackgroundService();

  final FlutterBackgroundService _service;
  final IBackgroundTaskRegistry _registry;
  final _activeTasks = <Future<void>>{};
  final _pendingStarts = <Future<void>>{};
  bool _quiescing = false;

  static IBackgroundTaskManager? _instance;

  static IBackgroundTaskManager get instance =>
      _instance ??= BackgroundTaskManager();

  static set instance(IBackgroundTaskManager value) => _instance = value;

  @override
  Future<void> registerDispatcher(Function callbackDispatcher) async {
    _service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: _onBackgroundServiceStart,
        isForegroundMode: true,
        autoStart: true,
        foregroundServiceTypes: [
          AndroidForegroundType.mediaPlayback,
          AndroidForegroundType.dataSync
        ],
      ),
      iosConfiguration: IosConfiguration(
        onForeground: _onBackgroundServiceStart,
        onBackground: _onIosBackground,
      ),
    );
  }

  static Future<bool> _onIosBackground(ServiceInstance service) async {
    log('iOS Background Task Running');
    service
        .on('stopService')
        .listen((event) => unawaited(_stopAfterQuiescing(service, event)));
    return true;
  }

  static void _onBackgroundServiceStart(ServiceInstance service) async {
    service
        .on('stopService')
        .listen((event) => unawaited(_stopAfterQuiescing(service, event)));
    if (service is AndroidServiceInstance) {
      service.setAsForegroundService();

      service.setForegroundNotificationInfo(
        title: 'Background Service Running',
        content: 'Tap to return to the app',
      );
    }

    log('Background service started');
  }

  static Future<void> _stopAfterQuiescing(
      ServiceInstance service, Map<String, dynamic>? event) async {
    final manager = BackgroundTaskManager.instance;
    await manager.quiesce();
    service.invoke('stopServiceAck', event);
    await service.stopSelf();
  }

  @override
  void schedule(String taskName) {
    if (_quiescing) return;
    log('Scheduling task: $taskName');

    final start = _service.startService().then<void>((_) {
      if (!_quiescing) _service.invoke(taskName);
    }).catchError((e, stack) {
      logError('Error starting service: $e', stack);
    });
    _pendingStarts.add(start);
    unawaited(start.whenComplete(() => _pendingStarts.remove(start)));
  }

  @override
  void runPendingTasks() {
    _service.on('executeTask').listen((event) {
      final taskName = event?['taskName'] as String?;
      if (taskName != null && !_quiescing) {
        final work = Future<void>.sync(() async {
          log('Executing task: $taskName');
          await _runTaskByName(taskName);
        }).catchError((Object e, StackTrace stack) {
          logError('Task execution error: $e', stack);
        });
        _activeTasks.add(work);
        unawaited(work.whenComplete(() => _activeTasks.remove(work)));
      }
    });
  }

  @override
  Future<void> quiesce() async {
    _quiescing = true;
    await Future.wait([..._pendingStarts, ..._activeTasks]);
  }

  @override
  void resume() {
    _quiescing = false;
  }

  Future<void> _runTaskByName(String taskName) async {
    final taskDefinition = _registry.definitionByName(taskName);
    final task = taskDefinition.taskProvider();
    await task.execute();
  }
}
