import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart';

import '../../shared/logger/log.dart';
import '../error/exceptions.dart';
import '../managers/app_configuration.dart' show ISessionRevision;
import 'api_server_configure.dart';
import 'interfaces/api_content_type.dart';
import 'interfaces/api_http_request_method.dart';

export 'package:http/http.dart' show Response;

abstract class IApiProvider {
  Future<Response> request({
    required String method,
    required String path,
    Map<String, String> headers,
    Map<String, String?> parameters,
    String body,
  });

  Future<String> get({
    required String path,
    Map<String, String> headers,
    Map<String, String?> parameters,
    ApiContentType? contentType,
    String? expectedToken,
  });

  Future<String> post({
    required String path,
    Map<String, String> headers,
    Map<String, String?> parameters,
    ApiContentType? contentType,
    String? body,
    String? expectedToken,
  });

  Future<String> put({
    required String path,
    Map<String, String> headers,
    Map<String, String?> parameters,
    ApiContentType? contentType,
    String? body,
  });

  Future<String> delete({
    required String path,
    Map<String, String?> parameters,
    String? expectedToken,
  });

  Future<String> upload({
    required String path,
    required MultipartFile file,
    Map<String, String> headers,
    Map<String, String> fields,
  });

  Future<String> download({
    required String path,
    required File file,
    Map<String, String> headers,
    Map<String, String> fields,
  });
}

class ApiProvider implements IApiProvider {
  ApiProvider({
    required IApiServerConfigure serverConfiguration,
    Client? apiClient,
  })  : _httpClient = apiClient ?? Client(),
        _serverConfiguration = serverConfiguration;

  final Client _httpClient;
  final IApiServerConfigure _serverConfiguration;

  static const _successfulResponse = {200, 204};
  static const _serverExceptions = {500, 501, 505};
  static const _serverTimeout = {502, 503, 504};
  static const _invalidSession = {401, 403};
  static const _badRequest = 400;
  static const _notFound = 404;

  @override
  Future<Response> request({
    required String method,
    required String path,
    Map<String, String> headers = const {},
    Map<String, String?> parameters = const {},
    String body = '',
  }) async {
    final revision = _sessionRevision;
    _checkRevision(revision);
    final Uri uriRequest = _setupHttpRequest(
      path: path,
      queryParameters: parameters,
    );
    final header = await _headerForRevision(revision, headers: headers);
    _checkRevision(revision);

    late final StreamedResponse response;
    try {
      response = await _httpClient.send(
        Request(method, uriRequest)
          ..body = body
          ..headers.addAll(header),
      );
    } catch (_) {
      _checkRevision(revision);
      rethrow;
    }

    return await _parseForRevision(response, revision);
  }

  @override
  Future<String> get({
    required String path,
    Map<String, String> headers = const {},
    Map<String, String?> parameters = const {},
    ApiContentType? contentType,
    String? expectedToken,
  }) async {
    final revision = _sessionRevision;
    final streamedResponse = await _execute(
      method: ApiHttpRequestMethod.get,
      path: path,
      body: '',
      headers: headers,
      parameters: parameters,
      contentType: contentType,
      expectedToken: expectedToken,
    );

    final response = await _parseForRevision(streamedResponse, revision);
    return response.body;
  }

  @override
  Future<String> post({
    required String path,
    Map<String, String> headers = const {},
    Map<String, String?> parameters = const {},
    ApiContentType? contentType,
    String? body,
    String? expectedToken,
  }) async {
    final revision = _sessionRevision;
    final streamedResponse = await _execute(
      method: ApiHttpRequestMethod.post,
      path: path,
      body: body ?? '',
      headers: headers,
      parameters: parameters,
      contentType: contentType,
      expectedToken: expectedToken,
    );

    final response = await _parseForRevision(streamedResponse, revision);
    return response.body;
  }

  @override
  Future<String> put({
    required String path,
    Map<String, String> headers = const {},
    Map<String, String?> parameters = const {},
    ApiContentType? contentType,
    String? body,
  }) async {
    final revision = _sessionRevision;
    final streamedResponse = await _execute(
      method: ApiHttpRequestMethod.put,
      path: path,
      body: body ?? '',
      headers: headers,
      parameters: parameters,
      contentType: contentType,
    );

    final response = await _parseForRevision(streamedResponse, revision);
    return response.body;
  }

  @override
  Future<String> delete({
    required String path,
    Map<String, String?> parameters = const {},
    String? expectedToken,
  }) async {
    final revision = _sessionRevision;
    final streamedResponse = await _execute(
      method: ApiHttpRequestMethod.delete,
      path: path,
      body: '',
      headers: const {},
      parameters: parameters,
      contentType: null,
      expectedToken: expectedToken,
    );

    final response = await _parseForRevision(streamedResponse, revision);
    return response.body;
  }

