import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/features/feed/presentation/tweet/widgets/tweet_body.dart';
import 'package:penhas/app/features/feed/presentation/tweet/widgets/tweet_media_images.dart';

class _Configuration extends Mock implements IApiServerConfigure {}

class _SessionConfiguration extends ChangeNotifier
    implements IApiServerConfigure {
  String token = 'session-token';
  int reads = 0;

  @override
  Uri get baseUri => Uri.parse('https://api.penhas.com.br');

  @override
  Future<String?> get apiToken async {
    reads++;
    return token;
  }

  @override
  Future<String> get userAgent async => 'test';

  void changeToken(String next) {
    token = next;
    notifyListeners();
  }
}

class _StrictSessionConfiguration extends _SessionConfiguration
    implements IStrictApiTokenReader {
  int strictReads = 0;
  int tokenReads = 0;

  @override
  Future<String?> get apiToken async =>
      ++tokenReads == 1 ? '' : 'session-token';

  @override
  Future<String?> get verifiedApiToken async {
    if (++strictReads == 1) throw StateError('temporary storage failure');
    return 'session-token';
  }
}

class _DelayedClient extends http.BaseClient {
  final response = Completer<http.StreamedResponse>();
  http.BaseRequest? request;
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    this.request = request;
    return Future.any([
      response.future,
      (request as http.AbortableRequest)
          .abortTrigger!
          .then((_) => throw StateError('request canceled')),
    ]);
  }

  @override
  void close() => closes++;
}

class _ResponseClient extends http.BaseClient {
  _ResponseClient(this.response);

  final http.StreamedResponse response;
  http.BaseRequest? request;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    this.request = request;
    return response;
  }
}

class _UncooperativeClient extends http.BaseClient {
  final response = Completer<http.StreamedResponse>();
  http.BaseRequest? request;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    this.request = request;
    return response.future;
  }
}

