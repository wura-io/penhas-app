import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:penhas/app/core/analytics/analytics_wrapper.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/managers/local_store.dart';
import 'package:penhas/app/core/managers/modules_sevices.dart';
import 'package:penhas/app/core/managers/user_profile_store.dart';
import 'package:penhas/app/core/storage/i_local_storage.dart';
import 'package:penhas/app/features/appstate/data/model/app_state_model.dart';
import 'package:penhas/app/features/appstate/domain/entities/app_state_entity.dart';
import 'package:penhas/app/features/appstate/domain/entities/update_user_profile_entity.dart';
import 'package:penhas/app/features/appstate/domain/entities/user_profile_entity.dart';
import 'package:penhas/app/features/appstate/domain/repositories/i_app_state_repository.dart';
import 'package:penhas/app/features/appstate/domain/usecases/app_state_usecase.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../../../../utils/json_util.dart';

void main() {
  late IAppConfiguration appConfiguration;
  late IAppModulesServices appModulesServices;
  late IAppStateRepository appStateRepository;
  late LocalStore<UserProfileEntity> profileStore;
  late AnalyticsWrapper analytics;

  late AppStateUseCase sut;

  setUp(() {
    appStateRepository = _MockAppStateRepository();
    appConfiguration = _MockAppConfiguration();
    profileStore = _MockUserProfileStore();
    appModulesServices = _MockAppModulesServices();
    analytics = _MockAnalyticsWrapper();

    sut = AppStateUseCase(
      userProfileStore: profileStore,
      appConfiguration: appConfiguration,
      appStateRepository: appStateRepository,
      appModulesServices: appModulesServices,
      analytics: analytics,
    );
  });

  group(AppStateUseCase, () {
    test('check waits for analytics properties before releasing persistence',
        () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      final analyticsDone = Completer<void>();
      when(() => appStateRepository.check())
          .thenAnswer((_) async => right(model));
      when(() => profileStore.save(model.userProfile!))
          .thenAnswer((_) async {});
      when(() => appConfiguration.saveAppModes(model.appMode))
          .thenAnswer((_) async {});
      when(() => appModulesServices.save(model.modules))
          .thenAnswer((_) async {});
      when(() => analytics.setProperties(model.analyticsProps))
          .thenAnswer((_) => analyticsDone.future);

      final checking = sut.check();
      await untilCalled(() => analytics.setProperties(model.analyticsProps));
      var finished = false;
      checking.then((_) => finished = true);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      analyticsDone.complete();
      await checking;
    });

    test('logout waits for an in-flight profile save and removes its data',
        () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      when(() => appStateRepository.check())
          .thenAnswer((_) async => right(model));
      final storage = _MemoryStorage()
        ..data['br.com.penhas.appConfigurationModes'] =
            '{"hasActivedGuardian":true}'
        ..data['br.com.penhas.appModules'] = '[{"code":"guardian"}]';
      final hive = _MockHive();
      when(() => hive.deleteFromDisk()).thenAnswer((_) async {});
      when(() => hive.deleteBoxFromDisk('escape_manual_tasks'))
          .thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: hive,
        flutterBackgroundService: _MockBackgroundService(),
      );
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths();
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('penhas/evidence');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final profile = _BlockingProfileStore(storage: storage);
      final useCase = AppStateUseCase(
        appStateRepository: appStateRepository,
        userProfileStore: profile,
        appConfiguration: configuration,
        appModulesServices: appModulesServices,
        analytics: analytics,
      );
      when(() => appModulesServices.save(model.modules))
          .thenAnswer((_) async {});

      final pending = useCase.check();
      await profile.started.future;
      final logout = configuration.logout();
      profile.release.complete();

      expect((await pending).isLeft(), isTrue);
      await logout;
      expect(storage.data['br.com.penhas.userProfile'], isNull);
      expect(storage.data['br.com.penhas.appConfigurationModes'], isNull);
      expect(storage.data['br.com.penhas.appModules'], isNull);
    });

    test('a late state response cannot restore a profile after logout',
        () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      final response = Completer<Either<Failure, AppStateEntity>>();
      when(() => appStateRepository.check()).thenAnswer((_) => response.future);
      final storage = _MemoryStorage();
      final hive = _MockHive();
      when(() => hive.deleteFromDisk()).thenAnswer((_) async {});
      when(() => hive.deleteBoxFromDisk('escape_manual_tasks'))
          .thenAnswer((_) async {});
      final configuration = AppConfiguration(
        storage: storage,
        hive: hive,
        flutterBackgroundService: _MockBackgroundService(),
      );
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths();
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('penhas/evidence');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final useCase = AppStateUseCase(
        appStateRepository: appStateRepository,
        userProfileStore: UserProfileStore(storage: storage),
        appConfiguration: configuration,
        appModulesServices: appModulesServices,
        analytics: analytics,
      );
      when(() => appModulesServices.save(model.modules))
          .thenAnswer((_) async {});

      final pending = useCase.check();
      await untilCalled(() => appStateRepository.check());
      await configuration.logout();
      response.complete(right(model));

      expect((await pending).fold((failure) => failure, (_) => null),
          isA<SessionTransitionFailure>());
      expect(storage.data['br.com.penhas.userProfile'], isNull);
      expect(storage.data['br.com.penhas.appConfigurationModes'], isNull);
      verifyNever(() => appModulesServices.save(model.modules));
      verifyNever(() => analytics.setProperties(model.analyticsProps));
    });

    test('an obsolete server failure is a canceled state check', () async {
      final response = Completer<Either<Failure, AppStateEntity>>();
      when(() => appStateRepository.check()).thenAnswer((_) => response.future);
      final configuration = AppConfiguration(storage: _MemoryStorage());
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('penhas/evidence');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final useCase = AppStateUseCase(
        appStateRepository: appStateRepository,
        userProfileStore: profileStore,
        appConfiguration: configuration,
        appModulesServices: appModulesServices,
        analytics: analytics,
      );

      final pending = useCase.check();
      await untilCalled(() => appStateRepository.check());
      await configuration.saveApiToken(token: '');
      response.complete(left(ServerFailure()));

      expect((await pending).fold((failure) => failure, (_) => null),
          isA<SessionTransitionFailure>());
    });

    test('a late update never persists modes modules or analytics', () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      final response = Completer<Either<Failure, AppStateEntity>>();
      final update = UpdateUserProfileEntity();
      when(() => appStateRepository.update(update))
          .thenAnswer((_) => response.future);
      final storage = _MemoryStorage();
      final configuration = AppConfiguration(storage: storage);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('penhas/evidence');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final useCase = AppStateUseCase(
        appStateRepository: appStateRepository,
        userProfileStore: UserProfileStore(storage: storage),
        appConfiguration: configuration,
        appModulesServices: appModulesServices,
        analytics: analytics,
      );

      final pending = useCase.update(update);
      await untilCalled(() => appStateRepository.update(update));
      await configuration.saveApiToken(token: '');
      response.complete(right(model));

      expect((await pending).fold((failure) => failure, (_) => null),
          isA<SessionTransitionFailure>());
      expect(storage.data['br.com.penhas.userProfile'], isNull);
      expect(storage.data['br.com.penhas.appConfigurationModes'], isNull);
      verifyNever(() => appModulesServices.save(model.modules));
      verifyNever(() => analytics.setProperties(model.analyticsProps));
    });

    test('unreadable marker after a successful response cannot persist data',
        () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      final response = Completer<Either<Failure, AppStateEntity>>();
      when(() => appStateRepository.check()).thenAnswer((_) => response.future);
      final storage = _UnreadableMarkerStorage();
      final configuration = AppConfiguration(storage: storage);
      final useCase = AppStateUseCase(
        appStateRepository: appStateRepository,
        userProfileStore: UserProfileStore(storage: storage),
        appConfiguration: configuration,
        appModulesServices: appModulesServices,
        analytics: analytics,
      );

      final pending = useCase.check();
      await untilCalled(() => appStateRepository.check());
      storage.failNextMarkerRead = true;
      response.complete(right(model));

      expect((await pending).isLeft(), isTrue);
      expect(storage.data['br.com.penhas.userProfile'], isNull);
      verifyNever(() => appModulesServices.save(model.modules));
    });

    test('a check started during logout cannot persist after logout finishes',
        () async {
      final model = AppStateModel.fromJson(
          await JsonUtil.getJson(from: 'profile/about_with_quiz_session.json'));
      final secondResponse = Completer<Either<Failure, AppStateEntity>>();
      var checks = 0;
      when(() => appStateRepository.check()).thenAnswer((_) =>
          ++checks == 1 ? Future.value(right(model)) : secondResponse.future);
      final storage = _MemoryStorage();
      final hive = _MockHive();
      when(() => hive.deleteFromDisk()).thenAnswer((_) async {});
      when(() => hive.deleteBoxFromDisk('escape_manual_tasks'))
          .thenAnswer((_) async {});
      final configuration = AppConfiguration(
          storage: storage,
          hive: hive,
          flutterBackgroundService: _MockBackgroundService());
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths();
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('penhas/evidence');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final profile = _BlockingProfileStore(storage: storage);
      final useCase = AppStateUseCase(
          appStateRepository: appStateRepository,
          userProfileStore: profile,
          appConfiguration: configuration,
          appModulesServices: appModulesServices,
          analytics: analytics);
      when(() => appModulesServices.save(model.modules))
          .thenAnswer((_) async {});

      final first = useCase.check();
      await profile.started.future;
      final logout = configuration.logout();
      final duringLogout = useCase.check();
      profile.release.complete();
      await first;
      await logout;
      secondResponse.complete(right(model));

      expect((await duringLogout).isLeft(), isTrue);
      expect(storage.data['br.com.penhas.userProfile'], isNull);
    });

    group('check()', () {
      test('return valid AppStateEntity for a valid session', () async {
        // arrange
        final jsonData = await JsonUtil.getJson(
            from: 'profile/about_with_quiz_session.json');
        final expectedModel = AppStateModel.fromJson(jsonData);
        final AppStateEntity expectedEntity = expectedModel;

        when(() => profileStore.save(expectedEntity.userProfile!))
            .thenAnswer((_) => Future.value());
        when(() => appConfiguration.saveAppModes(expectedEntity.appMode))
            .thenAnswer((_) => Future.value());
        when(() => appModulesServices.save(expectedEntity.modules))
            .thenAnswer((_) => Future.value());
        when(() => appStateRepository.check()).thenAnswer(
          (_) async => right(expectedModel),
        );

        // act
        final received = await sut.check();
        // assert
        expect(received, right(expectedEntity));
        verify(() => profileStore.save(expectedModel.userProfile!)).called(1);
        verify(() => appModulesServices.save(expectedModel.modules)).called(1);
        verify(() => appConfiguration.saveAppModes(expectedModel.appMode))
            .called(1);
        verify(() => analytics.setProperties(expectedModel.analyticsProps))
            .called(1);
      });
      test('return ServerSideSessionFailed for a invalid session', () async {
        // arrange
        when(() => appStateRepository.check()).thenAnswer(
          (_) async => left(ServerSideSessionFailed()),
        );
        final expected = left(ServerSideSessionFailed());
        // act
        final received = await sut.check();
        // assert
        expect(received, expected);
      });
    });

    group('update', () {
      test('return valid AppStateEntity for a valid session', () async {
        // arrange
        final jsonData = await JsonUtil.getJson(
            from: 'profile/about_with_quiz_session.json');
        final expectedModel = AppStateModel.fromJson(jsonData);
        final AppStateEntity expectedEntity = expectedModel;
        final profile = UpdateUserProfileEntity();

        when(() => profileStore.save(expectedEntity.userProfile!))
            .thenAnswer((_) => Future.value());
        when(() => appConfiguration.saveAppModes(expectedEntity.appMode))
            .thenAnswer((_) => Future.value());
        when(() => appModulesServices.save(expectedEntity.modules))
            .thenAnswer((_) => Future.value());
        when(() => appStateRepository.update(profile)).thenAnswer(
          (_) async => right(expectedModel),
        );

        // act
        final received = await sut.update(profile);
        // assert
        expect(received, right(expectedEntity));
        verify(() => profileStore.save(expectedModel.userProfile!)).called(1);
        verify(() => appModulesServices.save(expectedModel.modules)).called(1);
        verify(() => appConfiguration.saveAppModes(expectedModel.appMode))
            .called(1);
        verify(() => analytics.setProperties(expectedModel.analyticsProps))
            .called(1);
      });
      test('return ServerSideSessionFailed for a invalid session', () async {
        // arrange
        final profile = UpdateUserProfileEntity();
        final expected = left(ServerSideSessionFailed());

        when(() => appStateRepository.update(profile)).thenAnswer(
          (_) async => left(ServerSideSessionFailed()),
        );
        // act
        final received = await sut.update(profile);
        // assert
        expect(received, expected);
      });
    });
  });
}

