import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:penhas/app/core/analytics/analytics_wrapper.dart';
import 'package:penhas/app/core/managers/background_task_manager.dart';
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
      when(() => mockHive.deleteBoxFromDisk('escape_manual_tasks'))
          .thenAnswer((_) async {});
      localStorage = LocalStorageMock();
      when(() => localStorage.delete('br.com.penhas.userProfile'))
          .thenAnswer((_) async {});
      when(() => localStorage.delete(appModeKey)).thenAnswer((_) async {});
      when(() => localStorage.delete('br.com.penhas.appModules'))
          .thenAnswer((_) async {});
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
        flutterBackgroundService: MockBackgroundService(),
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
        'pending logout prevents reopening an authenticated session on restart',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      when(() => mockHive.deleteFromDisk())
          .thenThrow(StateError('cleanup unavailable'));
      final storage = _MemoryStorage()
        ..data[apiTokenKey] = 'previous-session'
        ..data[cleanupPendingKey] = 'pending';
      final restarted = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );

      expect(
          await restarted.authorizationStatus, AuthorizationStatus.anonymous);
      expect(await restarted.apiToken, isEmpty);
      await expectLater(
          restarted.saveApiToken(token: 'another-account'), throwsStateError);
    });

    test('unreadable cleanup marker never exposes a saved token', () async {
      final storage = _FailMarkerReadStorage()
        ..data[apiTokenKey] = 'previous-session';
      final configuration = AppConfiguration(storage: storage, hive: mockHive);

      expect(await configuration.apiToken, isEmpty);
      expect(await configuration.authorizationStatus,
          AuthorizationStatus.anonymous);
    });

    test('partial marker deletion never publishes a failed login after restart',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _DeleteMarkerThenFailStorage();
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );

      await expectLater(configuration.saveApiToken(token: 'partially-saved'),
          throwsStateError);
      expect(await configuration.apiToken, isEmpty);
      expect(await configuration.authorizationStatus,
          AuthorizationStatus.anonymous);
      expect(storage.data[cleanupPendingKey], 'pending');

      final restarted = AppConfiguration(storage: storage, hive: mockHive);
      expect(await restarted.apiToken, isEmpty);
      expect(
          await restarted.authorizationStatus, AuthorizationStatus.anonymous);
    });

    test('failed marker restoration removes the partially published token',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _DeleteMarkerThenFailStorage()..failRestoration = true;
      final configuration = AppConfiguration(storage: storage, hive: mockHive);

      await expectLater(configuration.saveApiToken(token: 'partially-saved'),
          throwsStateError);
      expect(storage.data[apiTokenKey], isNull);
      final restarted = AppConfiguration(storage: storage, hive: mockHive);
      expect(await restarted.apiToken, isEmpty);
      expect(
          await restarted.authorizationStatus, AuthorizationStatus.anonymous);
    });

    test('superseded login with a delayed marker deletion remains quarantined',
        () async {
      var suspends = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('penhas/evidence'),
              (call) async {
        if (call.method == 'suspend' && ++suspends == 2) {
          throw PlatformException(code: 'unavailable');
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _BlockedMarkerDeletionStorage();
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );
      final obsolete = configuration.saveApiToken(token: 'obsolete');
      final obsoleteFailure = expectLater(obsolete, throwsStateError);
      await storage.deletionStarted.future.timeout(const Duration(seconds: 1));
      final logoutFailure =
          expectLater(configuration.logout(), throwsException);
      storage.allowDeletion.complete();
      await obsoleteFailure;
      await logoutFailure;

      expect(await configuration.apiToken, isEmpty);
      expect(storage.data[cleanupPendingKey], 'pending');
      final restarted = AppConfiguration(storage: storage, hive: mockHive);
      expect(await restarted.apiToken, isEmpty);
    });

    test('second marker read failure cannot authenticate an old token',
        () async {
      final storage = _SecondMarkerReadFailureStorage()
        ..data[apiTokenKey] = 'previous-session';
      final configuration = AppConfiguration(storage: storage, hive: mockHive);

      expect(await configuration.authorizationStatus,
          AuthorizationStatus.anonymous);
    });

    test('failed token read cannot turn a same-token save into logout',
        () async {
      final storage = _FailTokenReadStorage()
        ..data[apiTokenKey] = 'same-account'
        ..data[offlineHashKey] = 'offline-evidence';
      final configuration = AppConfiguration(storage: storage, hive: mockHive);

      await expectLater(
          configuration.saveApiToken(token: 'same-account'), throwsStateError);
      expect(storage.data[apiTokenKey], 'same-account');
      expect(storage.data[offlineHashKey], 'offline-evidence');
    });

    test('a token read cannot survive a complete logout between awaits',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final storage = _BlockingTokenStorage()..data[apiTokenKey] = 'old-token';
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );

      final pendingToken = configuration.apiToken;
      await storage.tokenRead.future;
      await configuration.logout();
      storage.resumeTokenRead.complete();

      expect(await pendingToken, isEmpty);
    });

    test('new login retries failed cleanup before publishing another token',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()
        ..data[apiTokenKey] = 'previous-session'
        ..data['br.com.penhas.userProfile'] = '{"email":"previous@test.local"}';
      var attempts = 0;
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {
        if (++attempts == 1) throw StateError('temporarily unavailable');
      });
      final first = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );
      await expectLater(first.logout(), throwsStateError);
      expect(storage.data[apiTokenKey], isNull);
      expect(storage.data[cleanupPendingKey], 'pending');

      final restarted = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );
      await restarted.saveApiToken(token: 'another-account');
      expect(attempts, 2);
      expect(storage.data[cleanupPendingKey], isNull);
      expect(storage.data[apiTokenKey], 'another-account');
      expect(storage.data['br.com.penhas.userProfile'], isNull);
    });

    test('retrying a failed token deletion keeps an earlier cleanup marker',
        () async {
      final storage = _RejectTokenDeleteStorage()
        ..data[apiTokenKey] = 'previous-session'
        ..data[cleanupPendingKey] = 'pending';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final restarted = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );

      await expectLater(restarted.logout(), throwsStateError);
      expect(storage.data[cleanupPendingKey], 'pending');
      expect(
          await restarted.authorizationStatus, AuthorizationStatus.anonymous);
    });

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
        expect(sessionChanges, 2);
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
      expect(changes, 2);
      verify(() => localStorage.delete(apiTokenKey)).called(1);
    });

    test('logout waits for analytics identity to be cleared', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final analytics = MockAnalyticsWrapper();
      final reset = Completer<void>();
      when(() => analytics.clearAccountProperties())
          .thenAnswer((_) => reset.future);
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: localStorage,
        hive: mockHive,
        analytics: analytics,
        flutterBackgroundService: MockBackgroundService(),
      );

      final logout = configuration.logout();
      await untilCalled(() => analytics.clearAccountProperties());
      var settled = false;
      logout.then((_) => settled = true);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      reset.complete();
      await logout;
      verify(() => analytics.clearAccountProperties()).called(1);
    });

    test(
        'token deletion failure preserves local data and reports both transitions',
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
      expect(changes, 2);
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

    test('a queued token transition hides the previous credential', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      when(() => localStorage.get(apiTokenKey))
          .thenAnswer((_) async => 'previous-account');
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => localStorage.put(apiTokenKey, '')).thenAnswer((_) async {});
      final configuration = appConfiguration as AppConfiguration;
      final entered = Completer<void>();
      final release = Completer<void>();
      final writing =
          configuration.runIfSessionCurrent(configuration.sessionRevision, () {
        entered.complete();
        return release.future;
      });
      await entered.future;

      final switching = configuration.saveApiToken(token: '');
      expect(configuration.sessionTransitionPending, isTrue);
      expect(await configuration.readApiTokenStrict(), isEmpty);
      release.complete();
      await writing;
      await switching;
      expect(configuration.sessionTransitionPending, isFalse);
    });

    test('observers see the start and end of a queued logout', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final configuration = AppConfiguration(
        storage: localStorage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      final writing =
          configuration.runIfSessionCurrent(configuration.sessionRevision, () {
        entered.complete();
        return release.future;
      });
      await entered.future;
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final states = <bool>[];
      configuration.addListener(
          () => states.add(configuration.sessionTransitionPending));

      final logout = configuration.logout();
      expect(states, [true]);
      release.complete();
      await writing;
      await logout;
      expect(states.last, isFalse);
    });

    test('logout does not wait for audio identity HTTP after login publishes',
        () async {
      final identityRequested = Completer<void>();
      final identityResponse = Completer<http.Response>();
      final storage = _MemoryStorage();
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final configuration = AppConfiguration(
          storage: storage,
          hive: mockHive,
          flutterBackgroundService: MockBackgroundService(),
          nativeAudioClient: MockClient((_) {
            identityRequested.complete();
            return identityResponse.future;
          }));

      final login = configuration.saveApiToken(token: 'new-session');
      final loginFailure = expectLater(login, throwsStateError);
      await identityRequested.future.timeout(const Duration(seconds: 1));
      final logout = configuration.logout();
      try {
        await logout.timeout(const Duration(milliseconds: 200));
        expect(storage.data[apiTokenKey], isNull);
        await loginFailure.timeout(const Duration(milliseconds: 200));
        expect(identityResponse.isCompleted, isFalse);
      } finally {
        identityResponse.complete(http.Response('unavailable', 503));
        await loginFailure;
        await logout;
      }
    });

    test('an older login cannot succeed after another token is published',
        () async {
      final firstRequested = Completer<void>();
      final firstIdentity = Completer<http.Response>();
      final storage = _MemoryStorage();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        nativeAudioClient: MockClient((request) {
          if (request.headers['x-api-key'] == 'first') {
            firstRequested.complete();
            return firstIdentity.future;
          }
          return Future.value(http.Response('unavailable', 503));
        }),
      );

      final first = configuration.saveApiToken(token: 'first');
      final firstFailure = expectLater(first, throwsStateError);
      await firstRequested.future.timeout(const Duration(seconds: 1));
      await configuration.saveApiToken(token: 'second');
      try {
        await firstFailure.timeout(const Duration(milliseconds: 200));
      } finally {
        firstIdentity.complete(http.Response('unavailable', 503));
        await firstFailure;
      }
      expect(storage.data[apiTokenKey], 'second');
    });

    test('listeners can read the published login credential immediately',
        () async {
      final storage = _MemoryStorage();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );
      final seenToken = Completer<String>();
      configuration.addListener(() async {
        final token = await configuration.apiToken;
        if (token == 'published' && !seenToken.isCompleted) {
          seenToken.complete(token);
        }
      });

      await configuration.saveApiToken(token: 'published');

      expect(await seenToken.future, 'published');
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
      final savingFailure = expectLater(saving, throwsStateError);
      await untilCalled(() => localStorage.get(apiTokenKey));
      final logout = appConfiguration.logout();
      final logoutFailure = expectLater(logout, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      verifyNever(() => localStorage.delete(apiTokenKey));
      read.complete('previous-session');
      await savingFailure;
      await logoutFailure;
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

    test('logout waits for background tasks to quiesce before deleting Hive',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final background = _RunningBackgroundService();
      final acknowledgments = StreamController<Map<String, dynamic>?>();
      addTearDown(acknowledgments.close);
      final stopped = Completer<Map<String, dynamic>>();
      when(() => background.on('stopServiceAck'))
          .thenAnswer((_) => acknowledgments.stream);
      when(() => background.invoke('stopService', any())).thenAnswer((call) {
        stopped.complete(
          call.positionalArguments.length > 1
              ? call.positionalArguments[1] as Map<String, dynamic>? ?? {}
              : {},
        );
      });
      when(() => localStorage.delete(apiTokenKey)).thenAnswer((_) async {});
      when(() => localStorage.delete(offlineHashKey)).thenAnswer((_) async {});
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: localStorage,
        hive: mockHive,
        flutterBackgroundService: background,
      );

      final logout = configuration.logout();
      final stopRequest =
          await stopped.future.timeout(const Duration(seconds: 1));
      try {
        verifyNever(() => mockHive.deleteFromDisk());
      } finally {
        acknowledgments.add({'requestId': stopRequest['requestId']});
        await logout;
      }
      verify(() => mockHive.deleteFromDisk()).called(1);
    });

    test('failed service quiescence keeps account data quarantined', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'old';
      final background = _RunningBackgroundService();
      when(() => background.on('stopServiceAck'))
          .thenAnswer((_) => Stream.error(StateError('service unavailable')));
      when(() => background.invoke('stopService', any())).thenAnswer((_) {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: background,
      );

      await expectLater(configuration.logout(), throwsStateError);
      expect(storage.data[cleanupPendingKey], 'pending');
      expect(await configuration.apiToken, isEmpty);
      verifyNever(() => mockHive.deleteFromDisk());
    });

    test('failed native suspension does not reopen the old credential',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('penhas/evidence'),
              (call) async {
        if (call.method == 'suspend') {
          throw PlatformException(code: 'microphone-still-active');
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'old';
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
      );

      await expectLater(
          configuration.logout(), throwsA(isA<PlatformException>()));
      expect(storage.data[cleanupPendingKey], 'pending');
      expect(await configuration.apiToken, isEmpty);
    });

    test('a new login resumes scheduling only after publishing its token',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'old';
      final tasks = MockBackgroundTaskManager();
      when(() => tasks.quiesce()).thenAnswer((_) async {});
      when(() => tasks.resume()).thenAnswer((_) {
        expect(storage.data[apiTokenKey], 'current');
        expect(storage.data[cleanupPendingKey], isNull);
      });
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        backgroundTaskManager: tasks,
        flutterBackgroundService: MockBackgroundService(),
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );

      await configuration.logout();
      verify(() => tasks.quiesce()).called(1);
      await configuration.saveApiToken(token: 'current');
      verify(() => tasks.resume()).called(1);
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

    test('two logouts await final cleanup after invalidating an active token',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _BlockedMarkerDeletionStorage()
        ..data[apiTokenKey] = 'previous-session';
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
          storage: storage,
          hive: mockHive,
          flutterBackgroundService: MockBackgroundService());
      var notifications = 0;
      configuration.addListener(() => notifications++);

      final first = configuration.logout();
      final second = configuration.logout();
      await storage.deletionStarted.future.timeout(const Duration(seconds: 1));
      var waiterSettled = false;
      final waiter = configuration.waitForSessionTransition()
        ..then((_) => waiterSettled = true);
      var firstSettled = false;
      var secondSettled = false;
      first.then((_) => firstSettled = true);
      second.then((_) => secondSettled = true);
      await Future<void>.delayed(Duration.zero);
      expect(await configuration.apiToken, isEmpty);
      expect(notifications, 1);
      expect(firstSettled, isFalse);
      expect(secondSettled, isFalse);
      expect(waiterSettled, isFalse);

      storage.allowDeletion.complete();
      await Future.wait([first, second, waiter]);
      expect(waiterSettled, isTrue);
      verify(() => mockHive.deleteFromDisk()).called(1);
      expect(notifications, 2);
      expect(storage.data[cleanupPendingKey], isNull);
    });

    test('a logout queued after login removes the newly saved token', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final hash = Completer<void>();
      final started = Completer<void>();
      var hashDeletes = 0;
      final storage = _PendingHashStorage(hash.future, () {
        hashDeletes++;
        if (!started.isCompleted) started.complete();
      })
        ..data[apiTokenKey] = 'previous-session';
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );

      final first = configuration.logout();
      await started.future.timeout(const Duration(seconds: 1));
      final login = configuration.saveApiToken(token: 'new-session');
      final loginFailed = expectLater(login, throwsStateError);
      final second = configuration.logout();
      hash.complete();
      await Future.wait([first, second]);
      await loginFailed;

      expect(storage.data[apiTokenKey], isNull);
      expect(hashDeletes, greaterThanOrEqualTo(2));
    });

    test('an obsolete queued login never writes its token', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final hash = Completer<void>();
      final started = Completer<void>();
      final storage = _PendingHashStorage(hash.future, () {
        if (!started.isCompleted) started.complete();
      })
        ..data[apiTokenKey] = 'previous-session';
      when(() => mockHive.deleteFromDisk()).thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        flutterBackgroundService: MockBackgroundService(),
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );

      final loggingOut = configuration.logout();
      await started.future.timeout(const Duration(seconds: 1));
      final obsolete = configuration.saveApiToken(token: 'obsolete');
      final obsoleteFailure = expectLater(obsolete, throwsStateError);
      final current = configuration.saveApiToken(token: 'current');
      hash.complete();
      await loggingOut;
      await obsoleteFailure;
      await current;

      expect(storage.tokenWrites, ['current']);
      expect(storage.data[apiTokenKey], 'current');
    });

    test('account switch removes a previous profile saved while queued',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()
        ..data[apiTokenKey] = 'old-token'
        ..data['br.com.penhas.appConfigurationModes'] = 'old-modes'
        ..data['br.com.penhas.appModules'] = 'old-modules';
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      final previousProfile = configuration
          .runIfSessionCurrent(configuration.sessionRevision, () async {
        entered.complete();
        await release.future;
        await storage.put('br.com.penhas.userProfile', 'old-profile');
      });
      await entered.future;
      final switching = configuration.saveApiToken(token: 'new-token');
      release.complete();
      expect(await previousProfile, isFalse);
      await switching;

      expect(storage.data[apiTokenKey], 'new-token');
      expect(storage.data['br.com.penhas.userProfile'], isNull);
      expect(storage.data['br.com.penhas.appConfigurationModes'], isNull);
      expect(storage.data['br.com.penhas.appModules'], isNull);
    });

    test('account switch clears analytics before publishing a new token',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'previous';
      final analytics = MockAnalyticsWrapper();
      final reset = Completer<void>();
      when(() => analytics.clearAccountProperties())
          .thenAnswer((_) => reset.future);
      final configuration = AppConfiguration(
        storage: storage,
        hive: mockHive,
        analytics: analytics,
        nativeAudioClient:
            MockClient((_) async => http.Response('unavailable', 503)),
      );

      final switching = configuration.saveApiToken(token: 'current');
      await untilCalled(() => analytics.clearAccountProperties());
      expect(storage.data[apiTokenKey], 'previous');
      reset.complete();
      await switching;
      expect(storage.data[apiTokenKey], 'current');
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

    test('logout removes closed persistent box without deleting other files',
        () async {
      final root = await Directory.systemTemp.createTemp('penhas-logout-');
      addTearDown(() async {
        await Hive.close();
        Hive.init(null);
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      Hive.init(root.path);
      final box = await Hive.openBox('escape_manual_tasks');
      await box.put('previous-owner', 'private task');
      await box.close();
      final boxFile = File('${root.path}/escape_manual_tasks.hive');
      final unrelated = File('${root.path}/recording.txt')
        ..writeAsStringSync('keep');
      expect(boxFile.existsSync(), isTrue);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('penhas/evidence'), (_) async => null);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                const MethodChannel('penhas/evidence'), null);
      });
      final storage = _MemoryStorage()..data[apiTokenKey] = 'previous-session';
      final configuration = AppConfiguration(
        storage: storage,
        hive: Hive,
        flutterBackgroundService: MockBackgroundService(),
      );

      await configuration.logout();

      expect(boxFile.existsSync(), isFalse);
      expect(unrelated.readAsStringSync(), 'keep');
    });
  });
}