  @override
  Future<String> upload({
    required String path,
    required MultipartFile file,
    Map<String, String> headers = const {},
    Map<String, String> fields = const {},
  }) async {
    final revision = _sessionRevision;
    _checkRevision(revision);
    final Uri uriRequest = _setupHttpRequest(
      path: path,
      queryParameters: {},
    );
    final header = await _headerForRevision(revision, headers: headers);
    final request = MultipartRequest('POST', uriRequest);
    request
      ..headers.addAll(header)
      ..fields.addAll(fields)
      ..files.add(file);

    _checkRevision(revision);
    late final StreamedResponse response;
    try {
      response = await _httpClient.upload(request);
    } catch (_) {
      _checkRevision(revision);
      rethrow;
    }
    final parsed = await _parseForRevision(response, revision);

    return parsed.body;
  }

  @override
  Future<String> download({
    required String path,
    required File file,
    Map<String, String> headers = const {},
    Map<String, String> fields = const {},
  }) async {
    final revision = _sessionRevision;
    _checkRevision(revision);
    final Uri uriRequest = _setupHttpRequest(
      path: path,
      queryParameters: fields,
    );

    final header = await _headerForRevision(revision, headers: headers);

    _checkRevision(revision);
    late final Response response;
    try {
      response = await _httpClient.get(uriRequest, headers: header);
    } catch (_) {
      _checkRevision(revision);
      rethrow;
    }
    final parsed = await _parseForRevision(response, revision);
    final bytes = parsed.bodyBytes;
    _checkRevision(revision);
    file.writeAsBytesSync(bytes);

    return '{"message": "Ok"}';
  }
}

extension _ApiProvider on ApiProvider {
  Future<Response> _parseForRevision(
      BaseResponse response, int? revision) async {
    try {
      _checkRevision(revision);
    } on ApiProviderSessionChangedError {
      if (response is StreamedResponse) {
        try {
          await response.stream.listen((_) {}, onError: (Object _) {}).cancel();
        } catch (error, stack) {
          logError(error, stack);
        }
      }
      rethrow;
    }
    try {
      final readable = response is StreamedResponse
          ? await _readStreamedForRevision(response, revision)
          : response;
      final parsed = await _parseResponse(readable);
      _checkRevision(revision);
      return parsed;
    } catch (_) {
      _checkRevision(revision);
      rethrow;
    }
  }

  Future<Response> _readStreamedForRevision(
      StreamedResponse response, int? revision) async {
    final bytes = BytesBuilder(copy: false);
    final completed = Completer<Response>();
    late final StreamSubscription<List<int>> subscription;
    void abort(Object error, StackTrace stack) {
      if (completed.isCompleted) return;
      completed.completeError(error, stack);
      unawaited(
          subscription.cancel().catchError((Object error, StackTrace stack) {
        logError(error, stack);
      }));
    }

    void checkSession() {
      try {
        _checkRevision(revision);
      } catch (error, stack) {
        abort(error, stack);
      }
    }

    subscription = response.stream.listen(
      (chunk) {
        checkSession();
        if (!completed.isCompleted) bytes.add(chunk);
      },
      onError: abort,
      onDone: () {
        checkSession();
        if (!completed.isCompleted) {
          completed.complete(Response.bytes(
            bytes.takeBytes(),
            response.statusCode,
            headers: response.headers,
            request: response.request,
            isRedirect: response.isRedirect,
            persistentConnection: response.persistentConnection,
            reasonPhrase: response.reasonPhrase,
          ));
        }
      },
    );
    final configuration = _serverConfiguration;
    if (configuration is Listenable) {
      (configuration as Listenable).addListener(checkSession);
    }
    final timeout = Timer(const Duration(seconds: 30), () {
      checkSession();
      if (!completed.isCompleted) {
        abort(TimeoutException('Response body timed out'), StackTrace.current);
      }
    });
    try {
      checkSession();
      return await completed.future;
    } finally {
      timeout.cancel();
      if (configuration is Listenable) {
        (configuration as Listenable).removeListener(checkSession);
      }
    }
  }

  int? get _sessionRevision {
    final configuration = _serverConfiguration;
    return configuration is ISessionRevision
        ? (configuration as ISessionRevision).sessionRevision
        : null;
  }

  void _checkRevision(int? expected) {
    if (expected != null &&
        (_sessionRevision != expected ||
            (_serverConfiguration is ISessionRevision &&
                (_serverConfiguration as ISessionRevision)
                    .sessionTransitionPending))) {
      throw ApiProviderSessionChangedError();
    }
  }

