import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/error/api_provider_error_mapper.dart';
import 'package:penhas/app/core/error/exceptions.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/network/api_client.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/core/network/interfaces/api_content_type.dart';

class MockFile extends Mock implements File {}

class MockClient extends Mock implements http.Client {}

class FakeRequest extends Fake implements http.BaseRequest {}

class MockApiServerConfigure extends Mock implements IApiServerConfigure {}

class _ChangingResponse extends http.Response {
  _ChangingResponse(this.onBytesRead) : super('previous account audio', 200);

  final void Function() onBytesRead;

  @override
  Uint8List get bodyBytes {
    onBytesRead();
    return super.bodyBytes;
  }
}

class _RevisionConfiguration implements IApiServerConfigure, ISessionRevision {
  final agentStarted = Completer<void>();
  final agentReleased = Completer<String>();
  @override
  int sessionRevision = 0;
  bool sessionTransitionPending = false;
  @override
  Uri get baseUri => Uri.parse('https://api.example.com');
  @override
  Future<String?> get apiToken async =>
      sessionTransitionPending ? '' : 'previous-account';
  @override
  Future<String> get userAgent {
    agentStarted.complete();
    return agentReleased.future;
  }
}

class _NotifyingRevisionConfiguration extends ChangeNotifier
    implements IApiServerConfigure, ISessionRevision {
  @override
  int sessionRevision = 0;
  @override
  bool get sessionTransitionPending => false;
  @override
  Uri get baseUri => Uri.parse('https://api.example.com');
  @override
  Future<String?> get apiToken async => 'account';
  @override
  Future<String> get userAgent async => 'test';

  void changeSession() {
    sessionRevision++;
    notifyListeners();
  }
}

