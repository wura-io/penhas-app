import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/features/feed/presentation/tweet/widgets/tweet_body.dart';

class _Configuration extends Mock implements IApiServerConfigure {}

void main() {
  late _Configuration configuration;

  setUp(() {
    configuration = _Configuration();
    when(() => configuration.baseUri)
        .thenReturn(Uri.parse('https://api.penhas.com.br'));
    when(() => configuration.apiToken).thenAnswer((_) async => 'session-token');
  });

  Future<void> show(WidgetTester tester, List<String> media,
      {String content = 'Aviso da PenhaS'}) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 390,
          child: TweetBody(
            content: content,
            badges: const [],
            mediaUrls: media,
            configuration: configuration,
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('panel image uses signed SD URL and authenticated request',
      (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [url]);
    final image = tester.widget<Image>(find.byType(Image));
    final network = image.image as NetworkImage;
    expect(network.url, url);
    expect(network.headers?['X-Api-Key'], 'session-token');
    expect(image.errorBuilder, isNotNull);
    expect(find.text('Aviso da PenhaS'), findsOneWidget);
  });

  testWidgets('no image for text-only post or URL outside signed media path',
      (tester) async {
    await show(tester, const []);
    expect(find.byType(Image), findsNothing);
    await show(tester,
        const ['https://untrusted.example/collect/?m=photo&q=sd&h=abc']);
    expect(find.byType(Image), findsNothing);
    verifyNever(() => configuration.apiToken);
    expect(find.text('Aviso da PenhaS'), findsOneWidget);
  });

  testWidgets('uses configured API origin for a signed local-stack URL',
      (tester) async {
    const query = 'm=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, ['http://localhost:18000/media-download/?$query']);
    final image = tester.widget<Image>(find.byType(Image));
    final network = image.image as NetworkImage;
    expect(network.url, 'https://api.penhas.com.br/media-download/?$query');
    expect(network.headers?['X-Api-Key'], 'session-token');
  });

  testWidgets('unavailable image does not hide the post or throw',
      (tester) async {
    const url = 'https://api.penhas.com.br/media-download/'
        '?m=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa&q=sd&h=abc123def456';
    await show(tester, [url]);
    await tester.pump(const Duration(milliseconds: 300));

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
