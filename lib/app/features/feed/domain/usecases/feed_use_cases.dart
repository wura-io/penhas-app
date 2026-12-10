import 'dart:async';

import 'package:collection/collection.dart';
import 'package:dartz/dartz.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

import '../../../../core/entities/valid_fiel.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/extension/list.dart';
import '../../../../core/managers/app_configuration.dart' show ISessionRevision;
import '../../../../core/network/api_server_configure.dart';
import '../entities/tweet_engage_request_option.dart';
import '../entities/tweet_entity.dart';
import '../entities/tweet_request_option.dart';
import '../entities/tweet_session_entity.dart';
import '../error/tweet_removed_error.dart';
import '../repositories/i_tweet_repositories.dart';
import 'tweet_filter_preference.dart';

typedef _TweetDetail = Map<String, List<TweetEntity>>;

@immutable
class FeedCache extends Equatable {
  const FeedCache({required this.tweets});

  final List<TweetTiles> tweets;

  @override
  List<Object?> get props => [tweets];

  @override
  bool get stringify => true;
}

class ReportSession {
  const ReportSession._(this._generation, this._revision, this._credential);

  final int _generation;
  final int? _revision;
  final String? _credential;
}

class FeedUseCases {
  FeedUseCases({
    required ITweetRepository repository,
    required TweetFilterPreference filterPreference,
    IApiServerConfigure? configuration,
    int maxRows = 100,
  })  : _repository = repository,
        _filterPreference = filterPreference,
        _configuration = configuration,
        _maxRowsPerRequest = maxRows {
    if (configuration is Listenable) {
      (configuration as Listenable).addListener(_invalidateSession);
    }
  }

  final ITweetRepository _repository;
  final TweetFilterPreference _filterPreference;
  final IApiServerConfigure? _configuration;
  final int _maxRowsPerRequest;
  String? _nextPage;
  int _sessionGeneration = 0;
  int _feedGeneration = 0;
  String? _cacheCredential;
  bool _cacheCredentialKnown = false;
  bool _disposed = false;
  int get sessionGeneration => _sessionGeneration;

  List<TweetTiles> _tweetCacheFetch = [];
  final _TweetDetail _tweetReplyMap = {};
  final _pendingDeleteRollbacks = <({
    int session,
    int? revision,
    String? credential,
    void Function() restore,
  })>[];

  final StreamController<FeedCache> _tweetListStreamCtrl = BehaviorSubject();

  final StreamController<_TweetDetail> _tweetDetailsStreamCtrl =
      BehaviorSubject();

  void _invalidateSession() {
    if (_disposed) return;
    ++_sessionGeneration;
    ++_feedGeneration;
    _nextPage = null;
    _cacheCredential = null;
    _cacheCredentialKnown = false;
    _tweetCacheFetch = [];
    _tweetReplyMap.clear();
    _pendingDeleteRollbacks.clear();
    _updateStream();
    _tweetDetailsStreamCtrl.add(_tweetReplyMap);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_sessionGeneration;
    final configuration = _configuration;
    if (configuration is Listenable) {
      (configuration as Listenable).removeListener(_invalidateSession);
    }
    _tweetListStreamCtrl.close();
    _tweetDetailsStreamCtrl.close();
  }

  Future<(bool, String?)> _readCredential() async {
    try {
      final configuration = _configuration!;
      final tracked = configuration is ISessionRevision
          ? configuration as ISessionRevision
          : null;
      final revision = tracked?.sessionRevision;
      if (tracked?.sessionTransitionPending == true) {
        return (false, null);
      }
      final credential = await (configuration is IStrictApiTokenReader
          ? (configuration as IStrictApiTokenReader).verifiedApiToken
          : configuration.apiToken);
      if (tracked != null &&
          (tracked.sessionTransitionPending ||
              tracked.sessionRevision != revision)) {
        return (false, null);
      }
      return (true, credential);
    } catch (_) {
      return (false, null);
    }
  }

