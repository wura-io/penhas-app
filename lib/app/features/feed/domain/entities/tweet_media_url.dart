Uri? parseSignedSdMediaUrl(String url) {
  try {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        (uri.path != '/media-download/' && uri.path != '/media-download') ||
        uri.queryParameters['q'] != 'sd' ||
        (uri.queryParameters['m']?.isEmpty ?? true) ||
        (uri.queryParameters['h']?.isEmpty ?? true)) {
      return null;
    }
    return uri;
  } on FormatException {
    return null;
  }
}