void main() {
  late MockFile mockFile;
  late http.Client apiClient;
  late IApiServerConfigure serverConfiguration;
  final baseUri = Uri.parse('https://api.example.com/api');

  setUpAll(() {
    registerFallbackValue(Uri());
    registerFallbackValue(FakeRequest());
  });

  setUp(() {
    mockFile = MockFile();
    apiClient = MockClient();
    serverConfiguration = MockApiServerConfigure();

    when(() => serverConfiguration.baseUri).thenReturn(baseUri);
    when(() => serverConfiguration.apiToken)
        .thenAnswer((_) async => 'my_strong_token');
    when(() => serverConfiguration.userAgent)
        .thenAnswer((_) async => 'Custom/User/Agent');
  });

  group(ApiProvider, () {
    test('local supersession differs from an HTTP unauthorized response',
        () async {
      expect(ApiProviderErrorMapper.map(ApiProviderSessionChangedError()),
          SessionTransitionFailure());
      expect(ApiProviderErrorMapper.map(ApiProviderSessionError()),
          ServerSideSessionFailed());

      when(() => apiClient.send(any())).thenAnswer((_) async =>
          http.StreamedResponse(http.ByteStream.fromBytes(const []), 401));
      final sut = ApiProvider(
          serverConfiguration: serverConfiguration, apiClient: apiClient);
      await expectLater(
          sut.get(path: '/me/chats-messages'),
          throwsA(allOf(isA<ApiProviderSessionError>(),
              isNot(isA<ApiProviderSessionChangedError>()))));
    });

    test('an unpinned request cannot send after logout during header setup',
        () async {
      final configuration = _RevisionConfiguration();
      final sut = ApiProvider(
        serverConfiguration: configuration,
        apiClient: apiClient,
      );

      final pending = sut.post(path: '/me/tweets');
      await configuration.agentStarted.future;
      configuration.sessionRevision++;
      configuration.agentReleased.complete('test');

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => apiClient.send(any()));
    });

    test('failed user agent after a session switch cannot expose cached data',
        () async {
      final configuration = _RevisionConfiguration();
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending = sut.get(path: '/me/tarefas');
      await configuration.agentStarted.future;
      configuration.sessionRevision++;
      configuration.agentReleased
          .completeError(StateError('device unavailable'));

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => apiClient.send(any()));
    });

    test('direct request revalidates a failed header after session change',
        () async {
      final configuration = _RevisionConfiguration();
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending = sut.request(method: 'POST', path: '/me/tarefas/batch');
      await configuration.agentStarted.future;
      configuration.sessionRevision++;
      configuration.agentReleased
          .completeError(StateError('agent unavailable'));

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => apiClient.send(any()));
    });

    test('direct upload and download revalidate failed transport', () async {
      final configuration = _RevisionConfiguration();
      configuration.agentReleased.complete('test');
      when(() => apiClient.send(any())).thenAnswer((_) async {
        configuration.sessionRevision++;
        throw const SocketException('upload failed');
      });
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      await expectLater(
          sut.upload(
              path: '/me/audios',
              file: http.MultipartFile.fromBytes('file', const [])),
          throwsA(isA<ApiProviderSessionChangedError>()));
      final downloadConfiguration = _RevisionConfiguration();
      downloadConfiguration.agentReleased.complete('test');
      when(() => apiClient.get(any(), headers: any(named: 'headers')))
          .thenAnswer((_) async {
        downloadConfiguration.sessionRevision++;
        throw const SocketException('download failed');
      });
      final download = ApiProvider(
          serverConfiguration: downloadConfiguration, apiClient: apiClient);
      await expectLater(
          download.download(path: '/me/audios/old', file: mockFile),
          throwsA(isA<ApiProviderSessionChangedError>()));
    });

    test('a request started during a transition cannot send an empty token',
        () async {
      final configuration = _RevisionConfiguration()
        ..sessionTransitionPending = true;
      when(() => apiClient.send(any())).thenAnswer((_) async =>
          http.StreamedResponse(http.ByteStream.fromBytes(const []), 200));
      final sut = ApiProvider(
        serverConfiguration: configuration,
        apiClient: apiClient,
      );

      final pending = expectLater(sut.post(path: '/me/tweets'),
          throwsA(isA<ApiProviderSessionChangedError>()));
      await Future<void>.delayed(Duration.zero);
      configuration.sessionTransitionPending = false;
      configuration.agentReleased.complete('test');

      await pending;
      verifyNever(() => apiClient.send(any()));
    });

    test('download cannot write old account bytes after a session change',
        () async {
      final configuration = _RevisionConfiguration();
      final response = Completer<http.Response>();
      when(() => apiClient.get(any(), headers: any(named: 'headers')))
          .thenAnswer((_) => response.future);
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending =
          sut.download(path: '/me/audios/recording', file: mockFile);
      await configuration.agentStarted.future;
      configuration.agentReleased.complete('test');
      await untilCalled(
          () => apiClient.get(any(), headers: any(named: 'headers')));
      configuration.sessionRevision++;
      response.complete(http.Response('previous account audio', 200));

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => mockFile.writeAsBytesSync(any()));
    });

    test('download checks the session after extracting bytes before writing',
        () async {
      final configuration = _RevisionConfiguration();
      configuration.agentReleased.complete('test');
      when(() => apiClient.get(any(), headers: any(named: 'headers')))
          .thenAnswer((_) async =>
              _ChangingResponse(() => configuration.sessionRevision++));
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      await expectLater(
          sut.download(path: '/me/audios/recording', file: mockFile),
          throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => mockFile.writeAsBytesSync(any()));
    });

    test('stale streamed response is canceled before its body is parsed',
        () async {
      final configuration = _RevisionConfiguration();
      configuration.agentReleased.complete('test');
      var canceled = false;
      final body = StreamController<List<int>>(onCancel: () => canceled = true);
      when(() => apiClient.send(any())).thenAnswer((_) async {
        configuration.sessionRevision++;
        return http.StreamedResponse(body.stream, 200);
      });
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      try {
        await expectLater(sut.get(path: '/me/tweets'),
            throwsA(isA<ApiProviderSessionChangedError>()));
        expect(canceled, isTrue);
      } finally {
        if (!canceled) await body.stream.listen((_) {}).cancel();
        await body.close();
      }
    });

    test('partially streamed response is canceled as soon as session changes',
        () async {
      final configuration = _NotifyingRevisionConfiguration();
      var canceled = false;
      final reading = Completer<void>();
      final body = StreamController<List<int>>(
        onListen: reading.complete,
        onCancel: () => canceled = true,
      );
      when(() => apiClient.send(any()))
          .thenAnswer((_) async => http.StreamedResponse(body.stream, 200));
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending = sut.get(path: '/me/tarefas');
      try {
        await reading.future.timeout(const Duration(seconds: 1));
        body.add(utf8.encode('old account'));
        await Future<void>.delayed(Duration.zero);
        configuration.changeSession();

        await expectLater(
                pending, throwsA(isA<ApiProviderSessionChangedError>()))
            .timeout(const Duration(milliseconds: 300));
        expect(canceled, isTrue);
      } finally {
        await body.close();
        configuration.dispose();
      }
    });

    test('a network failure after logout cannot expose an old manual cache',
        () async {
      final configuration = _RevisionConfiguration();
      configuration.agentReleased.complete('test');
      final started = Completer<void>();
      final response = Completer<http.StreamedResponse>();
      when(() => apiClient.send(any())).thenAnswer((_) {
        started.complete();
        return response.future;
      });
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending = sut.get(path: '/me/tarefas');
      await started.future;
      configuration.sessionRevision++;
      response.completeError(const SocketException('network unavailable'));

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
    });

    test('GET cannot deliver an old account body after the session changes',
        () async {
      final configuration = _RevisionConfiguration();
      final response = Completer<http.StreamedResponse>();
      when(() => apiClient.send(any())).thenAnswer((_) => response.future);
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);

      final pending = sut.get(path: '/me/chats-messages');
      await configuration.agentStarted.future;
      configuration.agentReleased.complete('test');
      await untilCalled(() => apiClient.send(any()));
      configuration.sessionRevision++;
      response.complete(http.StreamedResponse(
          http.ByteStream.fromBytes(utf8.encode('old account messages')), 200));

      await expectLater(
          pending, throwsA(isA<ApiProviderSessionChangedError>()));
    });

    test('an in-flight account transition never sends the preceding token',
        () async {
      final configuration = _RevisionConfiguration()
        ..sessionTransitionPending = true;
      final sut =
          ApiProvider(serverConfiguration: configuration, apiClient: apiClient);
      configuration.agentReleased.complete('test');

      await expectLater(sut.get(path: '/me/chats-messages'),
          throwsA(isA<ApiProviderSessionChangedError>()));
      verifyNever(() => apiClient.send(any()));
    });

    test('a changed credential blocks a pinned write before HTTP send',
        () async {
      when(() => serverConfiguration.apiToken)
          .thenAnswer((_) async => 'new-account');
      final sut = ApiProvider(
        serverConfiguration: serverConfiguration,
        apiClient: apiClient,
      );

      await expectLater(
        sut.post(path: '/timeline/a/report', expectedToken: 'previous-account'),
        throwsA(isA<ApiProviderSessionError>()),
      );
      verifyNever(() => apiClient.send(any()));
    });

    test('lowercase custom api-key cannot replace a pinned token', () async {
      final sut = ApiProvider(
        serverConfiguration: serverConfiguration,
        apiClient: apiClient,
      );

      await expectLater(
        sut.post(
            path: '/timeline/a/report',
            expectedToken: 'my_strong_token',
            headers: {'x-api-key': 'another-account'}),
        throwsA(isA<ApiProviderSessionError>()),
      );
      verifyNever(() => apiClient.send(any()));
    });

    test('must configure uri and header correct', () async {
      // arrange
      const String path = 'some_path';
      final headers = <String, String>{'key1': 'value1'};
      final parameters = <String, String>{'param1': 'value1'};
      final expected = '{"key": "value"}';

      when(() => apiClient.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          http.ByteStream.fromBytes(utf8.encode(expected)),
          HttpStatus.ok,
        ),
      );

      final sut = ApiProvider(
        serverConfiguration: serverConfiguration,
        apiClient: apiClient,
      );
      // act
      await sut.get(path: path, headers: headers, parameters: parameters);
      final captured = verify(() => apiClient.send(captureAny())).captured;
      // assert
      expect(
        captured.first.url,
        Uri.https('api.example.com', 'some_path', {'param1': 'value1'}),
        reason: 'Concatenate path successfully',
      );
      // Verify request header builder
      final capturedHeader = captured.first.headers;

      expect(captured.first.method, 'GET');
      expect(
        capturedHeader,
        containsPair(
            'Content-Type', 'application/x-www-form-urlencoded; charset=utf-8'),
      );
      expect(
        capturedHeader,
        containsPair('X-Api-Key', 'my_strong_token'),
        reason: 'Session session token',
      );
      expect(
        capturedHeader,
        containsPair('User-Agent', 'Custom/User/Agent'),
        reason: 'Custom user agent',
      );
      expect(
        capturedHeader,
        containsPair(
            'Content-Type', 'application/x-www-form-urlencoded; charset=utf-8'),
      );
      expect(
        capturedHeader,
        containsPair('key1', 'value1'),
        reason: 'Custom property',
      );
    });
    test(
      'default content type is formUrlEncoded',
      () async {
        // arrange
        const String path = 'some_path';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode('{"key": "value"}')),
            HttpStatus.ok,
          ),
        );
        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // act
        await sut.get(path: path);
        // assert
        final captured = verify(() => apiClient.send(captureAny())).captured;
        expect(captured.first.headers['Content-Type'],
            'application/x-www-form-urlencoded; charset=utf-8');
      },
    );

    test(
      'content type is json',
      () async {
        // arrange
        const String path = 'some_path';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode('{"key": "value"}')),
            HttpStatus.ok,
          ),
        );
        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // act
        await sut.get(path: path, contentType: ApiContentType.json);
        // assert
        final captured = verify(() => apiClient.send(captureAny())).captured;
        expect(captured.first.headers['Content-Type'],
            'application/json; charset=utf-8');
      },
    );

    test('map correct exception from http code', () async {
      final errors = {
        401: throwsA(isA<ApiProviderSessionError>()),
        404: throwsA(isA<ApiProviderException>()),
        501: throwsA(isA<NetworkServerException>()),
      };
      errors.forEach((httpCode, expected) {
        // arrange
        const String path = 'some_path';
        final localApiClient = MockClient();
        final response = http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode('{"key": "value"}')),
            httpCode);

        when(() => localApiClient.send(any()))
            .thenAnswer((_) async => response);

        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: localApiClient,
        );
        // act
        expect(
          () async => await sut.get(path: path),
          expected,
        );
      });
    });
    test('propagates crash from http.Client', () async {
      // arrange
      const String path = 'some_path';
      final localApiClient = MockClient();
      when(() => localApiClient.get(
            any(),
            headers: any(named: 'headers'),
          )).thenThrow(Exception());

      final sut = ApiProvider(
        serverConfiguration: serverConfiguration,
        apiClient: localApiClient,
      );
      // act
      expect(
        () async => await sut.get(path: path),
        throwsA(isA<Exception>()),
      );
    });

    test(
      'should throw ApiProviderException when bad request',
      () async {
        // arrange
        const String path = 'some_path';
        when(
          () => apiClient.send(any()),
        ).thenAnswer(
          (_) async =>
              http.StreamedResponse(http.ByteStream.fromBytes([]), 400),
        );

        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );

        // act / assert
        expect(
          () async => await sut.request(method: 'GET', path: path),
          throwsA(isA<ApiProviderException>()),
        );
      },
    );

    group('request', () {
      test(
        'should call httpClient.send',
        () async {
          // arrange
          final path = 'some_path';
          final method = 'post';
          final headers = <String, String>{'key1': 'value1'};
          final parameters = <String, String>{'param1': 'value1'};
          final requestBody = '{"key": "value"}';
          final response = http.StreamedResponse(
            Stream.value('{"key": "value"}'.codeUnits),
            200,
          );
          when(() => apiClient.send(any())).thenAnswer((_) async => response);

          final sut = ApiProvider(
            serverConfiguration: serverConfiguration,
            apiClient: apiClient,
          );

          // act
          await sut.request(
            method: method,
            path: path,
            headers: headers,
            parameters: parameters,
            body: requestBody,
          );

          // assert
          final verifier = verify(() => apiClient.send(captureAny()));
          final captured = verifier.captured.first as http.Request;
          verifier.called(1);
          expect(captured.method, method);
          expect(captured.body, requestBody);
        },
      );

      test(
        'return the response body',
        () async {
          // arrange
          final path = 'some_path';
          final method = 'get';
          final expected = '{"key": "value"}';
          final response = http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode(expected)),
            200,
          );
          when(() => apiClient.send(any())).thenAnswer((_) async => response);

          final sut = ApiProvider(
            serverConfiguration: serverConfiguration,
            apiClient: apiClient,
          );

          // act
          final actual = await sut.request(method: method, path: path);

          // assert
          expect(actual.body, expected);
          expect(actual.statusCode, response.statusCode);
        },
      );
    });

    group('get', () {
      test(
        'return the response body',
        () async {
          // arrange
          const String path = 'some_path';
          final headers = <String, String>{'key1': 'value1'};
          final parameters = <String, String>{'param1': 'value1'};
          const expected = '{"key": "value"}';
          when(() => apiClient.send(any())).thenAnswer(
            (_) async => http.StreamedResponse(
              http.ByteStream.fromBytes(utf8.encode(expected)),
              HttpStatus.ok,
            ),
          );

          final sut = ApiProvider(
            serverConfiguration: serverConfiguration,
            apiClient: apiClient,
          );
          // act
          final actual = await sut.get(
            path: path,
            headers: headers,
            parameters: parameters,
          );
          // assert
          expect(actual, expected);
        },
      );
    });

    group('post', () {
      test('return response', () async {
        // arrange
        const String path = 'some_path';
        final headers = <String, String>{'key1': 'value1'};
        final parameters = <String, String>{'param1': 'value1'};
        const expected = '{"key": "value"}';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode(expected)),
            HttpStatus.ok,
          ),
        );
        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // act
        final actual = await sut.post(
          path: path,
          headers: headers,
          parameters: parameters,
        );
        final captured = verify(() => apiClient.send(captureAny())).captured;
        // assert
        expect(actual, expected);
        expect(captured.first.method, 'POST');
      });
    });

    group('put', () {
      test('return response', () async {
        // arrange
        const String path = 'some_path';
        final headers = <String, String>{'key1': 'value1'};
        final parameters = <String, String>{'param1': 'value1'};
        const expected = '{"key": "value"}';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode(expected)),
            HttpStatus.ok,
          ),
        );
        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // act
        final actual = await sut.put(
          path: path,
          headers: headers,
          parameters: parameters,
        );
        // assert
        expect(actual, expected);
        final captured = verify(() => apiClient.send(captureAny())).captured;
        expect(captured.first.method, 'PUT');
      });
    });

    group('delete', () {
      test('return response', () async {
        // arrange
        const String path = 'some_path';
        final parameters = <String, String>{'param1': 'value1'};
        const expected = '{}';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode(expected)),
            HttpStatus.ok,
          ),
        );

        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // act
        final actual = await sut.delete(
          path: path,
          parameters: parameters,
        );
        // assert
        expect(actual, expected);
        final captured = verify(() => apiClient.send(captureAny())).captured;
        expect(captured.first.method, 'DELETE');
      });
    });

    group('download', () {
      const path = 'https://api.example.com/file.png';
      const fileContent = 'Example file content';
      test('downloads a file from a URL', () async {
        // arrange
        when(() => apiClient.get(any(), headers: any(named: 'headers')))
            .thenAnswer((_) async => http.Response(fileContent, 200));

        when(() => mockFile.writeAsBytesSync(any()))
            .thenAnswer((_) async => Future.value());

        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );
        // action
        final result = await sut.download(
          path: path,
          file: mockFile,
        );
        // assert
        expect(result, '{"message": "Ok"}');
        verify(() => mockFile.writeAsBytesSync(utf8.encode(fileContent)))
            .called(1);
      });
    });

    group('upload', () {
      test('should return response content', () async {
        // arrange
        final expected = 'SUCCESS!';
        when(() => apiClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            http.ByteStream.fromBytes(utf8.encode(expected)),
            200,
          ),
        );
        final sut = ApiProvider(
          serverConfiguration: serverConfiguration,
          apiClient: apiClient,
        );

        // act
        final actual = await sut.upload(
          path: '/path',
          file: http.MultipartFile.fromString('file', 'content'),
        );

        // assert
        expect(actual, expected);
      });
    });
  });
}