class LocalStorageMock extends Mock implements ILocalStorage {}

class _RejectTokenDeleteStorage extends _MemoryStorage {
  @override
  Future<void> delete(String key) async {
    if (key == 'br.com.penhas.tokenServer') {
      throw StateError('token removal denied');
    }
    await super.delete(key);
  }
}

class _BlockedMarkerDeletionStorage extends _MemoryStorage {
  final deletionStarted = Completer<void>();
  final allowDeletion = Completer<void>();

  @override
  Future<void> delete(String key) async {
    if (key == 'br.com.penhas.logoutCleanupPending' &&
        !deletionStarted.isCompleted) {
      deletionStarted.complete();
      await allowDeletion.future;
    }
    await super.delete(key);
  }
}

class _DeleteMarkerThenFailStorage extends _MemoryStorage {
  bool failFirstDelete = true;
  bool failRestoration = false;

  @override
  Future<void> put(String key, String? value) async {
    if (key == 'br.com.penhas.logoutCleanupPending' &&
        !failFirstDelete &&
        failRestoration) {
      throw StateError('marker restoration failed');
    }
    await super.put(key, value);
  }

  @override
  Future<void> delete(String key) async {
    await super.delete(key);
    if (key == 'br.com.penhas.logoutCleanupPending' && failFirstDelete) {
      failFirstDelete = false;
      throw StateError('preferences deletion failed after secure deletion');
    }
  }
}