class _MockAppStateRepository extends Mock implements IAppStateRepository {}

class _MockAppConfiguration extends Mock implements IAppConfiguration {}

class _MockUserProfileStore extends Mock
    implements LocalStore<UserProfileEntity> {}

class _MockAppModulesServices extends Mock implements IAppModulesServices {}

class _MockAnalyticsWrapper extends Mock implements AnalyticsWrapper {}

class _MockHive extends Mock implements HiveInterface {}

class _MockBackgroundService extends Mock implements FlutterBackgroundService {
  @override
  Future<bool> isRunning() async => false;
}

class _TestPaths extends Mock
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  @override
  Future<String?> getTemporaryPath() async => '/tmp';
  @override
  Future<String?> getApplicationSupportPath() async =>
      '/tmp/invalid-app-support-path';
}

class _MemoryStorage implements ILocalStorage {
  final data = <String, String>{};
  @override
  Future<String?> get(String key) async => data[key];
  @override
  Future<bool> hasKey(String key) async => data.containsKey(key);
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

class _UnreadableMarkerStorage extends _MemoryStorage {
  bool failNextMarkerRead = false;

  @override
  Future<String?> get(String key) async {
    if (key == 'br.com.penhas.logoutCleanupPending' && failNextMarkerRead) {
      failNextMarkerRead = false;
      throw StateError('secure storage temporarily unavailable');
    }
    return super.get(key);
  }
}

class _BlockingProfileStore extends UserProfileStore {
  _BlockingProfileStore({required super.storage});

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> save(UserProfileEntity entity) async {
    started.complete();
    await release.future;
    await super.save(entity);
  }
}