  bool _claimCredential(String? credential) {
    if (_cacheCredentialKnown && credential != _cacheCredential) {
      _invalidateSession();
      return false;
    }
    _cacheCredential = credential;
    _cacheCredentialKnown = true;
    final revisionSource = _configuration;
    final currentRevision = revisionSource is ISessionRevision
        ? (revisionSource as ISessionRevision).sessionRevision
        : null;
    final pending = List.of(_pendingDeleteRollbacks);
    _pendingDeleteRollbacks.clear();
    for (final rollback in pending) {
      if (rollback.session == _sessionGeneration &&
          rollback.revision == currentRevision &&
          rollback.credential == credential) {
        rollback.restore();
      }
    }
    return true;
  }

  Future<bool> _sameSession(int generation, String? credential) async {
    if (_disposed || generation != _sessionGeneration) return false;
    if (_configuration == null) return true;
    final (readable, current) = await _readCredential();
    if (_disposed || generation != _sessionGeneration) return false;
    if (!readable) return false;
    if (credential != current) {
      _invalidateSession();
      return false;
    }
    return true;
  }

  Stream<FeedCache> tweetList() => _tweetListStreamCtrl.stream;

  Stream<Either<Failure, FeedCache>> tweetDetail(String id) {
    _tweetReplyMap.putIfAbsent(id, () {
      final tweet = _findInTweetsCache(id);
      return [if (tweet != null) tweet];
    });

    return _tweetDetailsStreamCtrl.stream
        .doOnCancel(() => _tweetReplyMap.remove(id))
        .map<Either<Failure, FeedCache>>(
          (cache) => cache.containsKey(id)
              ? right(FeedCache(tweets: cache[id]!.sublist(0)))
              : left(TweetRemovedError()),
        )
        .distinct();
  }