void main() {
  late _Configuration configuration;
  late List<http.Request> requests;
  late MockClient imageClient;
  final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==');

  setUp(() {
    requests = [];
    imageClient = MockClient((request) async {
      requests.add(request);
      return http.Response.bytes(png, 200,
          headers: {'content-type': 'image/png'});
    });
    configuration = _Configuration();
    when(() => configuration.baseUri)
        .thenReturn(Uri.parse('https://api.penhas.com.br'));
    when(() => configuration.apiToken).thenAnswer((_) async => 'session-token');
  });

  Future<void> show(WidgetTester tester, List<String> media,
      {String content = 'Aviso da PenhaS', http.Client? client}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 390,
          child: TweetBody(
            content: content,
            badges: const [],
            mediaUrls: media,
            configuration: configuration,
            mediaClient: client ?? imageClient,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('panel image uses signed SD URL and authenticated request',
      (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [url]);
    expect(requests.single.url.toString(), url);
    expect(requests.single.headers['X-Api-Key'], 'session-token');
    expect(requests.single.followRedirects, isFalse);
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<MemoryImage>());
    expect(image.fit, BoxFit.contain);
    expect(image.errorBuilder, isNotNull);
    await tester.runAsync(
        () => precacheImage(image.image, tester.element(find.byType(Image))));
    await tester.pump();
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(find.text('Imagem indisponível'), findsNothing);
    expect(find.text('Aviso da PenhaS'), findsOneWidget);
  });

  testWidgets('no image for text-only post or URL outside signed media path',
      (tester) async {
    await show(tester, const []);
    expect(find.byType(Image), findsNothing);
    expect(requests, isEmpty);
    await show(tester,
        const ['https://untrusted.example/collect/?m=photo&q=sd&h=abc']);
    expect(find.byType(Image), findsNothing);
    expect(requests, isEmpty);
    verifyNever(() => configuration.apiToken);
    expect(find.text('Aviso da PenhaS'), findsOneWidget);
  });

  testWidgets('invalid UTF-8 in one URL does not hide text or other images',
      (tester) async {
    const valid = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [
      'https://api.penhas.com.br/media-download/?m=%FF&q=sd&h=abc',
      valid,
    ]);
    expect(tester.takeException(), isNull);
    expect(find.text('Aviso da PenhaS'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(requests, hasLength(1));
  });

  testWidgets('redirect never forwards authentication to another origin',
      (tester) async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response('', 302,
          headers: {'location': 'https://other.example/collect'});
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single.url.host, 'api.penhas.com.br');
    expect(requests.single.followRedirects, isFalse);
    expect(requests.single.headers['X-Api-Key'], 'session-token');
    expect(find.text('Imagem indisponível'), findsOneWidget);
  });

  testWidgets('the same signed URL is not reused by a different account',
      (tester) async {
    final session = _SessionConfiguration();
    addTearDown(session.dispose);
    final denied = Completer<http.Response>();
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      if (request.headers['X-Api-Key'] != 'session-token') {
        return denied.future;
      }
      return http.Response.bytes(
          base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='),
          200,
          headers: {'content-type': 'image/png'});
    });
    Widget page() => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: session,
              client: client,
            ),
          ),
        );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Imagem indisponível'), findsNothing);
    session.changeToken('second-account');
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    denied.complete(http.Response('Forbidden', 403));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(session.reads, 2);
    expect(find.byType(Image), findsNothing);
    expect(find.text('Imagem indisponível'), findsOneWidget);
  });

  testWidgets('rebuilding a post does not re-read token or reload image',
      (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=photo&q=sd&h=signed';
    await show(tester, [url]);
    expect(requests, hasLength(1));
    verify(() => configuration.apiToken).called(1);
    await show(tester, [url]);
    expect(requests, hasLength(1));
    verifyNever(() => configuration.apiToken);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('changing HTTP client retries an unavailable signed image',
      (tester) async {
    const url =
        'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed';
    final first = MockClient((_) async => http.Response('', 404));
    var secondRequests = 0;
    final second = MockClient((_) async {
      secondRequests++;
      return http.Response.bytes(png, 200);
    });
    Widget page(http.Client client) => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
                mediaUrls: const [url],
                configuration: configuration,
                client: client),
          ),
        );

    await tester.pumpWidget(page(first));
    await tester.pumpAndSettle();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    await tester.pumpWidget(page(second));
    await tester.pumpAndSettle();
    expect(secondRequests, 1);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('returning to a removed URL loads it again', (tester) async {
    const first =
        'https://api.penhas.com.br/media-download/?m=first&q=sd&h=signed';
    const second =
        'https://api.penhas.com.br/media-download/?m=second&q=sd&h=signed';
    Widget page(String url) => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
                mediaUrls: [url],
                configuration: configuration,
                client: imageClient),
          ),
        );

    await tester.pumpWidget(page(first));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(second));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(first));
    await tester.pumpAndSettle();
    expect(requests.map((request) => request.url.queryParameters['m']),
        ['first', 'second', 'first']);
  });

  testWidgets('a failed token read can be retried on a later rebuild',
      (tester) async {
    var reads = 0;
    when(() => configuration.apiToken).thenAnswer((_) async {
      if (++reads == 1) throw StateError('temporary storage failure');
      return 'session-token';
    });
    Widget page() => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: configuration,
              client: imageClient,
            ),
          ),
        );

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(requests, hasLength(1));
  });

  testWidgets('a swallowed token read error cannot strand signed images',
      (tester) async {
    final strict = _StrictSessionConfiguration();
    Widget page() => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: strict,
              client: imageClient,
            ),
          ),
        );

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(strict.strictReads, 2);
    expect(requests, hasLength(1));
  });

  testWidgets('a pending token retry survives another parent rebuild',
      (tester) async {
    final retry = Completer<String?>();
    var reads = 0;
    when(() => configuration.apiToken).thenAnswer((_) {
      reads++;
      if (reads == 1) return Future.error(StateError('temporary failure'));
      if (reads == 2) return retry.future;
      return Future.value('stale third read');
    });
    Widget page() => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: configuration,
              client: imageClient,
            ),
          ),
        );
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.pumpWidget(page());
    await tester.pump();
    await tester.pumpWidget(page());
    await tester.pump();
    expect(reads, 2);
    retry.complete('session-token');
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single.headers['X-Api-Key'], 'session-token');
  });

  testWidgets('changing from a borrowed client does not close that client',
      (tester) async {
    final borrowed = _DelayedClient();
    Widget page(http.Client? client) => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: configuration,
              client: client,
            ),
          ),
        );
    await tester.pumpWidget(page(borrowed));
    await tester.pump();
    expect(borrowed.request, isNotNull);
    await tester.pumpWidget(page(null));
    borrowed.response.complete(http.StreamedResponse(Stream.value(png), 200));
    await tester.pumpAndSettle();
    expect(borrowed.closes, 0);
  });

  testWidgets('an oversized image is rejected before reading its body',
      (tester) async {
    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 200,
        contentLength: 8 * 1024 * 1024 + 1));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(canceled, isTrue);
  });

  testWidgets('a stream without content length is also size-limited',
      (tester) async {
    final oversized = Uint8List(8 * 1024 * 1024 + 1)
      ..setRange(0, png.length, png);
    final client =
        _ResponseClient(http.StreamedResponse(Stream.value(oversized), 200));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('a stalled image request times out and shows a fallback',
      (tester) async {
    final client = _DelayedClient();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    expect(client.request, isNotNull);
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.text('Imagem indisponível'), findsOneWidget);
  });

  testWidgets('a noncooperative response body times out and is canceled',
      (tester) async {
    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 200));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(canceled, isTrue);
  });

  testWidgets('body error and failed cancellation show the fallback',
      (tester) async {
    var canceled = false;
    var aborted = false;
    final body = StreamController<List<int>>(onCancel: () async {
      canceled = true;
      throw StateError('cancel failed');
    });
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 200));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    (client.request as http.AbortableRequest)
        .abortTrigger!
        .then((_) => aborted = true);
    body.add(png.sublist(0, 5));
    body.addError(StateError('socket stopped'));
    await tester.pumpAndSettle();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(canceled, isTrue);
    expect(aborted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a response arriving after timeout is discarded', (tester) async {
    final client = _UncooperativeClient();
    Widget page() => MaterialApp(
          home: Scaffold(
            body: TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: configuration,
              client: client,
            ),
          ),
        );
    await tester.pumpWidget(page());
    await tester.pump();
    expect(client.request, isNotNull);
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.text('Imagem indisponível'), findsOneWidget);

    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    addTearDown(() => unawaited(body.close()));
    client.response.complete(http.StreamedResponse(body.stream, 200));
    await tester.pumpAndSettle();
    expect(canceled, isTrue);
  });

  testWidgets('unmounting an image cancels its outstanding request',
      (tester) async {
    final client = _DelayedClient();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    final request = client.request;
    expect(request, isA<http.AbortableRequest>());
    var aborted = false;
    (request! as http.AbortableRequest)
        .abortTrigger!
        .then((_) => aborted = true);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(aborted, isTrue);
    expect(client.closes, 0);
  });

  testWidgets('a completed image releases its pending abort trigger',
      (tester) async {
    final client = _UncooperativeClient();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    final request = client.request as http.AbortableRequest;
    client.response.complete(http.StreamedResponse(
        http.ByteStream.fromBytes(png), 200,
        headers: {'content-type': 'image/png'}));
    await tester.pumpAndSettle();

    var released = false;
    request.abortTrigger!.then((_) => released = true);
    await tester.pump();
    expect(released, isTrue);
  });

  testWidgets('session invalidation cannot reenter request cancellation',
      (tester) async {
    final session = _SessionConfiguration();
    addTearDown(session.dispose);
    var cancellations = 0;
    final body = StreamController<List<int>>(onCancel: () {
      cancellations++;
      session.changeToken('nested-session');
    });
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 200));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: session,
          client: client,
        ),
      ),
    ));
    await tester.pump();
    expect(client.request, isNotNull);

    session.changeToken('replacement-session');
    await tester.pump();

    expect(cancellations, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a redirect releases the unused response stream', (tester) async {
    var canceled = false;
    final body = StreamController<List<int>>(onCancel: () => canceled = true);
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 302,
        headers: {'location': 'https://other.example/collect'}));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(canceled, isTrue);
  });

  testWidgets('a failed response cancel does not escape the media fallback',
      (tester) async {
    final body = StreamController<List<int>>(
      onCancel: () async => throw StateError('socket canceled with error'),
    );
    addTearDown(() => unawaited(body.close()));
    final client = _ResponseClient(http.StreamedResponse(body.stream, 302));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TweetMediaImages(
          mediaUrls: const [
            'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          ],
          configuration: configuration,
          client: client,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'media reserves space before token loads so a comment does not move',
      (tester) async {
    final token = Completer<String?>();
    when(() => configuration.apiToken).thenAnswer((_) => token.future);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TweetMediaImages(
              mediaUrls: const [
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
              ],
              configuration: configuration,
              client: imageClient,
            ),
            const Text('Comentário alvo'),
          ],
        ),
      ),
    ));
    final before = tester.getTopLeft(find.text('Comentário alvo')).dy;
    expect(find.byType(Image), findsNothing);
    token.complete('session-token');
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(tester.getTopLeft(find.text('Comentário alvo')).dy, before);
  });

  testWidgets('uses configured API origin for a signed local-stack URL',
      (tester) async {
    const query = 'm=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, ['http://localhost:18000/media-download/?$query']);
    expect(requests.single.url.toString(),
        'https://api.penhas.com.br/media-download/?$query');
    expect(requests.single.headers['X-Api-Key'], 'session-token');
  });

  testWidgets('unavailable image does not hide the post or throw',
      (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [url],
        client: MockClient((_) async => http.Response('Not found', 404)));

    expect(find.text('Aviso da PenhaS'), findsOneWidget);
    expect(find.text('Imagem indisponível'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('image-only post remains visible without text', (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [url], content: '');
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
