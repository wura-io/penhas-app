import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:modular_test/modular_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:penhas/app/app_module.dart';
import 'package:penhas/app/core/analytics/analytics_wrapper.dart';
import 'package:penhas/app/core/data/authorization_status.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/managers/background_task_manager.dart';
import 'package:penhas/app/core/managers/impl/background_task_manager.dart';
import 'package:penhas/app/core/error/exceptions.dart';
import 'package:penhas/app/core/network/api_client.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/core/remoteconfig/i_remote_config.dart';
import 'package:penhas/app/core/remoteconfig/remote_config.dart';
import 'package:penhas/app/core/storage/cache_storage.dart';
import 'package:penhas/app/core/storage/impl/hive_cache_storage.dart';
import 'package:penhas/app/core/storage/i_local_storage.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _MemoryStorage implements ILocalStorage {
  final _data = <String, String>{};
  Completer<void>? hashDeletion;
  final hashDeletionStarted = Completer<void>();
  bool failAfterTokenWrite = false;

  @override
  Future<bool> hasKey(String key) async => _data.containsKey(key);

  @override
  Future<String?> get(String key) async => _data[key];

  @override
  Future<void> put(String key, String? value) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
    if (key == 'br.com.penhas.tokenServer' && failAfterTokenWrite) {
      throw StateError('preferences write failed after secure token update');
    }
  }

  @override
  Future<void> delete(String key) async {
    if (key == 'br.com.penhas.offlineHash' && hashDeletion != null) {
      if (!hashDeletionStarted.isCompleted) hashDeletionStarted.complete();
      await hashDeletion!.future;
    }
    _data.remove(key);
  }
}

class _Hive extends Mock implements HiveInterface {}

class _Analytics extends Mock implements AnalyticsWrapper {}

class _BackgroundService extends Mock implements FlutterBackgroundService {
  @override
  Future<bool> isRunning() async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Analytics analytics;
  setUp(() {
    analytics = _Analytics();
    when(() => analytics.clearAccountProperties()).thenAnswer((_) async {});
  });
  group(AppModule, () {
    setUp(() {
      cleanGlobals();
      initModule(
        AppModule(),
        replaceBinds: [Bind.lazySingleton<AnalyticsWrapper>((_) => analytics)],
      );
    });

    test(
      'ICacheStorage should be HiveCacheStorage instance',
      () {
        // arrange
        SharedPreferencesStorePlatform.instance =
            InMemorySharedPreferencesStore.empty();

        // act
        final instance = Modular.get<ICacheStorage>();

        // assert
        expect(instance, isA<HiveCacheStorage>());
      },
    );

    test(
      'IRemoteConfigService should be RemoteConfigService instance',
      () {
        // act
        final instance = Modular.get<IRemoteConfigService>();

        // assert
        expect(instance, isA<RemoteConfigService>());
      },
    );

    test(
      'IBackgroundTaskManager should be BackgroundTaskManager instance',
      () {
        // act
        final instance = Modular.get<IBackgroundTaskManager>();

        // assert
        expect(instance, isA<BackgroundTaskManager>());
      },
    );

    test('authentication and feed share one observable session', () {
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.empty();
      final login = Modular.get<IAppConfiguration>();
      final logout = Modular.get<IAppConfiguration>();
      final feed = Modular.get<IApiServerConfigure>();
      final rebuiltFeed = Modular.get<IApiServerConfigure>();

      expect(identical(login, logout), isTrue);
      expect(identical(feed, rebuiltFeed), isTrue);
      expect(feed, isA<ApiServerConfigure>());
    });
  });

