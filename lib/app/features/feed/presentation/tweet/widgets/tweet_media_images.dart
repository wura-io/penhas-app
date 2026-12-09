import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../../../core/network/api_server_configure.dart';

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
  final _requests = <String, Completer<void>>{};
  Future<String?>? _token;

  void _abortRequests() {
    for (final request in _requests.values) {
      if (!request.isCompleted) request.complete();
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

  Future<Uint8List?> _load(String url, String token) async {
    final borrowedClient = widget.client;
    final client = borrowedClient ?? http.Client();
    final abort = Completer<void>();
    _requests[url] = abort;
    final timeout = Timer(_imageTimeout, () {
      if (!abort.isCompleted) abort.complete();
    });
    try {
      final request = http.AbortableRequest('GET', Uri.parse(url),
          abortTrigger: abort.future)
        ..followRedirects = false
        ..headers['X-Api-Key'] = token;
      final response = await client.send(request).timeout(_imageTimeout);
      if (response.statusCode != 200 ||
          (response.contentLength != null &&
              response.contentLength! > _maxImageBytes)) {
        unawaited(response.stream.listen((_) {}).cancel());
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (abort.isCompleted || bytes.length + chunk.length > _maxImageBytes) {
          if (!abort.isCompleted) abort.complete();
          return null;
        }
        bytes.add(chunk);
      }
      return abort.isCompleted ? null : bytes.takeBytes();
    } catch (_) {
      return null;
    } finally {
      timeout.cancel();
      if (identical(_requests[url], abort)) _requests.remove(url);
      if (borrowedClient == null) client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final configuration = widget.configuration;
    final base = configuration.baseUri;
    final trusted = widget.mediaUrls
        .map((url) {
          final uri = Uri.tryParse(url);
          if (uri == null) return null;
          try {
            if (uri.userInfo.isNotEmpty ||
                (uri.scheme != 'http' && uri.scheme != 'https') ||
                (uri.path != '/media-download/' &&
                    uri.path != '/media-download') ||
                uri.queryParameters['q'] != 'sd' ||
                (uri.queryParameters['m']?.isEmpty ?? true) ||
                (uri.queryParameters['h']?.isEmpty ?? true)) {
              return null;
            }
          } on FormatException {
            return null;
          }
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
      if (request != null && !request.isCompleted) request.complete();
      _images.remove(url);
    }
    if (trusted.isEmpty) return const SizedBox.shrink();

    return FutureBuilder<String?>(
      future: _token ??= configuration.apiToken,
      builder: (context, snapshot) {
        if (snapshot.hasError) _token = null;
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
