import 'package:flutter/material.dart';

import '../../../../../core/network/api_server_configure.dart';

class TweetMediaImages extends StatelessWidget {
  const TweetMediaImages({
    super.key,
    required this.mediaUrls,
    required this.configuration,
  });

  final List<String> mediaUrls;
  final IApiServerConfigure configuration;

  @override
  Widget build(BuildContext context) {
    final base = configuration.baseUri;
    final trusted = mediaUrls
        .map((url) {
          final uri = Uri.tryParse(url);
          if (uri == null ||
              uri.userInfo.isNotEmpty ||
              (uri.scheme != 'http' && uri.scheme != 'https') ||
              (uri.path != '/media-download/' &&
                  uri.path != '/media-download') ||
              uri.queryParameters['q'] != 'sd' ||
              (uri.queryParameters['m']?.isEmpty ?? true) ||
              (uri.queryParameters['h']?.isEmpty ?? true)) {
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
      future: configuration.apiToken,
      builder: (context, snapshot) {
        final token = snapshot.data;
        if (token == null || token.isEmpty) return const SizedBox.shrink();
        return Column(
          children: [
            for (final url in trusted)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    url,
                    width: double.infinity,
                    height: 160,
                    fit: BoxFit.cover,
                    headers: {'X-Api-Key': token},
                    semanticLabel: 'Imagem da publicação',
                    errorBuilder: (_, __, ___) => const SizedBox(
                      height: 160,
                      child: Center(child: Text('Imagem indisponível')),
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