  Future<Either<Failure, FeedCache>> fetchNewestTweet() async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final feed = _feedGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final request = _newestRequestOption();
    final result = await (_configuration == null
        ? _repository.fetch(option: request)
        : _repository.fetch(option: request, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        feed != _feedGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map(_prependFetchCache);
  }

  Future<Either<Failure, FeedCache>> fetchOldestTweet() async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final feed = _feedGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final request = _oldestRequestOption();
    final result = await (_configuration == null
        ? _repository.fetch(option: request)
        : _repository.fetch(option: request, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        feed != _feedGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map(_appendFetchCache);
  }

  Future<Either<Failure, FeedCache>> reloadTweetFeed() async {
    if (_disposed) return left(ServerSideSessionFailed());
    ++_feedGeneration;
    _nextPage = null;
    _tweetListStreamCtrl.add(FeedCache(tweets: _tweetCacheFetch = []));
    return fetchNewestTweet();
  }

  Future<Either<Failure, FeedCache>> fetchTweetDetail(String tweetId) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final option = _buildTweetDetailRequest(tweetId);
    final result = await (_configuration == null
        ? _repository.fetch(option: option)
        : _repository.fetch(option: option, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map(
      (session) => _buildTweetDetail(session, tweetId),
    );
  }

  Future<Either<Failure, FeedCache>> fetchNewestTweetDetail(String tweetId) =>
      fetchTweetDetail(tweetId);

  Future<Either<Failure, FeedCache>> create(String content) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final feed = _feedGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final option = TweetCreateRequestOption(message: content);
    final result = await (_configuration == null
        ? _repository.create(option: option)
        : _repository.create(option: option, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map((tweet) {
      if (feed == _feedGeneration) {
        _insertCreatedTweetIntoCache(tweet);
        _tweetListStreamCtrl.add(FeedCache(tweets: _tweetCacheFetch));
      }
      return FeedCache(tweets: _tweetCacheFetch);
    });
  }

  Future<Either<Failure, FeedCache>> delete(TweetEntity tweet) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final previousTweetCacheFetch = _tweetCacheFetch.toList();
    final previousTweetReplyMap = _tweetReplyMap.map(
      (key, value) => MapEntry(key, value.toList()),
    );
    final removedFromFeed = _feedGeneration;
    final revisionSource = _configuration;
    final revision = revisionSource is ISessionRevision
        ? (revisionSource as ISessionRevision).sessionRevision
        : null;

    void restoreOptimisticRemoval() {
      if (_feedGeneration != removedFromFeed) return;
      final oldIndex = previousTweetCacheFetch
          .indexWhere((item) => item is TweetEntity && item.id == tweet.id);
      if (oldIndex >= 0 &&
          !_tweetCacheFetch
              .whereType<TweetEntity>()
              .any((item) => item.id == tweet.id)) {
        final followingIds = previousTweetCacheFetch
            .skip(oldIndex + 1)
            .whereType<TweetEntity>()
            .map((item) => item.id)
            .toSet();
        final next = _tweetCacheFetch.indexWhere(
            (item) => item is TweetEntity && followingIds.contains(item.id));
        _tweetCacheFetch.insert(next < 0 ? _tweetCacheFetch.length : next,
            previousTweetCacheFetch[oldIndex]);
        _updateStream();
      }
      if (tweet.parentId == null) {
        final previous = previousTweetReplyMap[tweet.id];
        if (previous != null && !_tweetReplyMap.containsKey(tweet.id)) {
          _tweetReplyMap[tweet.id] = previous;
          _tweetDetailsStreamCtrl.add(_tweetReplyMap);
        }
      } else {
        final previous = previousTweetCacheFetch
            .whereType<TweetEntity>()
            .firstWhereOrNull((item) => item.id == tweet.parentId);
        final parent = _tweetCacheFetch
            .whereType<TweetEntity>()
            .firstWhereOrNull((item) => item.id == tweet.parentId);
        final reply =
            previous?.lastReply.firstWhereOrNull((item) => item.id == tweet.id);
        if (parent != null &&
            reply != null &&
            !parent.lastReply.any((item) => item.id == tweet.id)) {
          _updateInFeedCache(parent.copyWith(
            totalReply: parent.totalReply + 1,
            lastReply: [...parent.lastReply, reply],
          ));
        }
        final replies = _tweetReplyMap[tweet.parentId];
        final oldReplyIndex = previousTweetReplyMap[tweet.parentId]
                ?.indexWhere((item) => item.id == tweet.id) ??
            -1;
        if (replies != null &&
            oldReplyIndex >= 0 &&
            !replies.any((item) => item.id == tweet.id)) {
          final index =
              oldReplyIndex > replies.length ? replies.length : oldReplyIndex;
          replies.insert(index, tweet);
          if (replies.first.id == tweet.parentId) {
            replies[0] = replies.first
                .copyWith(totalReply: replies.first.totalReply + 1);
          }
          _tweetDetailsStreamCtrl.add(_tweetReplyMap);
        }
      }
    }

    _removeFromCache(tweet);
    _updateStream();

    final option = TweetEngageRequestOption(tweetId: tweet.id, message: '');
    final result = await (_configuration == null
        ? _repository.delete(option: option)
        : _repository.delete(option: option, expectedToken: credential ?? ''));

    var same = await _sameSession(session, credential);
    if (!same &&
        result.isLeft() &&
        _configuration != null &&
        !_disposed &&
        session == _sessionGeneration) {
      final configuration = _configuration;
      if (configuration is ApiServerConfigure &&
          configuration.sessionTransitionPending) {
        await configuration.waitForSessionTransition();
      }
      final (readable, current) = await _readCredential();
      if (readable && current != credential && session == _sessionGeneration) {
        _invalidateSession();
      }
      if (!readable &&
          session == _sessionGeneration &&
          (revisionSource is! ISessionRevision ||
              (revisionSource as ISessionRevision).sessionRevision ==
                  revision)) {
        _pendingDeleteRollbacks.add((
          session: session,
          revision: revision,
          credential: credential,
          restore: restoreOptimisticRemoval,
        ));
      }
      same = readable && current == credential;
    }
    if (!same || session != _sessionGeneration || _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.fold(
      (failure) {
        restoreOptimisticRemoval();
        return left(failure);
      },
      (_) {
        _tweetListStreamCtrl.add(FeedCache(tweets: _tweetCacheFetch));
        return right(FeedCache(tweets: _tweetCacheFetch));
      },
    );
  }

  Future<Either<Failure, FeedCache>> like(TweetEntity tweet) async {
    final option = TweetEngageRequestOption(tweetId: tweet.id, message: '');
    return _processTweetFavorite(option);
  }

  Future<Either<Failure, FeedCache>> unlike(TweetEntity tweet) async {
    final option = TweetEngageRequestOption(
      tweetId: tweet.id,
      dislike: true,
      message: '',
    );
    return _processTweetFavorite(option);
  }

  Future<Either<Failure, FeedCache>> _processTweetFavorite(
    TweetEngageRequestOption option,
  ) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final result = await (_configuration == null
        ? _repository.like(option: option)
        : _repository.like(option: option, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map((tweet) {
      _replaceInCache(tweet);
      return FeedCache(tweets: _tweetCacheFetch);
    });
  }

  Future<Either<Failure, TweetEntity>> reply({
    required TweetEntity mainTweet,
    required String comment,
  }) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final session = _sessionGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final option = TweetEngageRequestOption(
      tweetId: mainTweet.id,
      message: comment,
    );

    final result = await (_configuration == null
        ? _repository.reply(option: option)
        : _repository.reply(option: option, expectedToken: credential ?? ''));

    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result.map(
      (repliedTweet) {
        _updateRepliedTweetIntoCache(mainTweet, repliedTweet);
        return repliedTweet;
      },
    );
  }

  Future<Either<Failure, ValidField>> report(TweetEntity tweet, String reason,
      {int? expectedGeneration, ReportSession? expectedSession}) async {
    if (_disposed) return left(ServerSideSessionFailed());
    final tracked = _configuration;
    final revisionSource =
        tracked is ISessionRevision ? tracked as ISessionRevision : null;
    final revision = revisionSource?.sessionRevision;
    if (expectedSession != null &&
        (expectedSession._generation != _sessionGeneration ||
            expectedSession._revision != revision)) {
      return left(ServerSideSessionFailed());
    }
    if (expectedGeneration != null &&
        expectedGeneration != _sessionGeneration) {
      return left(ServerSideSessionFailed());
    }
    final session = _sessionGeneration;
    final (readable, credential) =
        _configuration == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        (expectedSession != null &&
            (expectedSession._credential != credential ||
                (revisionSource != null &&
                    revisionSource.sessionRevision !=
                        expectedSession._revision))) ||
        !_claimCredential(credential)) {
      return left(ServerSideSessionFailed());
    }
    final option = TweetEngageRequestOption(tweetId: tweet.id, message: reason);
    final result = await (_configuration == null
        ? _repository.report(option: option)
        : _repository.report(option: option, expectedToken: credential ?? ''));
    if (!await _sameSession(session, credential) ||
        session != _sessionGeneration ||
        _disposed) {
      return left(ServerSideSessionFailed());
    }
    return result;
  }

  Future<ReportSession?> captureReportSession() async {
    if (_disposed) return null;
    final session = _sessionGeneration;
    final tracked = _configuration;
    final revisionSource =
        tracked is ISessionRevision ? tracked as ISessionRevision : null;
    final revision = revisionSource?.sessionRevision;
    final (readable, credential) =
        tracked == null ? (true, null) : await _readCredential();
    if (!readable ||
        _disposed ||
        session != _sessionGeneration ||
        (revisionSource != null &&
            revision != revisionSource.sessionRevision) ||
        (_cacheCredentialKnown && _cacheCredential != credential)) {
      return null;
    }
    return ReportSession._(session, revision, credential);
  }

  String? _getTags() {
    final List<String> tags = _filterPreference.getTags();
    return tags.isEmpty ? null : tags.join(',');
  }

  String? _getCategory() {
    final List<String> category = _filterPreference.categories;
    return category.isEmpty ? null : category.join(',');
  }

  TweetRequestOption _newestRequestOption() {
    final firstValid = _tweetCacheFetch.firstWhereOrNull(
      (e) => e is TweetEntity,
    ) as TweetEntity?;

    return TweetRequestOption(
      rows: _maxRowsPerRequest,
      category: _getCategory(),
      tags: _getTags(),
      after: firstValid == null && _tweetCacheFetch.isNotEmpty
          ? '000000T0000000000'
          : firstValid?.id,
    );
  }

  TweetRequestOption _oldestRequestOption() {
    final lastValid = _tweetCacheFetch.lastWhereOrNull(
      (e) => e is TweetEntity,
    ) as TweetEntity?;

    return TweetRequestOption(
      rows: _maxRowsPerRequest,
      before: _nextPage == null ? lastValid?.id : null,
      nextPageToken: _nextPage,
      category: _getCategory(),
      tags: _getTags(),
    );
  }

  FeedCache _prependFetchCache(TweetSessionEntity session) {
    if (_nextPage == null || _nextPage!.isEmpty) {
      _nextPage = session.nextPage;
    }

    if (session.tweets.isNotEmpty) {
      if (session.orderBy == TweetSessionOrder.latestFirst) {
        _tweetCacheFetch.insertAll(0, session.tweets);
      } else {
        _tweetCacheFetch.insertAll(0, session.tweets.reversed);
      }
    }

    _updateStream();
    return FeedCache(tweets: _tweetCacheFetch);
  }

  FeedCache _appendFetchCache(TweetSessionEntity session) {
    _nextPage = session.nextPage;
    if (session.tweets.isNotEmpty) {
      if (session.orderBy == TweetSessionOrder.latestFirst) {
        _tweetCacheFetch.addAll(session.tweets);
      } else {
        _tweetCacheFetch.addAll(session.tweets.reversed);
      }
    }

    _updateStream();
    return FeedCache(tweets: _tweetCacheFetch);
  }

  FeedCache _insertCreatedTweetIntoCache(TweetEntity tweet) {
    _tweetCacheFetch.insertAll(0, [tweet]);
    _updateStream();
    return FeedCache(tweets: _tweetCacheFetch);
  }

  void _updateRepliedTweetIntoCache(
    TweetEntity mainTweet,
    TweetEntity repliedTweet,
  ) {
    final parent = _findInTweetsCache(mainTweet.id);
    if (parent == null ||
        parent.lastReply.any((item) => item.id == repliedTweet.id)) {
      return;
    }
    final replies = _tweetReplyMap[mainTweet.id];
    if (replies != null && !replies.any((item) => item.id == repliedTweet.id)) {
      replies.add(repliedTweet);
    }
    _replaceInCache(
      parent.copyWith(
        totalReply: parent.totalReply + 1,
        lastReply: [repliedTweet],
      ),
    );
  }

  void _updateStream() =>
      _tweetListStreamCtrl.add(FeedCache(tweets: _tweetCacheFetch));

  TweetRequestOption _buildTweetDetailRequest(String tweetId) {
    final afterTweetId = _tweetReplyMap[tweetId]?.lastOrNull?.id ?? tweetId;

    return TweetRequestOption(
      after: afterTweetId,
      parent: tweetId,
      rows: _maxRowsPerRequest,
    );
  }

  FeedCache _buildTweetDetail(TweetSessionEntity session, String tweetId) {
    final parent = session.parent as TweetEntity?;
    if (parent != null) {
      _replaceInCache(parent);
    }
    _tweetReplyMap[tweetId] ??= [if (parent != null) parent];

    final filteredResponse = session.tweets.whereType<TweetEntity>().toList();

    if (filteredResponse.isNotEmpty) {
      if (session.orderBy == TweetSessionOrder.latestFirst) {
        _tweetReplyMap[tweetId]!.addAll(filteredResponse.reversed);
      } else {
        _tweetReplyMap[tweetId]!.addAll(filteredResponse);
      }
    }

    _tweetDetailsStreamCtrl.add(_tweetReplyMap);

    return FeedCache(tweets: _tweetReplyMap[tweetId]!);
  }

  void _replaceInCache(TweetEntity tweet) {
    _updateInFeedCache(tweet);
    _updateInLastReply(tweet);
    _updateInReplyMap(tweet);
  }

  TweetEntity _mergeCachedMedia(TweetEntity incoming, TweetEntity cached) {
    final detail = _tweetReplyMap[incoming.parentId]
        ?.firstWhereOrNull((item) => item.id == incoming.id);
    final source = incoming.mediaIsComplete || incoming.mediaUrls.isNotEmpty
        ? incoming
        : cached.mediaIsComplete || cached.mediaUrls.isNotEmpty
            ? cached
            : detail ?? incoming;
    return incoming.copyWith(
      mediaUrls: source.mediaUrls,
      mediaIsComplete: source.mediaIsComplete,
      lastReply: incoming.lastReply.isEmpty
          ? incoming.totalReply == 0
              ? const []
              : cached.lastReply
          : incoming.lastReply.map((reply) {
              final previous = cached.lastReply
                      .firstWhereOrNull((item) => item.id == reply.id) ??
                  _tweetReplyMap[incoming.id]
                      ?.firstWhereOrNull((item) => item.id == reply.id);
              return previous == null
                  ? reply
                  : _mergeCachedMedia(reply, previous);
            }).toList(),
    );
  }

  void _removeFromCache(TweetEntity tweet) {
    _removeFromFeedCache(tweet);
    _removeFromLastReply(tweet);
    _removeFromReplyMap(tweet);
  }

  void _updateInFeedCache(TweetEntity tweet) {
    if (tweet.parentId != null) return;

    final isUpdated = _tweetCacheFetch.updateFirstWhere(
      (item) => item is TweetEntity && item.id == tweet.id,
      (item) => _mergeCachedMedia(tweet, item as TweetEntity),
    );

    if (isUpdated) _updateStream();
  }

  void _removeFromFeedCache(TweetEntity tweet) {
    if (tweet.parentId != null) return;

    final isUpdated = _tweetCacheFetch.removeFirstWhere(
      (item) => item is TweetEntity && item.id == tweet.id,
    );

    if (isUpdated) _updateStream();
  }

  void _updateInLastReply(TweetEntity tweet) {
    if (tweet.parentId == null) return;

    final isUpdated = _tweetCacheFetch.updateFirstWhere(
      (item) =>
          item is TweetEntity &&
          item.lastReply.firstWhereOrNull((r) => r.id == tweet.id) != null,
      (item) => (item as TweetEntity).copyWith(
        lastReply: item.lastReply
            .map((e) => e.id == tweet.id ? _mergeCachedMedia(tweet, e) : e)
            .toList(),
      ),
    );

    if (isUpdated) _updateStream();
  }

  void _removeFromLastReply(TweetEntity tweet) {
    if (tweet.parentId == null) return;

    final isUpdated = _tweetCacheFetch.updateFirstWhere(
      (item) =>
          item is TweetEntity &&
          item.lastReply.firstWhereOrNull((r) => r.id == tweet.id) != null,
      (item) => (item as TweetEntity).copyWith(
        totalReply: item.totalReply - 1,
        lastReply: item.lastReply.whereNot((e) => e.id == tweet.id).toList(),
      ),
    );

    if (isUpdated) _updateStream();
  }

  void _updateInReplyMap(TweetEntity tweet) {
    if (!_tweetReplyMap.containsKey(tweet.id) &&
        !_tweetReplyMap.containsKey(tweet.parentId)) {
      return;
    }

    var isUpdated = _tweetReplyMap.entries.fold<bool>(
      false,
      (previous, current) =>
          current.value.updateFirstWhere(
            (item) => item.id == tweet.id,
            (item) => _mergeCachedMedia(tweet, item),
          ) ||
          previous,
    );
    final replies = _tweetReplyMap[tweet.id];
    if (tweet.parentId == null &&
        tweet.totalReply == 0 &&
        replies != null &&
        replies.isNotEmpty &&
        replies.first.id == tweet.id &&
        replies.length > 1) {
      replies.removeRange(1, replies.length);
      isUpdated = true;
    }

    if (isUpdated) _tweetDetailsStreamCtrl.add(_tweetReplyMap);
  }

  void _removeFromReplyMap(TweetEntity tweet) {
    var isUpdated = false;
    if (_tweetReplyMap.containsKey(tweet.parentId)) {
      isUpdated = _tweetReplyMap[tweet.parentId]!.removeFirstWhere(
        (item) => item.id == tweet.id,
      );

      var parent = _tweetReplyMap[tweet.parentId]!.first;
      if (parent.id == tweet.parentId) {
        parent = parent.copyWith(totalReply: parent.totalReply - 1);
        _replaceInCache(parent);
      }
    }

    if (_tweetReplyMap.containsKey(tweet.id)) {
      _tweetReplyMap.remove(tweet.id);
      isUpdated = true;
    }

    if (isUpdated) _tweetDetailsStreamCtrl.add(_tweetReplyMap);
  }

  TweetEntity? _findInTweetsCache(String id) {
    return _tweetCacheFetch
            .whereType<TweetEntity>()
            .firstWhereOrNull((e) => e.id == id) ??
        _tweetReplyMap.values
            .expand((e) => e)
            .firstWhereOrNull((e) => e.id == id);
  }
}