  Future<StreamedResponse> _execute({
    required ApiHttpRequestMethod method,
    required ApiContentType? contentType,
    required String path,
    required String body,
    Map<String, String> headers = const {},
    Map<String, String?> parameters = const {},
    String? expectedToken,
  }) async {
    final revision = _sessionRevision;
    _checkRevision(revision);
    final header = await _headerForRevision(revision,
        headers: headers,
        contentType: contentType,
        expectedToken: expectedToken);
    final uriRequest = _setupHttpRequest(
      path: path,
      queryParameters: parameters,
    );
    final myRequest = Request(method.stringify, uriRequest)
      ..headers.addAll(header)
      ..body = body;

    _checkRevision(revision);
    try {
      final client = _httpClient;
      final response = await client.send(myRequest);
      return response;
    } on SocketException catch (e, stack) {
      _checkRevision(revision);
      logError(e, stack);
      throw InternetConnectionException();
    } catch (e, stack) {
      _checkRevision(revision);
      logError(e, stack);
      throw ApiProviderException(bodyContent: {'parserError': e.toString()});
    }
  }

  Future<Map<String, String>> _headerForRevision(int? revision,
      {Map<String, String> headers = const {},
      ApiContentType? contentType,
      String? expectedToken}) async {
    try {
      return await _setupHttpHeader(headers, contentType, expectedToken);
    } catch (_) {
      _checkRevision(revision);
      rethrow;
    }
  }

  Future<Map<String, String>> _setupHttpHeader([
    Map<String, String> headers = const {},
    ApiContentType? contentType,
    String? expectedToken,
  ]) async {
    if (_serverConfiguration is ISessionCredentialGuard &&
        await (_serverConfiguration as ISessionCredentialGuard)
            .credentialsBlocked) {
      throw ApiProviderSessionChangedError();
    }
    final token = await _serverConfiguration.apiToken ?? '';
    if (expectedToken != null && expectedToken != token) {
      throw ApiProviderSessionChangedError();
    }
    final userAgent = await _serverConfiguration.userAgent;
    if (_serverConfiguration is ISessionCredentialGuard &&
        await (_serverConfiguration as ISessionCredentialGuard)
            .credentialsBlocked) {
      throw ApiProviderSessionChangedError();
    }
    if (expectedToken != null &&
        ((await _serverConfiguration.apiToken ?? '') != token ||
            headers.entries.any((header) =>
                header.key.toLowerCase() == 'x-api-key' &&
                header.value != token))) {
      throw ApiProviderSessionChangedError();
    }
    final Map<String, String> httpHeaders = {
      'X-Api-Key': token,
      'User-Agent': userAgent,
      'Content-Type': contentType?.value ?? ApiContentType.formUrlEncoded.value,
      ...headers,
    };

    return httpHeaders;
  }

  Uri _setupHttpRequest({
    required String? path,
    Map<String, String?> queryParameters = const {},
  }) {
    final query = {...queryParameters};
    query.removeWhere((k, v) => v == null);
    return _serverConfiguration.baseUri.replace(
      path: path,
      queryParameters: query,
    );
  }

  Future<Response> _parseResponse(BaseResponse baseResponse) async {
    final response = (baseResponse is StreamedResponse)
        ? await Response.fromStream(baseResponse)
        : baseResponse as Response;
    final httpStatusCode = response.statusCode;

    if (ApiProvider._successfulResponse.contains(httpStatusCode)) {
      return response;
    } else if (httpStatusCode == ApiProvider._badRequest) {
      throw ApiProviderException(bodyContent: _parseBody(response.body));
    } else if (ApiProvider._invalidSession.contains(httpStatusCode)) {
      throw ApiProviderSessionError();
    } else if (httpStatusCode == ApiProvider._notFound) {
      throw ApiProviderException(bodyContent: _parseBody(response.body));
    } else if (ApiProvider._serverExceptions.contains(httpStatusCode)) {
      throw NetworkServerException();
    } else if (ApiProvider._serverTimeout.contains(httpStatusCode)) {
      throw NetworkServerException();
    } else {
      throw ApiProviderException(bodyContent: _parseBody(response.body));
    }
  }

  Map<String, dynamic> _parseBody(String body) {
    try {
      return jsonDecode(body);
    } catch (e, stack) {
      logError(e, stack);
      return {'parserError': e.toString()};
    }
  }
}

extension _HttpClientX on Client {
  Future<StreamedResponse> upload(MultipartRequest request) =>
      runWithClient(() => request.send(), () => this);
}

extension _ApiHttpRequestMethodStringify on ApiHttpRequestMethod {
  String get stringify {
    switch (this) {
      case ApiHttpRequestMethod.get:
        return 'GET';
      case ApiHttpRequestMethod.post:
        return 'POST';
      case ApiHttpRequestMethod.put:
        return 'PUT';
      case ApiHttpRequestMethod.delete:
        return 'DELETE';
    }
  }
}
