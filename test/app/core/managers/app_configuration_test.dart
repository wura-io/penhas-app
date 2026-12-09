import 'dart:async';
import 'dart:convert';

import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:penhas/app/core/data/authorization_status.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/core/storage/i_local_storage.dart';
import 'package:penhas/app/features/appstate/domain/entities/app_state_entity.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group(AppConfiguration, () {
    const apiTokenKey = 'br.com.penhas.tokenServer';
    const cleanupPendingKey = 'br.com.penhas.logoutCleanupPending';
    const offlineHashKey = 'br.com.penhas.offlineHash';
    const appModeKey = 'br.com.penhas.appConfigurationModes';

    late ILocalStorage localStorage;
    late IAppConfiguration appConfiguration;
    late MockHive mockHive;
    setUp(() {
      mockHive = MockHive();
      localStorage = LocalStorageMock();
      when(() => localStorage.get(cleanupPendingKey))
          .thenAnswer((_) async => null);
      when(() => localStorage.put(cleanupPendingKey, 'pending'))
          .thenAnswer((_) async {});
      when(() => localStorage.delete(cleanupPendingKey))
          .thenAnswer((_) async {});
      PathProviderPlatform.instance = MockPathProviderPlatform();

      appConfiguration = AppConfiguration(
        storage: localStorage,
        hive: mockHive,
      );
    });

    test(
      'should retrieve api key from storage',
      () async {
        // arrange
        const expectedApiKey = 'mocked api key';

        when(() => localStorage.get(apiTokenKey))
            .thenAnswer((_) async => expectedApiKey);

        // act
        final actualApiKey = await appConfiguration.apiToken;

        // assert
        expect(actualApiKey, expectedApiKey);
      },
    );

    test(
      'when api key is null `authorizationStatus` should be `anonymous`',
      () async {
        // arrange
        when(() => localStorage.get(apiTokenKey)).thenAnswer((_) async => null);

        // act
        final actualAuthorizationStatus =
            await appConfiguration.authorizationStatus;

        // assert
        expect(actualAuthorizationStatus, AuthorizationStatus.anonymous);
      },
    );

    test(
      'when api key is not null `authorizationStatus` should be `authenticated`',
      () async {
        // arrange
        when(() => localStorage.get(apiTokenKey))
            .thenAnswer((_) async => 'not null api key');

        // act
        final actualAuthorizationStatus =
            await appConfiguration.authorizationStatus;

        // assert
        expect(actualAuthorizationStatus, AuthorizationStatus.authenticated);
      },
    );

    test(
      'catch error on `authorizationStatus`',
      () async {
        // arrange
        when(() => localStorage.get(apiTokenKey)).thenAnswer((_) async {
          throw ('Some error');
        });

        // act
        final actualAuthorizationStatus =
            await appConfiguration.authorizationStatus;

        // assert
        expect(actualAuthorizationStatus, AuthorizationStatus.anonymous);
      },
    );

    test(
      'should retrieve offlineHash from storage',
      () async {
        // arrange
        const expectedOfflineHash = 'mocked offline hash';

        when(() => localStorage.get(offlineHashKey))
            .thenAnswer((_) async => expectedOfflineHash);

        // act
        final actualOfflineHash = await appConfiguration.offlineHash;

        // assert
        expect(actualOfflineHash, expectedOfflineHash);
      },
    );

    test(
      'should return empty string when offlineHash is null',
      () async {
        // arrange
        when(() => localStorage.get(offlineHashKey))
            .thenAnswer((_) async => null);

        // act
        final actualOfflineHash = await appConfiguration.offlineHash;

        // assert
        expect(actualOfflineHash, '');
      },
    );

    test(
      'when app mode is null `appMode` should be default',
      () async {
        // arrange
        const expectedAppMode = AppStateModeEntity();

        when(() => localStorage.get(appModeKey)).thenAnswer((_) async => null);

        // act
        final actualAppMode = await appConfiguration.appMode;

        // assert
        expect(actualAppMode, expectedAppMode);
      },
    );

    test(
      'when app mode is not null `appMode` should be parsed',
      () async {
        // arrange
        const expectedAppMode = AppStateModeEntity(hasActivedGuardian: true);

        when(() => localStorage.get(appModeKey))
            .thenAnswer((_) async => jsonEncode(expectedAppMode.toJson()));

        // act
        final actualAppMode = await appConfiguration.appMode;

        // assert
        expect(actualAppMode, expectedAppMode);
      },
    );

    test(
      '`saveApiToken` should put value to storage',
      () async {
        // arrange
        const token = 'api token to be saved';
        var sessionChanges = 0;
        ApiServerConfigure(appConfiguration: appConfiguration)
            .addListener(() => sessionChanges++);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), (_) async => null);
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                  const MethodChannel('penhas/evidence'), null);
        });
        when(() => localStorage.get(apiTokenKey)).thenAnswer((_) async => null);
        when(() => localStorage.delete(offlineHashKey))
            .thenAnswer((_) async {});

        when(() => localStorage.put(apiTokenKey, token))
            .thenAnswer((_) async {});

        // act
        await appConfiguration.saveApiToken(token: token);

        // assert
        verify(() => localStorage.put(apiTokenKey, token)).called(1);
        expect(sessionChanges, 1);
      },
    );

    test(
      '`saveAppModes` should put value to storage',
      () async {
        // arrange
        const appMode = AppStateModeEntity();
        final expectedAppMode = jsonEncode(appMode.toJson());

        when(() => localStorage.put(appModeKey, expectedAppMode))
            .thenAnswer((_) async {});

        // act
        await appConfiguration.saveAppModes(appMode);

        // assert
        verify(() => localStorage.put(appModeKey, expectedAppMode)).called(1);
      },
    );

    test(
      '`saveHash` should put value to storage',
      () async {
        // arrange
        const hash = 'hash to be saved';

        when(() => localStorage.put(any(), any()))
            .thenAnswer((_) => Future.value());

        // act
        await appConfiguration.saveHash(hash: hash);

        // assert
        verify(() => localStorage.put(offlineHashKey, hash)).called(1);
      },
    );

    test(
      '`logout` should delete api token and offline hash from storage',
      skip: true,
      () async {
        // arrange
        when(() => localStorage.delete(any()))
            .thenAnswer((_) => Future.value());

        when(() => mockHive.deleteFromDisk()).thenAnswer((_) => Future.value());

        // act
        await appConfiguration.logout();

        // assert
        verify(() => localStorage.delete(apiTokenKey)).called(1);
        verify(() => localStorage.delete(offlineHashKey)).called(1);
      },
    );

    test('logout invalidates session even when later cleanup fails', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey))
          .thenThrow(StateError('hash cleanup failed'));
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      var changes = 0;
      (appConfiguration as Listenable).addListener(() => changes++);

      await expectLater(appConfiguration.logout(), throwsStateError);
      expect(changes, 1);
      verify(() => localStorage.delete(apiTokenKey)).called(1);
    });

    test('token deletion failure preserves local data and does not notify',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      when(() => localStorage.delete(apiTokenKey))
          .thenThrow(StateError('token deletion failed'));
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      var changes = 0;
      (appConfiguration as Listenable).addListener(() => changes++);

      await expectLater(appConfiguration.logout(), throwsStateError);
      verifyNever(() => localStorage.delete(offlineHashKey));
      verifyNever(() => mockHive.deleteFromDisk());
      expect(changes, 0);
    });

    test('new session waits until logout cleanup has settled', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final cleanup = Completer<void>();
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey))
          .thenAnswer((_) => cleanup.future);
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      when(() => localStorage.get(apiTokenKey)).thenAnswer((_) async => null);
      when(() => localStorage.put(apiTokenKey, '')).thenAnswer((_) async {});

      final logout = appConfiguration.logout();
      await untilCalled(() => localStorage.delete(offlineHashKey));
      final login = appConfiguration.saveApiToken(token: '');
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => localStorage.put(apiTokenKey, ''));

      cleanup.completeError(StateError('cleanup failed'));
      await expectLater(logout, throwsStateError);
      await expectLater(login, throwsStateError);
      verifyNever(() => localStorage.put(apiTokenKey, ''));
    });

    test('logout waits for a token write that started first', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final read = Completer<String?>();
      when(() => localStorage.get(apiTokenKey)).thenAnswer((_) => read.future);
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => localStorage.put(apiTokenKey, '')).thenAnswer((_) async {});
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk())
          .thenThrow(StateError('cleanup unavailable'));

      final saving = appConfiguration.saveApiToken(token: '');
      await untilCalled(() => localStorage.get(apiTokenKey));
      final logout = appConfiguration.logout();
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => localStorage.delete(apiTokenKey));
      read.complete('previous-session');
      await saving;
      await expectLater(logout, throwsStateError);
      verifyInOrder([
        () => localStorage.put(apiTokenKey, ''),
        () => localStorage.delete(apiTokenKey)
      ]);
    });

    test('synchronous Hive failure still waits for hash cleanup', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final hash = Completer<void>();
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey))
          .thenAnswer((_) => hash.future);
      when(() => mockHive.deleteFromDisk())
          .thenThrow(StateError('Hive failed synchronously'));

      final logout = appConfiguration.logout();
      await untilCalled(() => mockHive.deleteFromDisk());
      var settled = false;
      final completion =
          expectLater(logout, throwsStateError).then((_) => settled = true);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      hash.complete();
      await completion;
      verify(() => localStorage.delete(offlineHashKey)).called(1);
    });

    test('cleanup failure still stops the service and clears user directories',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final background = MockBackgroundService();
      appConfiguration = AppConfiguration(
          storage: localStorage,
          hive: mockHive,
          flutterBackgroundService: background);
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk())
          .thenThrow(StateError('Hive unavailable'));

      await expectLater(appConfiguration.logout(), throwsStateError);
      verify(() => background.invoke('stopService')).called(1);
      expect(
          (PathProviderPlatform.instance as MockPathProviderPlatform)
              .appSupportRequested,
          isTrue);
    });

    test('successful logout is shared and a new login waits for cleanup',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final hash = Completer<void>();
      final background = MockBackgroundService();
      appConfiguration = AppConfiguration(
        storage: localStorage,
        hive: mockHive,
        flutterBackgroundService: background,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey))
          .thenAnswer((_) => hash.future);
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      when(() => localStorage.get(apiTokenKey)).thenAnswer((_) async => null);
      when(() => localStorage.put(apiTokenKey, 'new-session'))
          .thenAnswer((_) async {});
      var notifications = 0;
      (appConfiguration as Listenable).addListener(() => notifications++);

      final firstLogout = appConfiguration.logout();
      final secondLogout = appConfiguration.logout();
      await untilCalled(() => localStorage.delete(offlineHashKey));
      expect(notifications, 1);
      final login = appConfiguration.saveApiToken(token: 'new-session');
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => localStorage.put(apiTokenKey, 'new-session'));
      hash.complete();
      await Future.wait([firstLogout, secondLogout]);
      await login;
      verify(() => localStorage.delete(apiTokenKey)).called(1);
      verify(() => mockHive.deleteFromDisk()).called(1);
      verify(() => localStorage.put(apiTokenKey, 'new-session')).called(1);
      expect(notifications, 2);
    });

    test('incomplete cleanup blocks another account after app restart',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'previous-session';
      final background = MockBackgroundService();
      when(() => mockHive.deleteFromDisk())
          .thenThrow(StateError('Hive unavailable'));
      final first = AppConfiguration(
          storage: storage,
          hive: mockHive,
          flutterBackgroundService: background);

      await expectLater(first.logout(), throwsStateError);
      expect(storage.data[apiTokenKey], isNull);
      final restarted = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: background,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );
      await expectLater(
          restarted.saveApiToken(token: 'new-session'), throwsStateError);
      expect(storage.data[apiTokenKey], isNull);
    });
  });
}

class LocalStorageMock extends Mock implements ILocalStorage {}

class _MemoryStorage implements ILocalStorage {
  final data = <String, String>{};

  @override
  Future<bool> hasKey(String key) async => data.containsKey(key);

  @override
  Future<String?> get(String key) async => data[key];

  @override
  Future<void> put(String key, String? value) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete(String key) async => data.remove(key);
}

class MockHive extends Mock implements HiveInterface {}

class MockBackgroundService extends Mock implements FlutterBackgroundService {}

class MockPathProviderPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  bool appSupportRequested = false;

  @override
  Future<String?> getTemporaryPath() async => '/tmp';

  @override
  Future<String?> getApplicationSupportPath() async {
    appSupportRequested = true;
    return '/tmp/invalid-app-support-path';
  }
}
