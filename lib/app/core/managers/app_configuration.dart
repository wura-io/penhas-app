import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:penhas_native_audio/penhas_native_audio.dart';
import 'package:http/http.dart' as http;
import 'native_audio_record_services.dart';

import '../../features/appstate/domain/entities/app_state_entity.dart';
import '../../shared/logger/log.dart';
import '../analytics/analytics_wrapper.dart';
import 'background_task_manager.dart';
import '../data/authorization_status.dart';
import '../storage/i_local_storage.dart';
import '../network/api_server_configure.dart';

const String _apiBaseUrl = String.fromEnvironment(
  'PENHAS_BASE_URL',
  defaultValue: 'https://api.penhas.com.br',
);

abstract class IAppConfiguration {
  Future<String> get apiToken;

  Future<String> get offlineHash;

  Future<void> saveApiToken({required String? token});

  Future<void> saveHash({required String? hash});

  Future<void> saveAppModes(AppStateModeEntity appMode);

  Future<void> logout();

  Uri get penhasServer;

  Future<AuthorizationStatus> get authorizationStatus;

  Future<AppStateModeEntity> get appMode;
}

abstract interface class ISessionRevision {
  int get sessionRevision;
  bool get sessionTransitionPending;
}

class AppConfiguration extends ChangeNotifier
    implements IAppConfiguration, ISessionRevision {
  AppConfiguration({
    String apiBaseUrl = _apiBaseUrl,
    required ILocalStorage storage,
    HiveInterface? hive,
    FlutterBackgroundService? flutterBackgroundService,
    http.Client? nativeAudioClient,
    AnalyticsWrapper? analytics,
    IBackgroundTaskManager? backgroundTaskManager,
  })  : penhasServer = Uri.parse(apiBaseUrl),
        _storage = storage,
        _hive = hive ?? Hive,
        _nativeAudioClient = nativeAudioClient,
        _analytics = analytics,
        _backgroundTaskManager = backgroundTaskManager,
        _flutterBackgroundService =
            flutterBackgroundService ?? FlutterBackgroundService();

  final _tokenKey = 'br.com.penhas.tokenServer';
  final _cleanupPendingKey = 'br.com.penhas.logoutCleanupPending';
  final _appModes = 'br.com.penhas.appConfigurationModes';
  final _appModules = 'br.com.penhas.appModules';
  final _offlineHash = 'br.com.penhas.offlineHash';
  final _userProfileKey = 'br.com.penhas.userProfile';

  final ILocalStorage _storage;
  final HiveInterface _hive;
  final FlutterBackgroundService _flutterBackgroundService;
  final http.Client? _nativeAudioClient;
  final AnalyticsWrapper? _analytics;
  final IBackgroundTaskManager? _backgroundTaskManager;
  Future<void>? _logoutInFlight;
  int _backgroundStopRequestId = 0;
  int _tokenRequestVersion = 0;
  int _sessionRevision = 0;
  @override
  int get sessionRevision => _sessionRevision;
  int _pendingSessionTransitions = 0;
  @override
  bool get sessionTransitionPending => _pendingSessionTransitions > 0;
  int? _logoutRequestVersion;
  Future<void> _sessionTail = Future<void>.value();
  Object? _cleanupFailure;
  StackTrace? _cleanupStack;

  Future<void> waitForSessionTransition() => _sessionTail;

  Future<void> _serializeSession(Future<void> Function() action) {
    final operation = _sessionTail.then((_) => action());
    _sessionTail =
        operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  void Function() _beginSessionTransition() {
    ++_pendingSessionTransitions;
    if (_pendingSessionTransitions == 1) notifyListeners();
    var released = false;
    return () {
      if (released) return;
      released = true;
      --_pendingSessionTransitions;
      if (_pendingSessionTransitions == 0) notifyListeners();
    };
  }

  Future<bool> runIfSessionCurrent(
      int revision, Future<void> Function() action) async {
    if (sessionTransitionPending) return false;
    var applied = false;
    await _serializeSession(() async {
      if (revision != _sessionRevision) return;
      String? marker;
      try {
        marker = await _storage.get(_cleanupPendingKey);
      } catch (error, stack) {
        logError(error, stack);
        return;
      }
      if (marker != null || revision != _sessionRevision) return;
      await action();
      applied = revision == _sessionRevision;
    });
    return applied;
  }

  @override
  Future<String> get apiToken async {
    try {
      return await readApiTokenStrict();
    } catch (error, stack) {
      logError(error, stack);
      return '';
    }
  }

  Future<String> readApiTokenStrict() async {
    final revision = _sessionRevision;
    if (_cleanupFailure != null ||
        sessionTransitionPending ||
        await _storage.get(_cleanupPendingKey) != null ||
        sessionTransitionPending) {
      return '';
    }
    final token = await _readTokenStrict();
    if (_cleanupFailure != null ||
        sessionTransitionPending ||
        await _storage.get(_cleanupPendingKey) != null ||
        sessionTransitionPending) {
      return '';
    }
    if (_sessionRevision != revision) return '';
    return token;
  }

  Future<bool> get credentialsBlocked async {
    if (_cleanupFailure != null || sessionTransitionPending) return true;
    try {
      return await _storage.get(_cleanupPendingKey) != null ||
          _cleanupFailure != null ||
          sessionTransitionPending;
    } catch (error, stack) {
      logError(error, stack);
      return true;
    }
  }

  Future<String> _readTokenStrict() async =>
      await _storage.get(_tokenKey) ?? '';

  @override
  Future<String> get offlineHash =>
      _storage.get(_offlineHash).then((data) => data ?? '');

  @override
  Future<AuthorizationStatus> get authorizationStatus async {
    var value = '';
    try {
      if (await _storage.get(_cleanupPendingKey) != null) {
        return AuthorizationStatus.anonymous;
      }
      value = await apiToken;
      if (await _storage.get(_cleanupPendingKey) != null) {
        return AuthorizationStatus.anonymous;
      }
    } catch (e, stack) {
      logError(e, stack);
      return AuthorizationStatus.anonymous;
    }
    return value.isEmpty
        ? AuthorizationStatus.anonymous
        : AuthorizationStatus.authenticated;
  }

  @override
  final Uri penhasServer;

  @override
  Future<void> saveApiToken({required String? token}) {
    ++_sessionRevision;
    final revision = _sessionRevision;
    _tokenRequestVersion++;
    final release = _beginSessionTransition();
    final persisted = _serializeSession(() async {
      try {
        if (revision != _sessionRevision) {
          throw StateError('Sign-in session was superseded');
        }
        await _saveApiToken(token, revision: revision, onPublished: release);
      } finally {
        release();
      }
    });
    if (token == null || token.isEmpty) return persisted;
    return persisted.then((_) async {
      if (revision == _sessionRevision && !sessionTransitionPending) {
        final canceled = Completer<void>();
        void onRevisionChanged() {
          if (revision != _sessionRevision && !canceled.isCompleted) {
            canceled.complete();
          }
        }

        addListener(onRevisionChanged);
        try {
          await Future.any<void>([
            configureNativeAudio(ApiServerConfigure(appConfiguration: this),
                client: _nativeAudioClient,
                isSessionCurrent: () =>
                    revision == _sessionRevision && !sessionTransitionPending),
            canceled.future.then<void>(
                (_) => throw StateError('Sign-in session was superseded')),
          ]);
        } catch (error, stack) {
          if (revision != _sessionRevision) rethrow;
          logError(error, stack);
        } finally {
          removeListener(onRevisionChanged);
        }
      }
      if (revision != _sessionRevision || sessionTransitionPending) {
        throw StateError('Sign-in session was superseded');
      }
    });
  }

  Future<void> _saveApiToken(String? token,
      {required int revision, required void Function() onPublished}) async {
    if (_cleanupFailure != null ||
        await _storage.get(_cleanupPendingKey) != null) {
      await _performLogout();
    }
    if (_cleanupFailure != null) {
      Error.throwWithStackTrace(_cleanupFailure!, _cleanupStack!);
    }
    if (await _storage.get(_cleanupPendingKey) != null) {
      throw StateError('Logout cleanup has not completed');
    }
    if (token != await _readTokenStrict()) {
      await PenhasNativeAudio().suspend();
      await _analytics?.clearAccountProperties();
      await _storage.delete(_offlineHash);
      await _storage.delete(_userProfileKey);
      await _storage.delete(_appModes);
      await _storage.delete(_appModules);
    }
    await _storage.put(_cleanupPendingKey, 'pending');
    await _storage.put(_tokenKey, token);
    try {
      if (revision != _sessionRevision) {
        throw StateError('Sign-in session was superseded');
      }
      await _storage.delete(_cleanupPendingKey);
      if (revision != _sessionRevision) {
        throw StateError('Sign-in session was superseded');
      }
    } catch (error, stack) {
      _cleanupFailure = error;
      _cleanupStack = stack;
      try {
        await _storage.put(_cleanupPendingKey, 'pending');
      } catch (restoreError, restoreStack) {
        logError(restoreError, restoreStack);
        try {
          await _storage.delete(_tokenKey);
        } catch (rollbackError, rollbackStack) {
          logError(rollbackError, rollbackStack);
        }
      }
      Error.throwWithStackTrace(error, stack);
    }
    if (token != null && token.isNotEmpty) _backgroundTaskManager?.resume();
    onPublished();
    return;
  }

  @override
  Future<void> saveHash({required String? hash}) async {
    await _storage.put(_offlineHash, hash);
    return;
  }

  @override
  Future<void> logout() {
    final inFlight = _logoutInFlight;
    if (inFlight != null && _logoutRequestVersion == _tokenRequestVersion) {
      return inFlight;
    }
    ++_sessionRevision;
    final release = _beginSessionTransition();
    final operation = _serializeSession(() async {
      try {
        await _performLogout();
      } finally {
        release();
      }
    });
    _logoutInFlight = operation;
    _logoutRequestVersion = _tokenRequestVersion;
    return operation.whenComplete(() {
      if (identical(_logoutInFlight, operation)) _logoutInFlight = null;
    });
  }

  Future<void> _performLogout() async {
    await PenhasNativeAudio().suspend();
    final cleanupWasPending = await _storage.get(_cleanupPendingKey) != null;
    if (!cleanupWasPending) {
      await _storage.put(_cleanupPendingKey, 'pending');
    }
    try {
      await _storage.delete(_tokenKey);
    } catch (error, stack) {
      if (!cleanupWasPending) {
        try {
          await _storage.delete(_cleanupPendingKey);
        } catch (cleanupError, cleanupStack) {
          logError(cleanupError, cleanupStack);
        }
      }
      Error.throwWithStackTrace(error, stack);
    }
    Object? cleanupError;
    StackTrace? cleanupStack;
    void recordError(Object error, StackTrace stack) {
      if (cleanupError == null) {
        cleanupError = error;
        cleanupStack = stack;
      } else {
        logError(error, stack);
      }
    }

    try {
      await _stopBackgroundTasks();
    } catch (error, stack) {
      _cleanupFailure = error;
      _cleanupStack = stack;
      Error.throwWithStackTrace(error, stack);
    }
    try {
      await Future.wait([
        Future<void>.sync(() => _storage.delete(_offlineHash)),
        Future<void>.sync(() => _storage.delete(_userProfileKey)),
        Future<void>.sync(() => _storage.delete(_appModes)),
        Future<void>.sync(() => _storage.delete(_appModules)),
        if (_analytics != null)
          Future<void>.sync(() => _analytics.clearAccountProperties()),
        Future<void>.sync(() async {
          await _hive.deleteFromDisk();
          // Closed persistent boxes are not included in deleteFromDisk().
          await _hive.deleteBoxFromDisk('escape_manual_tasks');
        }),
      ]);
    } catch (error, stack) {
      recordError(error, stack);
    }
    try {
      await _clearUserData();
    } catch (error, stack) {
      recordError(error, stack);
    }
    if (cleanupError != null) {
      _cleanupFailure = cleanupError;
      _cleanupStack = cleanupStack;
      Error.throwWithStackTrace(cleanupError!, cleanupStack!);
    }
    try {
      await _storage.delete(_cleanupPendingKey);
    } catch (error, stack) {
      _cleanupFailure = error;
      _cleanupStack = stack;
      rethrow;
    }
    _cleanupFailure = null;
    _cleanupStack = null;
  }

  Future<void> _stopBackgroundTasks() async {
    final manager = _backgroundTaskManager;
    if (manager != null) {
      await manager.quiesce().timeout(const Duration(seconds: 10));
    }
    if (!await _flutterBackgroundService.isRunning()) {
      _flutterBackgroundService.invoke('stopService');
      return;
    }
    final requestId = (++_backgroundStopRequestId).toString();
    final stopped = _flutterBackgroundService
        .on('stopServiceAck')
        .firstWhere((event) => event?['requestId'] == requestId)
        .timeout(const Duration(seconds: 10));
    _flutterBackgroundService.invoke('stopService', {'requestId': requestId});
    await stopped;
  }

  @override
  Future<void> saveAppModes(AppStateModeEntity appMode) async {
    final value = jsonEncode(appMode.toJson());
    await _storage.put(_appModes, value);
    return;
  }

  @override
  Future<AppStateModeEntity> get appMode => _storage
      .get(_appModes)
      .then((value) => jsonDecode(value!))
      .then((value) => _buildAppStateMode(value))
      .catchError((error) => const AppStateModeEntity());

  AppStateModeEntity _buildAppStateMode(Map<String, dynamic> data) {
    return AppStateModeEntity(
      hasActivedGuardian: data['hasActivedGuardian'],
    );
  }

  Future<void> _clearUserData() async {
    await Future.wait([
      _clearCacheDir(),
      _clearAppDir(),
    ]);
  }

  Future<void> _clearCacheDir() async {
    final cacheDir = await getTemporaryDirectory();

    if (cacheDir.existsSync() && (Platform.isIOS || Platform.isAndroid)) {
      cacheDir.deleteSync(recursive: true);
    }
  }

  Future<void> _clearAppDir() async {
    final appDir = await getApplicationSupportDirectory();

    if (appDir.existsSync()) {
      appDir.deleteSync(recursive: true);
    }
  }
}
