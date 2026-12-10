import 'package:asuka/asuka.dart';
import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_engage_request_option.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_entity.dart';
import 'package:penhas/app/features/feed/domain/repositories/i_tweet_repositories.dart';
import 'package:penhas/app/features/feed/domain/usecases/feed_use_cases.dart';
import 'package:penhas/app/features/feed/domain/usecases/tweet_filter_preference.dart';
import 'package:penhas/app/features/feed/presentation/stores/tweet_controller.dart';

class _Repository extends Mock implements ITweetRepository {}

class _Filters extends Mock implements TweetFilterPreference {}

void main() {
  setUpAll(() {
    registerFallbackValue(TweetEngageRequestOption(tweetId: '', message: ''));
  });

  for (final (failure, feedback) in [
    (ServerSideSessionFailed(), 'A sessão mudou. A denúncia não foi enviada.'),
    (ServerFailure(), 'Não foi possível enviar a denúncia. Tente novamente.'),
  ]) {
    testWidgets('report failure $failure remains open with feedback',
        (tester) async {
      final repository = _Repository();
      final filters = _Filters();
      when(() => filters.categories).thenReturn([]);
      when(() => filters.getTags()).thenReturn([]);
      when(() => repository.report(option: any(named: 'option')))
          .thenAnswer((_) async => left(failure));
      final controller = TweetController(
        useCase: FeedUseCases(
          repository: repository,
          filterPreference: filters,
        ),
      );
      final tweet = TweetEntity(
        id: 'post',
        userName: 'user',
        clientId: 1,
        createdAt: '2020-01-01 00:00:00',
        totalReply: 0,
        totalLikes: 0,
        anonymous: false,
        content: 'content',
        avatar: 'https://site.com/avatar.png',
        meta: const TweetMeta(liked: false, owner: false),
        badges: const [],
      );
      await tester.pumpWidget(MaterialApp(
        builder: Asuka.builder,
        home: Scaffold(
          body: TextButton(
            onPressed: () => controller.report(tweet),
            child: const Text('Abrir'),
          ),
        ),
      ));

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enviar'));
      await tester.pumpAndSettle();

      expect(find.text('Denunciar'), findsOneWidget);
      expect(find.text(feedback), findsOneWidget);
    });
  }
}