  test('production bindings notify the feed on session save and removal',
      () async {
    final storage = _MemoryStorage();
    cleanGlobals();
    addTearDown(cleanGlobals);
    initModule(AppModule(), replaceBinds: [
      Bind.lazySingleton<ILocalStorage>((_) => storage),
      Bind.lazySingleton<AnalyticsWrapper>((_) => analytics),
    ]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), null);
    });
    expect(Modular.get<ILocalStorage>(), same(storage));
    final auth = Modular.get<IAppConfiguration>();
    final feed = Modular.get<IApiServerConfigure>();
    final changes = <String?>[];
    (feed as Listenable).addListener(() {
      changes.add(storage._data['br.com.penhas.tokenServer']);
    });

    await auth.saveApiToken(token: '');
    await auth.saveApiToken(token: null);

    expect(changes, [null, '', '', null]);
    expect(await feed.apiToken, '');
  });

  test('production feed invalidates after a partial token write failure',
      () async {
    final storage = _MemoryStorage()
      .._data['br.com.penhas.tokenServer'] = 'previous-session'
      ..failAfterTokenWrite = true;
    cleanGlobals();
    addTearDown(cleanGlobals);
    initModule(AppModule(), replaceBinds: [
      Bind.lazySingleton<ILocalStorage>((_) => storage),
      Bind.lazySingleton<AnalyticsWrapper>((_) => analytics),
    ]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), null);
    });
    final auth = Modular.get<IAppConfiguration>();
    final feed = Modular.get<IApiServerConfigure>();
    var changes = 0;
    (feed as Listenable).addListener(() => changes++);
    expect(await feed.apiToken, 'previous-session');

    await expectLater(
        auth.saveApiToken(token: 'new-session'), throwsStateError);

    expect(storage._data['br.com.penhas.tokenServer'], 'new-session');
    expect(storage._data['br.com.penhas.logoutCleanupPending'], 'pending');
    expect(changes, 2);
    expect(await auth.authorizationStatus, AuthorizationStatus.anonymous);
    expect(await feed.apiToken, isEmpty);
  });

  test('partial token write blocks authenticated requests before network',
      () async {
    PackageInfo.setMockInitialValues(
      appName: 'Penhas',
      packageName: 'br.com.penhas',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    final storage = _MemoryStorage()
      .._data['br.com.penhas.tokenServer'] = 'previous-session'
      ..failAfterTokenWrite = true;
    cleanGlobals();
    addTearDown(cleanGlobals);
    initModule(AppModule(), replaceBinds: [
      Bind.lazySingleton<ILocalStorage>((_) => storage),
      Bind.lazySingleton<AnalyticsWrapper>((_) => analytics),
    ]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), null);
    });
    await expectLater(
        Modular.get<IAppConfiguration>().saveApiToken(token: 'partial'),
        throwsStateError);
    final requests = <http.Request>[];
    final api = ApiProvider(
        serverConfiguration: Modular.get<IApiServerConfigure>(),
        apiClient: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 200);
        }));

    await expectLater(api.get(path: '/me/tarefas'),
        throwsA(isA<ApiProviderSessionChangedError>()));
    expect(requests, isEmpty);
  });

  test('production feed invalidates on logout before cleanup finishes',
      () async {
    final storage = _MemoryStorage()
      .._data['br.com.penhas.tokenServer'] = 'previous-session'
      ..hashDeletion = Completer<void>();
    final hive = _Hive();
    when(() => hive.deleteFromDisk()).thenAnswer((_) async {});
    when(() => hive.deleteBoxFromDisk('escape_manual_tasks'))
        .thenAnswer((_) async {});
    cleanGlobals();
    addTearDown(cleanGlobals);
    initModule(AppModule(), replaceBinds: [
      Bind.lazySingleton<ILocalStorage>((_) => storage),
      Bind.lazySingleton<IAppConfiguration>((i) => AppConfiguration(
            storage: i.get<ILocalStorage>(),
            hive: hive,
            flutterBackgroundService: _BackgroundService(),
          )),
    ]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), null);
    });
    final auth = Modular.get<IAppConfiguration>();
    final feed = Modular.get<IApiServerConfigure>();
    expect(await feed.apiToken, 'previous-session');
    final notified = Completer<void>();
    (feed as Listenable).addListener(() => notified.complete());

    final logout = auth.logout();
    await notified.future.timeout(const Duration(seconds: 2));
    expect(await feed.apiToken, '');
    await storage.hashDeletionStarted.future
        .timeout(const Duration(seconds: 2));
    expect(storage.hashDeletion!.isCompleted, isFalse);
    final logoutFailure = expectLater(logout, throwsStateError);
    storage.hashDeletion!.completeError(StateError('later cleanup failed'));
    await logoutFailure;
  });
}
