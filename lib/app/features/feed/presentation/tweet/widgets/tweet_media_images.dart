import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../../../core/network/api_server_configure.dart';
import '../../../domain/entities/tweet_media_url.dart';

class _ImageRequest {
  final abort = Completer<void>();
  final canceled = StreamController<void>.broadcast();

  bool get isCanceled => abort.isCompleted;

  void cancel() {
    if (isCanceled) return;
    abort.complete();
    canceled.add(null);
  }
}

class TweetMediaImages extends StatefulWidget {
  const TweetMediaImages({
    super.key,
    required this.mediaUrls,
    required this.configuration,
    this.client,
  });

  final List<String> mediaUrls;
  final IApiServerConfigure configuration;
  final http.Client? client;

  @override
  State<TweetMediaImages> createState() => _TweetMediaImagesState();
}

class _TweetMediaImagesState extends State<TweetMediaImages> {
  static const _maxImageBytes = 8 * 1024 * 1024;
  static const _imageTimeout = Duration(seconds: 15);
  String? _sessionToken;
  final _images = <String, Future<Uint8List?>>{};
  final _requests = <String, _ImageRequest>{};
  Future<String?>? _token;

  void _abortRequests() {
    for (final request in _requests.values) {
      request.cancel();
    }
    _requests.clear();
  }

  @override
  void initState() {
    super.initState();
    if (widget.configuration is Listenable) {
      (widget.configuration as Listenable).addListener(_refreshSession);
    }
  }

  @override
  void didUpdateWidget(covariant TweetMediaImages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.configuration != widget.configuration) {
      _abortRequests();
      if (oldWidget.configuration is Listenable) {
        (oldWidget.configuration as Listenable).removeListener(_refreshSession);
      }
      if (widget.configuration is Listenable) {
        (widget.configuration as Listenable).addListener(_refreshSession);
      }
      _token = null;
      _sessionToken = null;
      _images.clear();
    }
    if (oldWidget.client != widget.client) {
      _abortRequests();
      _images.clear();
    }
  }

  void _refreshSession() {
    setState(() {
      _abortRequests();
      _token = null;
      _sessionToken = null;
      _images.clear();
    });
  }

  @override
  void dispose() {
    _abortRequests();
    if (widget.configuration is Listenable) {
      (widget.configuration as Listenable).removeListener(_refreshSession);
    }
    super.dispose();
  }

  void _discard(http.StreamedResponse response) {
    try {
      final cancellation = response.stream.listen((_) {}).cancel();
      unawaited(cancellation.catchError((Object _) {}));
    } catch (_) {
      // A response is already unusable; keep the media fallback visible.
    }
  }

  Future<Uint8List?> _readBody(
      http.StreamedResponse response, _ImageRequest request) async {
    final result = Completer<Uint8List?>();
    final bytes = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    void cancelBody() {
      try {
        final cancellation = subscription?.cancel();
        if (cancellation != null) {
          unawaited(cancellation.catchError((Object _) {}));
        }
      } catch (_) {
        // A canceled request must still release the loading indicator.
      }
    }

    final cancelListener = request.canceled.stream.listen((_) {
      if (!result.isCompleted) result.complete(null);
      cancelBody();
    });
    subscription = response.stream.listen(
      (chunk) {
        if (request.isCanceled ||
            bytes.length + chunk.length > _maxImageBytes) {
          request.cancel();
        } else {
          bytes.add(chunk);
        }
      },
      onDone: () {
        if (!result.isCompleted) {
          result.complete(request.isCanceled ? null : bytes.takeBytes());
        }
      },
      onError: (Object _, StackTrace __) {
        if (!result.isCompleted) result.complete(null);
        request.cancel();
        cancelBody();
      },
    );
    if (result.isCompleted) cancelBody();
    try {
      return await result.future;
    } finally {
      unawaited(cancelListener.cancel().catchError((Object _) {}));
    }
  }

  Future<Uint8List?> _load(String url, String token) async {
    final borrowedClient = widget.client;
    final client = borrowedClient ?? http.Client();
    final active = _ImageRequest();
    _requests[url] = active;
    final timeout = Timer(_imageTimeout, active.cancel);
    Future<http.StreamedResponse>? pending;
    var receivedResponse = false;
    try {
      final request = http.AbortableRequest('GET', Uri.parse(url),
          abortTrigger: active.abort.future)
        ..followRedirects = false
        ..headers['X-Api-Key'] = token;
      pending = client.send(request);
      final response = await Future.any<http.StreamedResponse>([
        pending,
        active.abort.future
            .then((_) => throw TimeoutException('Image canceled')),
      ]);
      receivedResponse = true;
      if (active.isCanceled ||
          response.statusCode != 200 ||
          (response.contentLength != null &&
              response.contentLength! > _maxImageBytes)) {
        _discard(response);
        return null;
      }
      return await _readBody(response, active);
    } catch (_) {
      if (!receivedResponse && pending != null) {
        unawaited(pending.then<void>(
          _discard,
          onError: (Object _, StackTrace __) {},
        ));
      }
      return null;
    } finally {
      timeout.cancel();
      if (identical(_requests[url], active)) _requests.remove(url);
      active.cancel();
      unawaited(active.canceled.close());
      if (borrowedClient == null) client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final configuration = widget.configuration;
    final base = configuration.baseUri;
    final trusted = widget.mediaUrls
        .map((url) {
          final uri = parseSignedSdMediaUrl(url);
          if (uri == null) return null;
          // Always request signed media from the configured API, never the URL's host.
          return base
              .replace(path: uri.path, query: uri.query, fragment: null)
              .toString();
        })
        .whereType<String>()
        .toList();
    for (final url
        in _images.keys.where((url) => !trusted.contains(url)).toList()) {
      final request = _requests.remove(url);
      request?.cancel();
      _images.remove(url);
    }
    if (trusted.isEmpty) return const SizedBox.shrink();

    return FutureBuilder<String?>(
      future: _token ??= configuration is IStrictApiTokenReader
          ? (configuration as IStrictApiTokenReader).verifiedApiToken
          : configuration.apiToken,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            snapshot.hasError) {
          _token = null;
        }
        final token = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        if (_sessionToken != token) {
          _sessionToken = token;
          _abortRequests();
          _images.clear();
        }
        return Column(
          children: [
            for (final url in trusted)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    height: 160,
                    width: double.infinity,
                    child: token == null || token.isEmpty
                        ? null
                        : FutureBuilder<Uint8List?>(
                            future: _images.putIfAbsent(
                                url, () => _load(url, token)),
                            builder: (context, image) {
                              if (image.connectionState !=
                                  ConnectionState.done) {
                                return const SizedBox.shrink();
                              }
                              final bytes = image.data;
                              if (bytes == null) {
                                return const Center(
                                    child: Text('Imagem indisponível'));
                              }
                              return Image.memory(
                                bytes,
                                fit: BoxFit.contain,
                                semanticLabel: 'Imagem da publicação',
                                errorBuilder: (_, __, ___) => const Center(
                                    child: Text('Imagem indisponível')),
                              );
                            },
                          ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
