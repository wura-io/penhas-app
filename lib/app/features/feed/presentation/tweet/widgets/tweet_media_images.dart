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
  String? _sessionToken;
  final _images = <String, Future<Uint8List?>>{};
  Future<String?>? _token;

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
  }

  void _refreshSession() {
    setState(() {
      _token = null;
      _sessionToken = null;
      _images.clear();
    });
  }

  @override
  void dispose() {
    if (widget.configuration is Listenable) {
      (widget.configuration as Listenable).removeListener(_refreshSession);
    }
    super.dispose();
  }

  Future<Uint8List?> _load(String url, String token) async {
    final client = widget.client ?? http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url))
        ..followRedirects = false
        ..headers['X-Api-Key'] = token;
      final response = await client.send(request);
      if (response.statusCode != 200) return null;
      return Uint8List.fromList(await response.stream.toBytes());
    } catch (_) {
      return null;
    } finally {
      if (widget.client == null) client.close();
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
    if (trusted.isEmpty) return const SizedBox.shrink();

    return FutureBuilder<String?>(
      future: _token ??= configuration.apiToken,
      builder: (context, snapshot) {
        final token = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        if (_sessionToken != token) {
          _sessionToken = token;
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
