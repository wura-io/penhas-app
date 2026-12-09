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
    final trusted = mediaUrls.where((url) {
      final uri = Uri.tryParse(url);
      return uri != null &&
          uri.userInfo.isEmpty &&
          uri.scheme == base.scheme &&
          uri.host == base.host &&
          uri.port == base.port &&
          (uri.path == '/media-download/' || uri.path == '/media-download') &&
          uri.queryParameters['q'] == 'sd' &&
          (uri.queryParameters['m']?.isNotEmpty ?? false) &&
          (uri.queryParameters['h']?.isNotEmpty ?? false);
    }).toList();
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