class _FailMarkerReadStorage extends _MemoryStorage {
  @override
  Future<String?> get(String key) {
    if (key == 'br.com.penhas.logoutCleanupPending') {
      throw StateError('secure storage unavailable');
    }
    return super.get(key);
  }
}

class _FailTokenReadStorage extends _MemoryStorage {
  @override
  Future<String?> get(String key) {
    if (key == 'br.com.penhas.tokenServer') {
      throw StateError('token read temporarily unavailable');
    }
    return super.get(key);
  }
}

class _BlockingTokenStorage extends _MemoryStorage {
  final tokenRead = Completer<void>();
  final resumeTokenRead = Completer<void>();

  @override
  Future<String?> get(String key) async {
    if (key == 'br.com.penhas.tokenServer' && !tokenRead.isCompleted) {
      final old = data[key];
      tokenRead.complete();
      await resumeTokenRead.future;
      return old;
    }
    return super.get(key);
  }
}

class _SecondMarkerReadFailureStorage extends _MemoryStorage {
  var markerReads = 0;

  @override
  Future<String?> get(String key) {
    if (key == 'br.com.penhas.logoutCleanupPending' && ++markerReads == 2) {
      throw StateError('secure storage became unavailable');
    }
    return super.get(key);
  }
}

class _PendingHashStorage extends _MemoryStorage {
  _PendingHashStorage(this.firstDelete, this.onHashDelete);

  final Future<void> firstDelete;
  final void Function() onHashDelete;
  int deletes = 0;
  final tokenWrites = <String?>[];

  @override
  Future<void> put(String key, String? value) async {
    if (key == 'br.com.penhas.tokenServer') tokenWrites.add(value);
    await super.put(key, value);
  }

  @override
  Future<void> delete(String key) async {
    if (key == 'br.com.penhas.offlineHash') {
      onHashDelete();
      if (++deletes == 1) await firstDelete;
    }
    await super.delete(key);
  }
}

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

class MockAnalyticsWrapper extends Mock implements AnalyticsWrapper {}

class MockBackgroundTaskManager extends Mock
    implements IBackgroundTaskManager {}

class MockBackgroundService extends Mock implements FlutterBackgroundService {
  @override
  Future<bool> isRunning() async => false;
}

class _RunningBackgroundService extends MockBackgroundService {
  @override
  Future<bool> isRunning() async => true;
}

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
