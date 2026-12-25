/// Defaults to https:// when the input omits a scheme (e.g. "panel.example.com").
String normalizePanelUrl(String raw) {
  var url = raw.trim();
  // A scheme with missing or doubled slashes ("https:/host", "https:///host")
  // has no "://" and would otherwise be prefixed again into an unusable URL.
  url = url.replaceFirstMapped(
    RegExp(r'^(https?):/+(?!/)', caseSensitive: false),
    (match) => '${match.group(1)!}://',
  );
  // A link pasted from a browser can carry a query or a fragment. Strip it
  // before scheme detection, so a '://' inside it can't masquerade as a
  // scheme ('panel.example.com?next=https://other' is a scheme-less host),
  // and so the API path can't end up inside the query ('https://host?x' +
  // '/api/client' parses as one query, hitting the panel root).
  final queryOrFragment = url.indexOf(RegExp(r'[?#]'));
  if (queryOrFragment >= 0) url = url.substring(0, queryOrFragment);
  if (!url.contains('://')) {
    // Plain host, or protocol-relative ("//host") — strip any leading slashes
    // so the prefix can't end up with an empty host.
    url = 'https://${url.replaceFirst(RegExp(r'^/+'), '')}';
  }
  // Userinfo in the authority: the panel is authenticated with the API key
  // header, so a user:pass@ part is a paste mistake — and it would end up in
  // error messages that echo the request URL. Drop everything up to the
  // last '@'.
  final schemeEnd = url.indexOf('://');
  if (schemeEnd >= 0) {
    final authorityStart = schemeEnd + 3;
    // Dart's Uri (like a browser) reads '\' as a path separator in http(s)
    // URLs, so a '\' ends the authority too. Missing it would read
    // 'host\@evil' as authority+userinfo and replace the real host with
    // 'evil' — and the API key would be sent there.
    final pathStart = url.indexOf(RegExp(r'[/\\]'), authorityStart);
    final authorityEnd = pathStart < 0 ? url.length : pathStart;
    var authority = url.substring(authorityStart, authorityEnd);
    if (authority.contains('@')) {
      authority = authority.substring(authority.lastIndexOf('@') + 1);
    }
    var path = url.substring(authorityEnd);
    // A link copied from one of the panel's own pages — the API key page
    // (/account/api) the setup text sends people to, /server/<id>,
    // /auth/login, /admin — is the panel root plus a page path, and the
    // client API lives at the root: kept, every request would miss it. Only
    // a leading panel page is dropped, so a panel behind a sub-path proxy
    // ('/ptero') keeps its path.
    if (path.startsWith(RegExp(r'[/\\](account|server|auth|admin|api)([/\\]|$)', caseSensitive: false))) {
      path = '';
    }
    url = url.substring(0, authorityStart) + authority + path;
  }
  url = url.replaceFirst(RegExp(r'/+$'), '');
  return url;
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  return '${value.toStringAsFixed(1)} ${units[unitIndex]}';
}

String formatUptime(Duration uptime) {
  if (uptime.inSeconds < 60) return '${uptime.inSeconds}s';
  if (uptime.inMinutes < 60) return '${uptime.inMinutes}m ${uptime.inSeconds % 60}s';
  if (uptime.inHours < 24) return '${uptime.inHours}h ${uptime.inMinutes % 60}m';
  return '${uptime.inDays}d ${uptime.inHours % 24}h';
}

/// `2024-05-01 12:34` in the phone's time zone; an empty string for none.
String formatDateTime(DateTime? time) {
  if (time == null) return '';
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}
