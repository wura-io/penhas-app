import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:penhas/app/core/error/failures.dart';
import 'package:penhas/app/core/entities/valid_fiel.dart';
import 'package:penhas/app/core/managers/app_configuration.dart';
import 'package:penhas/app/core/network/api_client.dart';
import 'package:penhas/app/core/network/api_server_configure.dart';
import 'package:penhas/app/core/storage/i_local_storage.dart';
import 'package:penhas/app/features/feed/data/repositories/tweet_repository.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_engage_request_option.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_entity.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_request_option.dart';
import 'package:penhas/app/features/feed/domain/entities/tweet_session_entity.dart';
import 'package:penhas/app/features/feed/domain/repositories/i_tweet_repositories.dart';
import 'package:penhas/app/features/feed/domain/usecases/feed_use_cases.dart';
import 'package:penhas/app/features/feed/domain/usecases/tweet_filter_preference.dart';

class MockTweetRepository extends Mock implements ITweetRepository {}

class MockTweetFilterPreference extends Mock implements TweetFilterPreference {}

class _SessionConfiguration extends ChangeNotifier
    implements IApiServerConfigure, ISessionRevision {
  @override
  int sessionRevision = 0;
  @override
  bool sessionTransitionPending = false;
  String token = 'old-session';
  bool failNextTokenRead = false;
  int remainingTokenReadFailures = 0;
  Completer<String?>? blockedTokenRead;
  Completer<void>? tokenReadStarted;
  void Function(int)? onTokenRead;
  int tokenReads = 0;

  @override
  Uri get baseUri => Uri.parse('https://api.penhas.com.br');

  @override
  Future<String?> get apiToken async {
    final current = token;
    onTokenRead?.call(++tokenReads);
    final pending = blockedTokenRead;
    if (pending != null) {
      blockedTokenRead = null;
      tokenReadStarted?.complete();
      return pending.future;
    }
    if (failNextTokenRead || remainingTokenReadFailures > 0) {
      failNextTokenRead = false;
      if (remainingTokenReadFailures > 0) --remainingTokenReadFailures;
      throw StateError('temporary storage error');
    }
    return current;
  }

  @override
  Future<String> get userAgent async => 'test';

  void logout() => notifyListeners();
}

class _VolatileTokenStorage implements ILocalStorage {
  String? token = 'old-session';
  bool failNextRead = false;

  @override
  Future<String?> get(String key) async {
    if (key != 'br.com.penhas.tokenServer') return null;
    if (failNextRead) {
      failNextRead = false;
      throw StateError('secure storage temporarily unreadable');
    }
    return token;
  }

  @override
  Future<bool> hasKey(String key) async => await get(key) != null;

  @override
  Future<void> put(String key, String? value) async {
    if (key == 'br.com.penhas.tokenServer') token = value;
  }

  @override
  Future<void> delete(String key) => put(key, null);
}

class _FailedTokenDeleteStorage extends _VolatileTokenStorage {
  final deleting = Completer<void>();
  final allowFailure = Completer<void>();

