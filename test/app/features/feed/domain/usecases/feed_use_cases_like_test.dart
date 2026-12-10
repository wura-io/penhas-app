import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_engage_request_option.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_entity.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_request_option.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_session_entity.dart';
import 'package:penhas/app/features/feed/domain/repositories/i_tweet_repositories.dart';
import 'package:penhas/app/features/feed/domain/usecases/feed_use_cases.dart';
import 'package:penhas/app/features/feed/domain/usecases/tweet_filter_preference.dart';
import 'package:penhas/app/features/feed/data/models/tweet_model.dart';

import '../../../../../utils/json_util.dart';

class MockTweetRepository extends Mock implements ITweetRepository {}

class MockTweetFilterPreference extends Mock implements TweetFilterPreference {}

void main() {
  late ITweetRepository repository;
  late TweetFilterPreference filterPreference;

  setUp(() {
    repository = MockTweetRepository();
    filterPreference = MockTweetFilterPreference();

    when(() => filterPreference.categories).thenReturn([]);
    when(() => filterPreference.getTags()).thenReturn([]);
  });

  setUpAll(() {
    registerFallbackValue(const TweetRequestOption());
    registerFallbackValue(TweetEngageRequestOption(tweetId: '', message: ''));
  });

  group(FeedUseCases, () {
    test('should not hit datasource on instantiate', () async {
      // act
      FeedUseCases(repository: repository, filterPreference: filterPreference);
      // assert
      verifyNoMoreInteractions(repository);
    });
    group('like()', () {
      late int maxRowsPerRequest;
      late TweetSessionEntity firstSessionResponse;
      late TweetEntity tweetEntity1;
      late TweetEntity tweetEntity2;
      late TweetEntity tweetEntity3;

      setUp(() {
        maxRowsPerRequest = 5;
        tweetEntity1 = TweetEntity(
          id: 'id_1',
          userName: 'user_2',
          clientId: 2,
          createdAt: '2020-02-04 00:00:02',
          totalReply: 0,
          totalLikes: 0,
          anonymous: false,
          content: 'content 4',
          avatar: 'http://site.com/avatar_2.png',
          meta: const TweetMeta(liked: false, owner: true),
          lastReply: const [],
          badges: [],
        );
        tweetEntity3 = TweetEntity(
          id: 'id_3',
          parentId: 'id_2',
          userName: 'user_6',
          clientId: 6,
          createdAt: '2020-03-01 00:00:01',
          totalReply: 0,
          totalLikes: 1,
          anonymous: false,
          content: 'comment 3',
          avatar: 'http://site.com/avatar_1.png',
          meta: const TweetMeta(liked: false, owner: true),
          lastReply: const [],
          badges: [],
        );
        tweetEntity2 = TweetEntity(
          id: 'id_2',
          userName: 'user_1',
          clientId: 1,
          createdAt: '2020-02-03 00:00:01',
          totalReply: 1,
          totalLikes: 0,
          anonymous: false,
          content: 'content 3',
          avatar: 'http://site.com/avatar_1.png',
          meta: const TweetMeta(liked: false, owner: true),
          lastReply: [tweetEntity3],
          badges: [],
        );

        firstSessionResponse = TweetSessionEntity(
          nextPage: null,
          hasMore: true,
          orderBy: TweetSessionOrder.latestFirst,
          tweets: [
            tweetEntity1,
            tweetEntity2,
          ],
        );
      });

      test('main tweet should get updated cache', () async {
        // arrange
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          maxRows: maxRowsPerRequest,
        );
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchOldestTweet();

        final likeResponse = tweetEntity1.copyWith(
          totalLikes: tweetEntity1.totalLikes + 1,
          meta: const TweetMeta(liked: true, owner: true),
        );
        final expected = right(
          FeedCache(
            tweets: [
              likeResponse,
              tweetEntity2,
            ],
          ),
        );
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(likeResponse));
        // act
        final received = await sut.like(tweetEntity1);
        // assert
        expect(received, expected);
      });

      test('liking a post retains media returned by the timeline API',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        post['media'] = [
          {
            'sd':
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          }
        ];
        final before = TweetModel.fromJson(post);
        final after = TweetModel.fromJson({
          ...post,
          'qtde_likes': before.totalLikes + 1,
          'meta': {...(post['meta'] as Map<String, dynamic>), 'liked': 1},
        }..remove('media'));
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
        );
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: true,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [before],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(after));

        await sut.fetchOldestTweet();
        final result = await sut.like(before);
        final updated = result.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.totalLikes, before.totalLikes + 1);
        expect(updated.mediaUrls, [
          'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
        ]);
      });

      for (final invalidMedia in [
        null,
        {'sd': 'not a list'},
        [
          {'sd': ''}
        ],
        [
          {'sd': 'https://api.penhas.com.br/media-download/?m=unsigned'}
        ],
      ]) {
        test('like retains cached media when response media is $invalidMedia',
            () async {
          final json =
              await JsonUtil.getJson(from: 'feed/retrieve_response.json');
          final post =
              (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
          const url =
              'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed';
          post['media'] = [
            {'sd': url}
          ];
          final before = TweetModel.fromJson(post);
          final response = Map<String, dynamic>.from(post);
          if (invalidMedia == null) {
            response.remove('media');
          } else {
            response['media'] = invalidMedia;
          }
          response['qtde_likes'] = before.totalLikes + 1;
          final sut = FeedUseCases(
              repository: repository, filterPreference: filterPreference);
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(TweetSessionEntity(
                    nextPage: null,
                    hasMore: false,
                    orderBy: TweetSessionOrder.latestFirst,
                    tweets: [before],
                  )));
          when(() => repository.like(option: any(named: 'option')))
              .thenAnswer((_) async => right(TweetModel.fromJson(response)));

          await sut.fetchOldestTweet();
          final result = await sut.like(before);
          final updated = result.fold((_) => fail('Like failed'),
              (cache) => cache.tweets.single as TweetEntity);
          expect(updated.totalLikes, before.totalLikes + 1);
          expect(updated.mediaUrls, [url]);
        });
      }

      test('explicit empty media on like removes deleted images', () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        post['media'] = [
          {
            'sd':
                'https://api.penhas.com.br/media-download/?m=photo&q=sd&h=signed'
          }
        ];
        final before = TweetModel.fromJson(post);
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [before],
                )));
        when(() => repository.like(option: any(named: 'option'))).thenAnswer(
            (_) async => right(TweetModel.fromJson({...post, 'media': []})));

        await sut.fetchOldestTweet();
        final result = await sut.like(before);
        final updated = result.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.mediaUrls, isEmpty);
      });

      test('two partial likes preserve the completeness of an empty cache',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        post['media'] = [];
        final cached = TweetModel.fromJson(post);
        final partial = TweetModel.fromJson({
          ...post,
          'qtde_likes': cached.totalLikes + 1,
        }..remove('media'));
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [cached],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(partial));
        await sut.fetchOldestTweet();

        final first = await sut.like(cached);
        final second = await sut.like(cached);
        for (final result in [first, second]) {
          final updated = result.fold((_) => fail('like failed'),
              (cache) => cache.tweets.single as TweetEntity);
          expect(updated.mediaUrls, isEmpty);
          expect(updated.mediaIsComplete, isTrue);
        }
      });

      test('mixed media retains usable SD when the cache has no media',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        post.remove('media');
        final original = TweetModel.fromJson(post);
        const signed =
            'https://api.penhas.com.br/media-download/?m=valid&q=sd&h=signed';
        final response = TweetModel.fromJson({
          ...post,
          'media': [
            {'sd': signed},
            {'sd': ''}
          ],
          'qtde_likes': 1,
        });
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [original],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(response));

        await sut.fetchOldestTweet();
        final liked = await sut.like(original);
        final updated = liked.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.mediaUrls, [signed]);
      });

      test('mixed like media replaces an expired cached signed image',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        const old =
            'https://api.penhas.com.br/media-download/?m=old&q=sd&h=expired';
        const fresh =
            'https://api.penhas.com.br/media-download/?m=new&q=sd&h=fresh';
        post['media'] = [
          {'sd': old}
        ];
        final cached = TweetModel.fromJson(post);
        final response = TweetModel.fromJson({
          ...post,
          'media': [
            {'sd': fresh},
            {'sd': ''}
          ],
        });
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [cached],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(response));

        await sut.fetchOldestTweet();
        final result = await sut.like(cached);
        final updated = result.fold((_) => fail('like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.mediaUrls, [fresh]);
      });

      test('like uses the media from the cache updated during the request',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        post['media'] = [
          {'sd': 'https://api.penhas.com.br/media-download/?m=old&q=sd&h=old'}
        ];
        final original = TweetModel.fromJson(post);
        final refreshed = TweetModel.fromJson({
          ...post,
          'media': [
            {'sd': 'https://api.penhas.com.br/media-download/?m=new&q=sd&h=new'}
          ]
        });
        final likeResponse = Map<String, dynamic>.from(post)
          ..remove('media')
          ..['qtde_likes'] = 1;
        final pending = Completer<Either<Failure, TweetEntity>>();
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        var fetches = 0;
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [fetches++ == 0 ? original : refreshed],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) => pending.future);

        await sut.fetchOldestTweet();
        final liking = sut.like(original);
        await sut.fetchNewestTweet();
        pending.complete(right(TweetModel.fromJson(likeResponse)));
        final result = await liking;
        final updated = result.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.first as TweetEntity);
        expect(updated.mediaUrls, refreshed.mediaUrls);
        expect(updated.totalLikes, 1);
      });

      test('like preserves the cached media of an unchanged last reply',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        final reply = <String, dynamic>{
          ...post,
          'id': 'comment',
          'meta': {
            ...(post['meta'] as Map<String, dynamic>),
            'parent_id': post['id']
          },
          'last_reply': null,
          'media': [
            {
              'sd':
                  'https://api.penhas.com.br/media-download/?m=comment&q=sd&h=signed'
            }
          ]
        };
        post['last_reply'] = reply;
        final original = TweetModel.fromJson(post);
        final replyResponse = Map<String, dynamic>.from(reply)..remove('media');
        final response = TweetModel.fromJson({
          ...post,
          'last_reply': replyResponse,
          'qtde_likes': 1,
        });
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: [original],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(response));

        await sut.fetchOldestTweet();
        final result = await sut.like(original);
        final updated = result.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.lastReply.single.mediaUrls,
            original.lastReply.single.mediaUrls);
      });

      test('new last reply borrows signed media from the loaded detail',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        final replyA = <String, dynamic>{
          ...post,
          'id': 'comment-a',
          'meta': {
            ...(post['meta'] as Map<String, dynamic>),
            'parent_id': post['id']
          },
          'last_reply': null,
          'media': [
            {
              'sd':
                  'https://api.penhas.com.br/media-download/?m=a&q=sd&h=signed'
            }
          ],
        };
        final replyB = <String, dynamic>{
          ...replyA,
          'id': 'comment-b',
          'media': [
            {
              'sd':
                  'https://api.penhas.com.br/media-download/?m=b&q=sd&h=signed'
            }
          ],
        };
        post['last_reply'] = replyA;
        post['qtde_comentarios'] = 2;
        final original = TweetModel.fromJson(post);
        final response = TweetModel.fromJson({
          ...post,
          'last_reply': Map<String, dynamic>.from(replyB)..remove('media'),
          'qtde_likes': original.totalLikes + 1,
        });
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        var fetches = 0;
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  parent: fetches++ == 0 ? null : original,
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets:
                      fetches == 1 ? [original] : [TweetModel.fromJson(replyB)],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(response));
        await sut.fetchOldestTweet();
        await sut.fetchTweetDetail(original.id);

        final result = await sut.like(original);
        final updated = result.fold((_) => fail('like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(updated.lastReply.single.id, 'comment-b');
        expect(updated.lastReply.single.mediaUrls,
            ['https://api.penhas.com.br/media-download/?m=b&q=sd&h=signed']);
      });

      test('zero comments remove a stale last reply from feed and detail',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        final reply = <String, dynamic>{
          ...post,
          'id': 'comment',
          'meta': {
            ...(post['meta'] as Map<String, dynamic>),
            'parent_id': post['id'],
          },
          'last_reply': null,
          'media': [
            {'sd': 'https://api.penhas.com.br/media-download/?m=r&q=sd&h=s'}
          ],
        };
        post['last_reply'] = reply;
        post['qtde_comentarios'] = 1;
        final original = TweetModel.fromJson(post);
        final withoutReplies = TweetModel.fromJson({
          ...post,
          'last_reply': null,
          'qtde_comentarios': 0,
          'qtde_likes': 1,
        });
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        var fetches = 0;
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  parent: fetches++ == 0 ? null : original,
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets:
                      fetches == 1 ? [original] : [original.lastReply.single],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(withoutReplies));

        await sut.fetchOldestTweet();
        await sut.fetchTweetDetail(original.id);
        final details = <Either<Failure, FeedCache>>[];
        final subscription = sut.tweetDetail(original.id).listen(details.add);
        addTearDown(subscription.cancel);
        final result = await sut.like(original);
        await Future<void>.delayed(Duration.zero);
        final timeline = result.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(timeline.lastReply, isEmpty);
        final detail = details.last.fold((_) => fail('Detail failed'),
            (cache) => cache.tweets.first as TweetEntity);
        expect(detail.totalLikes, 1);
        expect(detail.lastReply, isEmpty);
        expect(
          details.last.fold((_) => fail('Detail failed'),
              (cache) => cache.tweets.map((item) => (item as TweetEntity).id)),
          [original.id],
        );
      });

      test('reply like uses current detail media when response omits media',
          () async {
        final json =
            await JsonUtil.getJson(from: 'feed/retrieve_response.json');
        final post =
            (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
        final reply = <String, dynamic>{
          ...post,
          'id': 'comment',
          'meta': {
            ...(post['meta'] as Map<String, dynamic>),
            'parent_id': post['id']
          },
          'last_reply': null,
          'media': [
            {'sd': 'https://api.penhas.com.br/media-download/?m=old&q=sd&h=old'}
          ],
        };
        post['last_reply'] = reply;
        final parent = TweetModel.fromJson(post);
        final currentReply = TweetModel.fromJson({
          ...reply,
          'media': [
            {'sd': 'https://api.penhas.com.br/media-download/?m=new&q=sd&h=new'}
          ]
        });
        final response = Map<String, dynamic>.from(reply)
          ..remove('media')
          ..['qtde_likes'] = 1;
        final sut = FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        var fetches = 0;
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  parent: fetches++ == 0 ? null : parent,
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: fetches == 1 ? [parent] : [currentReply],
                )));
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(TweetModel.fromJson(response)));

        await sut.fetchOldestTweet();
        await sut.fetchTweetDetail(parent.id);
        final updatedDetail = Completer<TweetEntity>();
        final subscription = sut.tweetDetail(parent.id).listen((result) {
          result.fold((_) {}, (cache) {
            final reply = cache.tweets.last as TweetEntity;
            if (reply.totalLikes == 1 && !updatedDetail.isCompleted) {
              updatedDetail.complete(reply);
            }
          });
        });
        addTearDown(subscription.cancel);
        final liked = await sut.like(parent.lastReply.single);

        final timeline = liked.fold((_) => fail('Like failed'),
            (cache) => cache.tweets.single as TweetEntity);
        expect(timeline.lastReply.single.totalLikes, 1);
        expect(timeline.lastReply.single.mediaUrls,
            parent.lastReply.single.mediaUrls);
        final detail =
            await updatedDetail.future.timeout(const Duration(seconds: 2));
        expect(detail.totalLikes, 1);
        expect(detail.mediaUrls, currentReply.mediaUrls);
      });

      for (final explicitEmpty in [false, true]) {
        test(
            'reply preview ${explicitEmpty ? 'keeps explicit empty media' : 'borrows detail media when unknown'}',
            () async {
          final json =
              await JsonUtil.getJson(from: 'feed/retrieve_response.json');
          final post =
              (json['tweets'] as List<dynamic>).first as Map<String, dynamic>;
          final reply = <String, dynamic>{
            ...post,
            'id': 'comment',
            'meta': {
              ...(post['meta'] as Map<String, dynamic>),
              'parent_id': post['id']
            },
            'last_reply': null,
          }..remove('media');
          if (explicitEmpty) reply['media'] = [];
          post['last_reply'] = reply;
          post['qtde_comentarios'] = 1;
          final parent = TweetModel.fromJson(post);
          const detailUrl =
              'https://api.penhas.com.br/media-download/?m=detail&q=sd&h=signed';
          final currentReply = TweetModel.fromJson({
            ...reply,
            'media': [
              {'sd': detailUrl}
            ],
          });
          final response =
              TweetModel.fromJson({...reply, 'qtde_likes': 1}..remove('media'));
          final sut = FeedUseCases(
              repository: repository, filterPreference: filterPreference);
          var fetches = 0;
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(TweetSessionEntity(
                    parent: fetches++ == 0 ? null : parent,
                    nextPage: null,
                    hasMore: false,
                    orderBy: TweetSessionOrder.latestFirst,
                    tweets: fetches == 1 ? [parent] : [currentReply],
                  )));
          when(() => repository.like(option: any(named: 'option')))
              .thenAnswer((_) async => right(response));

          await sut.fetchOldestTweet();
          await sut.fetchTweetDetail(parent.id);
          final liked = await sut.like(parent.lastReply.single);
          final timeline = liked.fold((_) => fail('Like failed'),
              (cache) => cache.tweets.single as TweetEntity);
          expect(timeline.lastReply.single.totalLikes, 1);
          expect(timeline.lastReply.single.mediaUrls,
              explicitEmpty ? isEmpty : [detailUrl]);
        });
      }

      test('sub tweet should get updated cache', () async {
        // arrange
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          maxRows: maxRowsPerRequest,
        );
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchOldestTweet();

        final likeResponse = tweetEntity3.copyWith(
          totalLikes: tweetEntity3.totalLikes + 1,
          meta: const TweetMeta(liked: true, owner: true),
        );
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(likeResponse));
        final expected = right(
          FeedCache(
            tweets: [
              tweetEntity1,
              tweetEntity2.copyWith(
                lastReply: [likeResponse],
              ),
            ],
          ),
        );
        // act
        final received = await sut.like(tweetEntity3);
        // assert
        expect(received, expected);
      });
    });
    group('unlike()', () {
      late int maxRowsPerRequet;
      late TweetSessionEntity firstSessionResponse;
      late TweetEntity tweetEntity1;
      late TweetEntity tweetEntity2;
      late TweetEntity tweetEntity3;

      setUp(() {
        maxRowsPerRequet = 5;
        tweetEntity1 = TweetEntity(
          id: 'id_1',
          userName: 'user_2',
          clientId: 2,
          createdAt: '2020-02-04 00:00:02',
          totalReply: 0,
          totalLikes: 1,
          anonymous: false,
          content: 'content 4',
          avatar: 'http://site.com/avatar_2.png',
          meta: const TweetMeta(liked: true, owner: true),
          lastReply: const [],
          badges: [],
        );
        tweetEntity3 = TweetEntity(
          id: 'id_3',
          parentId: 'id_2',
          userName: 'user_6',
          clientId: 6,
          createdAt: '2020-03-01 00:00:01',
          totalReply: 0,
          totalLikes: 1,
          anonymous: false,
          content: 'comment 3',
          avatar: 'http://site.com/avatar_1.png',
          meta: const TweetMeta(liked: true, owner: true),
          lastReply: const [],
          badges: [],
        );
        tweetEntity2 = TweetEntity(
          id: 'id_2',
          userName: 'user_1',
          clientId: 1,
          createdAt: '2020-02-03 00:00:01',
          totalReply: 1,
          totalLikes: 1,
          anonymous: false,
          content: 'content 3',
          avatar: 'http://site.com/avatar_1.png',
          meta: const TweetMeta(liked: true, owner: true),
          lastReply: [tweetEntity3],
          badges: [],
        );

        firstSessionResponse = TweetSessionEntity(
          nextPage: null,
          hasMore: true,
          orderBy: TweetSessionOrder.latestFirst,
          tweets: [
            tweetEntity1,
            tweetEntity2,
          ],
        );
      });

      test('main tweet should get updated cache', () async {
        // arrange
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          maxRows: maxRowsPerRequet,
        );
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchOldestTweet();

        final likeResponse = tweetEntity1.copyWith(
          totalLikes: tweetEntity1.totalLikes - 1,
          meta: const TweetMeta(liked: false, owner: true),
        );
        final expected = right(
          FeedCache(
            tweets: [
              likeResponse,
              tweetEntity2,
            ],
          ),
        );
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(likeResponse));
        // act
        final received = await sut.unlike(tweetEntity1);
        // assert
        expect(received, expected);
      });

      test('sub tweet should get updated cache', () async {
        // arrange
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          maxRows: maxRowsPerRequet,
        );
        when(() => repository.fetch(option: any(named: 'option')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchOldestTweet();

        final likeResponse = tweetEntity3.copyWith(
          totalLikes: 0,
          meta: const TweetMeta(liked: false, owner: true),
        );
        when(() => repository.like(option: any(named: 'option')))
            .thenAnswer((_) async => right(likeResponse));
        final expected = right(
          FeedCache(
            tweets: [
              tweetEntity1,
              tweetEntity2.copyWith(
                lastReply: [likeResponse],
              ),
            ],
          ),
        );
        // act
        final received = await sut.unlike(tweetEntity3);
        // assert
        expect(received, expected);
      });
    });
  });
}
