import 'dart:async';
import 'dart:convert';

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
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.host, 'api.penhas.com.br');
      expect(request.followRedirects, isFalse);
      expect(request.headers['X-Api-Key'], 'session-token');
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
    expect(requests, 1);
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