  @override
  Future<void> delete(String key) async {
    if (key != 'br.com.penhas.tokenServer') {
      await super.delete(key);
      return;
    }
    deleting.complete();
    await allowFailure.future;
    throw StateError('secure token deletion failed');
  }
}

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
    registerFallbackValue(TweetCreateRequestOption(message: ''));
  });

  group(FeedUseCases, () {
    test(
      'do not hit datasource on instantiate',
      () async {
        // act
        FeedUseCases(
            repository: repository, filterPreference: filterPreference);
        // assert
        verifyNoMoreInteractions(repository);
      },
    );
    group('fetchNewestTweet()', () {
      late int maxRowsPerRequet;
      late TweetSessionEntity firstSessionResponse;
      late TweetSessionEntity secondSessionResponse;
      late TweetSessionEntity thirdSessionResponse;

      setUp(() {
        maxRowsPerRequet = 5;
        firstSessionResponse = TweetSessionEntity(
          nextPage: '_next_page_request_1_',
          hasMore: true,
          orderBy: TweetSessionOrder.latestFirst,
          tweets: [
            TweetEntity(
              id: 'id_2',
              userName: 'user_2',
              clientId: 2,
              createdAt: '2020-01-01 00:00:02',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 2',
              avatar: 'http://site.com/avatar_2.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
            TweetEntity(
              id: 'id_1',
              userName: 'user_1',
              clientId: 1,
              createdAt: '2020-01-01 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 1',
              avatar: 'http://site.com/avatar_1.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
          ],
        );
        secondSessionResponse = TweetSessionEntity(
          nextPage: '_next_page_request_1_',
          hasMore: false,
          orderBy: TweetSessionOrder.oldestFirst,
          tweets: [
            TweetEntity(
              id: 'id_3',
              userName: 'user_1',
              clientId: 1,
              createdAt: '2020-02-02 00:00:02',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 1',
              avatar: 'http://site.com/avatar_1.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
            TweetEntity(
              id: 'id_4',
              userName: 'user_2',
              clientId: 2,
              createdAt: '2020-02-03 00:00:03',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 4',
              avatar: 'http://site.com/avatar_2.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
          ],
        );
        thirdSessionResponse = const TweetSessionEntity(
          nextPage: '_next_page_request_1_',
          hasMore: false,
          orderBy: TweetSessionOrder.oldestFirst,
          tweets: [],
        );
      });
      test('does not publish an old fetch after session invalidation',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final response = Completer<Either<Failure, TweetSessionEntity>>();
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);

        final pending = sut.fetchNewestTweet();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        configuration.logout();
        response.complete(right(firstSessionResponse));
        final result = await pending;
        await Future<void>.delayed(Duration.zero);

        expect(result.isLeft(), isTrue);
        expect(timeline.last.tweets, isEmpty);
      });
      test('credential change before notification discards old fetch result',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final response = Completer<Either<Failure, TweetSessionEntity>>();
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);

        final pending = sut.fetchNewestTweet();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        configuration.token = 'new-session';
        response.complete(right(firstSessionResponse));

        expect((await pending).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline, isNotEmpty);
        expect(timeline.every((cache) => cache.tweets.isEmpty), isTrue);
      });
      test('new token cannot paginate a cache owned by the previous token',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        configuration.token = 'new-session';

        expect((await sut.fetchOldestTweet()).isLeft(), isTrue);
        verify(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: 'old-session')).called(1);
        final recovery = await sut.fetchNewestTweet();
        expect(recovery.isRight(), isTrue);
        final options = verify(() => repository.fetch(
            option: captureAny(named: 'option'),
            expectedToken: 'new-session')).captured;
        expect((options.single as TweetRequestOption).nextPageToken, isNull);
      });

      test('temporary credential read failure keeps the old cache visible',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        await Future<void>.delayed(Duration.zero);
        final count = timeline.length;
        final delayed = Completer<Either<Failure, TweetSessionEntity>>();
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => delayed.future);

        final pending = sut.fetchNewestTweet();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        configuration.failNextTokenRead = true;
        delayed.complete(right(secondSessionResponse));
        expect((await pending).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline, hasLength(count));
        expect(timeline.last.tweets, firstSessionResponse.tweets);
      });
      test('revision change during credential read cannot clear a valid cache',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        await Future<void>.delayed(Duration.zero);
        final originalCount = timeline.length;
        final tokenRead = Completer<String?>();
        final readStarted = Completer<void>();
        configuration
          ..blockedTokenRead = tokenRead
          ..tokenReadStarted = readStarted;

        final pending = sut.fetchNewestTweet();
        await readStarted.future.timeout(const Duration(seconds: 1));
        configuration.sessionTransitionPending = true;
        configuration.sessionRevision++;
        configuration.sessionTransitionPending = false;
        tokenRead.complete('');

        expect((await pending).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline, hasLength(originalCount));
        expect(timeline.last.tweets, firstSessionResponse.tweets);
      });
      test('transitioning credential does not claim an anonymous feed',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
            configuration: configuration);
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));

        expect((await sut.fetchNewestTweet()).isRight(), isTrue);
        await Future<void>.delayed(Duration.zero);
        final count = timeline.length;
        configuration.sessionTransitionPending = true;
        configuration.token = '';

        expect((await sut.fetchOldestTweet()).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline, hasLength(count));
        expect(timeline.last.tweets, firstSessionResponse.tweets);
        verifyNever(() =>
            repository.fetch(option: any(named: 'option'), expectedToken: ''));
      });
      test(
          'production configuration distinguishes unreadable token from logout',
          () async {
        final storage = _VolatileTokenStorage();
        final configuration = ApiServerConfigure(
            appConfiguration: AppConfiguration(storage: storage));
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        await Future<void>.delayed(Duration.zero);
        final originalCount = timeline.length;
        final response = Completer<Either<Failure, TweetSessionEntity>>();
        final secondRequestStarted = Completer<void>();
        when(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken'))).thenAnswer((_) {
          secondRequestStarted.complete();
          return response.future;
        });

        final pending = sut.fetchNewestTweet();
        await secondRequestStarted.future.timeout(const Duration(seconds: 1));
        storage.failNextRead = true;
        response.complete(right(secondSessionResponse));

        expect((await pending).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline, hasLength(originalCount));
        expect(timeline.last.tweets, firstSessionResponse.tweets);
      });

      test('failed delete restores its optimistic removal after token recovers',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        final response = Completer<Either<Failure, ValidField>>();
        when(() => repository.delete(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        final tweet = firstSessionResponse.tweets.first as TweetEntity;

        final pending = sut.delete(tweet);
        await untilCalled(() => repository.delete(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        configuration.failNextTokenRead = true;
        response.complete(left(ServerSideSessionFailed()));

        expect((await pending).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets, contains(tweet));
      });

      test('failed delete reconciles after two unreadable credentials recover',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        final tweet = firstSessionResponse.tweets.first as TweetEntity;
        final response = Completer<Either<Failure, ValidField>>();
        final deleteStarted = Completer<void>();
        when(() => repository.delete(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken'))).thenAnswer((_) {
          deleteStarted.complete();
          return response.future;
        });
        final deleting = sut.delete(tweet);
        await deleteStarted.future.timeout(const Duration(seconds: 1));
        configuration.remainingTokenReadFailures = 2;
        response.complete(left(ServerFailure()));
        expect((await deleting).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets, isNot(contains(tweet)));

        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(TweetSessionEntity(
                  nextPage: null,
                  hasMore: false,
                  orderBy: TweetSessionOrder.latestFirst,
                  tweets: const [],
                )));
        await sut.fetchNewestTweet();
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets, contains(tweet));
      });

      test('failed delete cannot roll back a newer filtered reload', () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        var loads = 0;
        when(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken:
                any(named: 'expectedToken'))).thenAnswer((_) async =>
            right(++loads == 1 ? firstSessionResponse : secondSessionResponse));
        await sut.fetchNewestTweet();
        final tweet = firstSessionResponse.tweets.first as TweetEntity;
        final deleted = Completer<Either<Failure, ValidField>>();
        final deletingStarted = Completer<void>();
        when(() => repository.delete(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken'))).thenAnswer((_) {
          deletingStarted.complete();
          return deleted.future;
        });

        final deleting = sut.delete(tweet);
        await deletingStarted.future.timeout(const Duration(seconds: 1));
        expect((await sut.reloadTweetFeed()).isRight(), isTrue);
        deleted.complete(left(ServerFailure()));
        expect((await deleting).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets,
            unorderedEquals(secondSessionResponse.tweets));
      });

      test('failed delete restores only its tweet after another page loads',
          () async {
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: _SessionConfiguration(),
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        var pages = 0;
        when(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken:
                any(named: 'expectedToken'))).thenAnswer((_) async =>
            right(++pages == 1 ? firstSessionResponse : secondSessionResponse));
        await sut.fetchNewestTweet();
        final deleted = Completer<Either<Failure, ValidField>>();
        final deletingStarted = Completer<void>();
        when(() => repository.delete(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken'))).thenAnswer((_) {
          deletingStarted.complete();
          return deleted.future;
        });
        final tweet = firstSessionResponse.tweets.first as TweetEntity;
        final deleting = sut.delete(tweet);
        await deletingStarted.future.timeout(const Duration(seconds: 1));
        await sut.fetchNewestTweet();
        deleted.complete(left(ServerFailure()));
        expect((await deleting).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(
            timeline.last.tweets,
            containsAll([
              tweet,
              ...secondSessionResponse.tweets,
            ]));
      });

      test('create succeeding after reload does not enter the new filter',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(secondSessionResponse));
        final created = Completer<Either<Failure, TweetEntity>>();
        final createStarted = Completer<void>();
        when(() => repository.create(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken'))).thenAnswer((_) {
          createStarted.complete();
          return created.future;
        });

        final creating = sut.create('new post');
        await createStarted.future.timeout(const Duration(seconds: 1));
        expect((await sut.reloadTweetFeed()).isRight(), isTrue);
        created
            .complete(right(firstSessionResponse.tweets.first as TweetEntity));
        expect((await creating).isRight(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets,
            unorderedEquals(secondSessionResponse.tweets));
      });

      test('a report opened before an unannounced token switch cannot send',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final reportSession = await sut.captureReportSession();
        expect(reportSession, isNotNull);
        configuration.token = 'different-account';
        configuration.sessionRevision++;
        final tweet = firstSessionResponse.tweets.first as TweetEntity;

        expect(
            (await sut.report(tweet, 'reason', expectedSession: reportSession))
                .isLeft(),
            isTrue);
        verifyNever(() => repository.report(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
      });

      test('failed logout keeps old feed hidden until it is fetched again',
          () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('penhas/evidence');
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final storage = _FailedTokenDeleteStorage();
        final account = AppConfiguration(storage: storage);
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: ApiServerConfigure(appConfiguration: account),
        );
        final timeline = <FeedCache>[];
        final subscription = sut.tweetList().listen(timeline.add);
        addTearDown(subscription.cancel);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        final response = Completer<Either<Failure, ValidField>>();
        when(() => repository.delete(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        final tweet = firstSessionResponse.tweets.first as TweetEntity;

        final deleting = sut.delete(tweet);
        await untilCalled(() => repository.delete(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        final logout = account.logout();
        final logoutFailed = expectLater(logout, throwsStateError);
        await storage.deleting.future.timeout(const Duration(seconds: 1));
        response.complete(left(ServerFailure()));
        await Future<void>.delayed(Duration.zero);
        storage.allowFailure.complete();
        await logoutFailed;

        expect((await deleting).isLeft(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets, isEmpty);
        expect((await sut.fetchNewestTweet()).isRight(), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.last.tweets, contains(tweet));
      });

      test('reload rejects an earlier fetch after the filter is replaced',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final first = Completer<Either<Failure, TweetSessionEntity>>();
        final second = Completer<Either<Failure, TweetSessionEntity>>();
        var requests = 0;
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => ++requests == 1 ? first.future : second.future);
        final pending = sut.fetchNewestTweet();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        final reload = sut.reloadTweetFeed();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        first.complete(right(firstSessionResponse));

        expect((await pending).isLeft(), isTrue);
        second.complete(right(secondSessionResponse));
        final refreshed = await reload;
        expect(refreshed.isRight(), isTrue);
        refreshed.fold((_) => fail('expected a fresh feed'), (cache) {
          expect(cache.tweets, containsAll(secondSessionResponse.tweets));
          expect(
              cache.tweets, isNot(contains(firstSessionResponse.tweets.first)));
        });
      });
      test('reload does not call an accepted create a session failure',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final response = Completer<Either<Failure, TweetEntity>>();
        when(() => repository.create(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(secondSessionResponse));

        final pending = sut.create('hello');
        await untilCalled(() => repository.create(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        await sut.reloadTweetFeed();
        response
            .complete(right(firstSessionResponse.tweets.first as TweetEntity));

        expect((await pending).isRight(), isTrue);
      });
      test('dispose during asynchronous session check cannot update a stream',
          () async {
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
        );
        final response = Completer<Either<Failure, TweetEntity>>();
        when(() => repository.create(option: any(named: 'option')))
            .thenAnswer((_) => response.future);
        final pending = sut.create('hello');
        await untilCalled(
            () => repository.create(option: any(named: 'option')));

        response
            .complete(right(firstSessionResponse.tweets.first as TweetEntity));
        scheduleMicrotask(sut.dispose);

        expect((await pending).isLeft(), isTrue);
      });

      test('credential change before notification discards old like result',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        final response = Completer<Either<Failure, TweetEntity>>();
        when(() => repository.like(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);
        final current = firstSessionResponse.tweets.first as TweetEntity;
        final pending = sut.like(current);
        await untilCalled(() => repository.like(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        configuration.token = 'new-session';
        response.complete(right(current.copyWith(totalLikes: 1)));

        expect((await pending).isLeft(), isTrue);
      });
      test('report does not reach HTTP under a different account', () async {
        final configuration = _SessionConfiguration();
        configuration.onTokenRead = (read) {
          if (read == 1) configuration.token = 'new-session';
        };
        var sent = 0;
        final sut = FeedUseCases(
          repository: TweetRepository(
            apiProvider: ApiProvider(
              serverConfiguration: configuration,
              apiClient: MockClient((_) async {
                sent++;
                return http.Response('{"valid":true}', 200);
              }),
            ),
          ),
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final tweet = firstSessionResponse.tweets.first as TweetEntity;

        expect((await sut.report(tweet, 'private report')).isLeft(), isTrue);
        expect(sent, 0);
      });
      test('report dialog opened in one session cannot submit in the next',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(firstSessionResponse));
        await sut.fetchNewestTweet();
        final dialogSession = sut.sessionGeneration;
        final tweet = firstSessionResponse.tweets.first as TweetEntity;
        when(() => repository.report(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) async => right(const ValidField(message: 'ok')));
        configuration.logout();
        configuration.token = 'new-session';

        expect(
            (await sut.report(tweet, 'private report',
                    expectedGeneration: dialogSession))
                .isLeft(),
            isTrue);
        verifyNever(() => repository.report(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
      });

      test('disposed feed ignores a pending fetch instead of writing a stream',
          () async {
        final configuration = _SessionConfiguration();
        final sut = FeedUseCases(
          repository: repository,
          filterPreference: filterPreference,
          configuration: configuration,
        );
        final response = Completer<Either<Failure, TweetSessionEntity>>();
        when(() => repository.fetch(
                option: any(named: 'option'),
                expectedToken: any(named: 'expectedToken')))
            .thenAnswer((_) => response.future);

        final pending = sut.fetchNewestTweet();
        await untilCalled(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: any(named: 'expectedToken')));
        sut.dispose();
        response.complete(right(firstSessionResponse));

        expect((await pending).isLeft(), isTrue);
        expect((await sut.fetchNewestTweet()).isLeft(), isTrue);
        verify(() => repository.fetch(
            option: any(named: 'option'),
            expectedToken: 'old-session')).called(1);
      });

      test(
        'should get the newest tweets',
        () async {
          // arrange
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(firstSessionResponse));

          final Either<Failure, FeedCache> expected =
              right(FeedCache(tweets: firstSessionResponse.tweets));
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
          );
          // act
          final received = await sut.fetchNewestTweet();
          // assert
          expect(expected, received);
        },
      );
      test(
        'do pagination',
        () async {
          // arrange
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
            maxRows: maxRowsPerRequet,
          );
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(firstSessionResponse));
          final expected = right(
            FeedCache(
              tweets: [
                ...secondSessionResponse.tweets.reversed,
                ...firstSessionResponse.tweets
              ],
            ),
          );
          await sut.fetchNewestTweet();
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(secondSessionResponse));
          // act
          final received = await sut.fetchNewestTweet();
          // assert

          verify(
            () => repository.fetch(
              option: TweetRequestOption(
                rows: maxRowsPerRequet,
                after: (firstSessionResponse.tweets.first as TweetEntity).id,
              ),
            ),
          ).called(1);
          expect(expected, received);
        },
      );
      test(
        'do not update cache if has no more tweets',
        () async {
          // arrange
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
            maxRows: maxRowsPerRequet,
          );

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(firstSessionResponse));
          await sut.fetchNewestTweet();

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(secondSessionResponse));
          final expected = await sut.fetchNewestTweet();
          // act
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(thirdSessionResponse));
          final received = await sut.fetchNewestTweet();
          // assert
          expect(expected, received);
        },
      );
    });
    group('fetchOldestTweet()', () {
      late int maxRowsPerRequet;
      late TweetSessionEntity firstSessionResponse;
      late TweetSessionEntity secondSessionResponse;
      late TweetSessionEntity thirdSessionResponse;

      setUp(() {
        maxRowsPerRequet = 5;
        firstSessionResponse = TweetSessionEntity(
          nextPage: '_next_page_request_1_',
          hasMore: true,
          orderBy: TweetSessionOrder.latestFirst,
          tweets: [
            TweetEntity(
              id: 'id_4',
              userName: 'user_2',
              clientId: 2,
              createdAt: '2020-02-04 00:00:02',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 4',
              avatar: 'http://site.com/avatar_2.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
            TweetEntity(
              id: 'id_3',
              userName: 'user_1',
              clientId: 1,
              createdAt: '2020-02-03 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 3',
              avatar: 'http://site.com/avatar_1.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
          ],
        );
        secondSessionResponse = TweetSessionEntity(
          nextPage: '_next_page_request_2_',
          hasMore: true,
          orderBy: TweetSessionOrder.latestFirst,
          tweets: [
            TweetEntity(
              id: 'id_2',
              userName: 'user_1',
              clientId: 1,
              createdAt: '2020-01-02 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 2',
              avatar: 'http://site.com/avatar_1.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
            TweetEntity(
              id: 'id_1',
              userName: 'user_2',
              clientId: 2,
              createdAt: '2020-01-01 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 1',
              avatar: 'http://site.com/avatar_2.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
          ],
        );
        thirdSessionResponse = TweetSessionEntity(
          nextPage: '_next_page_request_3_',
          hasMore: true,
          orderBy: TweetSessionOrder.oldestFirst,
          tweets: [
            TweetEntity(
              id: 'id_1',
              userName: 'user_2',
              clientId: 2,
              createdAt: '2020-01-01 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 1',
              avatar: 'http://site.com/avatar_2.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
            TweetEntity(
              id: 'id_2',
              userName: 'user_1',
              clientId: 1,
              createdAt: '2020-01-02 00:00:01',
              totalReply: 0,
              totalLikes: 1,
              anonymous: false,
              content: 'content 2',
              avatar: 'http://site.com/avatar_1.png',
              meta: const TweetMeta(liked: false, owner: true),
              lastReply: const [],
              badges: [],
            ),
          ],
        );
      });
      test(
        'get the newest tweets for first time',
        () async {
          // arrange
          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(firstSessionResponse));

          final Either<Failure, FeedCache> expected =
              right(FeedCache(tweets: firstSessionResponse.tweets));
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
          );
          // act
          final received = await sut.fetchOldestTweet();
          // assert
          expect(expected, received);
        },
      );

      test(
        'do pagination with the oldest tweets',
        () async {
          // arrange
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
            maxRows: maxRowsPerRequet,
          );
          final expected = right(
            FeedCache(
              tweets: [
                ...firstSessionResponse.tweets,
                ...secondSessionResponse.tweets,
              ],
            ),
          );

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(firstSessionResponse));
          await sut.fetchNewestTweet();

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) async => right(secondSessionResponse));
          // act
          final received = await sut.fetchOldestTweet();
          // assert
          verifyInOrder([
            () => repository.fetch(
                  option: TweetRequestOption(
                    rows: maxRowsPerRequet,
                  ),
                ),
            () => repository.fetch(
                  option: TweetRequestOption(
                    rows: maxRowsPerRequet,
                    nextPageToken: '_next_page_request_1_',
                  ),
                ),
          ]);
          expect(expected, received);
        },
      );
      test(
        'do pagination sorted with the oldest tweets when received a TweetSessionOrder.oldestFirst. ',
        () async {
          // arrange
          final sut = FeedUseCases(
            repository: repository,
            filterPreference: filterPreference,
            maxRows: maxRowsPerRequet,
          );
          final expected = right(
            FeedCache(
              tweets: [
                ...firstSessionResponse.tweets,
                ...thirdSessionResponse.tweets.reversed,
              ],
            ),
          );

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) => Future.value(right(firstSessionResponse)));
          await sut.fetchOldestTweet();

          when(() => repository.fetch(option: any(named: 'option')))
              .thenAnswer((_) => Future.value(right(thirdSessionResponse)));
          // act
          final received = await sut.fetchOldestTweet();
          // assert
          verifyInOrder([
            () => repository.fetch(
                  option: TweetRequestOption(
                    rows: maxRowsPerRequet,
                  ),
                ),
            () => repository.fetch(
                  option: TweetRequestOption(
                    rows: maxRowsPerRequet,
                    nextPageToken: '_next_page_request_1_',
                  ),
                ),
          ]);

          expect(expected, received);
        },
      );
    });
  });
}
