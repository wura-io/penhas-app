import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/managers/native_audio_record_services.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';

class Configuration implements IApiServerConfigure {
  String token = 'first';
  @override
  Uri get baseUri => Uri.parse('https://api.test');
  @override
  Future<String?> get apiToken async => token;
  @override
  Future<String> get userAgent async => 'test';
}

class RevisionConfiguration extends Configuration implements ISessionRevision {
  @override
  int sessionRevision = 0;

  @override
  bool sessionTransitionPending = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native owner survives token refresh and changes only with account',
      () async {
    final config = Configuration();
    final calls = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('penhas/evidence'),
            (call) async {
      if (call.method == 'configuredOwner') return null;
      calls.add(call.arguments as Map);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), null));
    final client = MockClient((request) async {
      final subject = request.headers['x-api-key'] == 'other' ? '2' : '1';
      const issuer = 'https://identity.test/legacy';
      return http.Response(
          jsonEncode({
            'issuer': issuer,
            'subject': subject,
            'authentication': 'legacy_session',
            'owner':
                sha256.convert(utf8.encode('$issuer\n$subject')).toString(),
          }),
          200);
    });
    await configureNativeAudio(config, client: client);
    config.token = 'refreshed';
    await configureNativeAudio(config, client: client);
    config.token = 'other';
    await configureNativeAudio(config, client: client);
    expect(calls[0]['owner'], calls[1]['owner']);
    expect(calls[0]['owner'], isNot(calls[2]['owner']));
    expect(calls[1]['token'], 'refreshed');
  });

  test('identity rejection never configures native credentials', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), (_) async => null);
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), null));
    final config = Configuration();
    final client = MockClient((_) async => http.Response('{}', 403));
    await expectLater(
        configureNativeAudio(config, client: client), throwsStateError);
  });

  test('a stale identity response cannot configure native credentials',
      () async {
    var current = true;
    var configurations = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('penhas/evidence'),
            (call) async {
      if (call.method == 'configuredOwner') return null;
      if (call.method == 'configure') configurations++;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), null));
    final client = MockClient((_) async {
      const issuer = 'https://identity.test/legacy';
      const subject = '1';
      current = false;
      return http.Response(
          jsonEncode({
            'issuer': issuer,
            'subject': subject,
            'owner':
                sha256.convert(utf8.encode('$issuer\n$subject')).toString(),
          }),
          200);
    });

    await configureNativeAudio(Configuration(),
        client: client, isSessionCurrent: () => current);

    expect(configurations, 0);
  });

  test('native identity cannot configure after an unpinned session transition',
      () async {
    final config = RevisionConfiguration();
    var configurations = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('penhas/evidence'),
            (call) async {
      if (call.method == 'configuredOwner') return null;
      if (call.method == 'configure') configurations++;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('penhas/evidence'), null));
    final client = MockClient((_) async {
      config.sessionRevision++;
      const issuer = 'https://identity.test/legacy';
      const subject = '1';
      return http.Response(
          jsonEncode({
            'issuer': issuer,
            'subject': subject,
            'owner':
                sha256.convert(utf8.encode('$issuer\n$subject')).toString(),
          }),
          200);
    });

    await configureNativeAudio(config, client: client);

    expect(configurations, 0);
  });
}
