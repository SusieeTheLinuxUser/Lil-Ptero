/// Defaults to https:// when the input omits a scheme (e.g. "panel.example.com").
String normalizePanelUrl(String raw) {
  var url = raw.trim();
  // A scheme with missing or doubled slashes ("https:/host", "https:///host")
  // has no "://" and would otherwise be prefixed again into an unusable URL.
  url = url.replaceFirstMapped(
    RegExp(r'^(https?):/+(?!/)', caseSensitive: false),
    (match) => '${match.group(1)!}://',
  );
  if (!url.contains('://')) {
    // Plain host, or protocol-relative ("//host") — strip any leading slashes
    // so the prefix can't end up with an empty host.
    url = 'https://${url.replaceFirst(RegExp(r'^/+'), '')}';
  }
  // A link pasted from a browser can carry a query, a fragment, or userinfo.
  // Left in, they break the API path: 'https://host?x' + '/api/client'
  // parses as one query, so every request would go to the panel root.
  final queryOrFragment = url.indexOf(RegExp(r'[?#]'));
  if (queryOrFragment >= 0) url = url.substring(0, queryOrFragment);
  final schemeEnd = url.indexOf('://');
  if (schemeEnd >= 0) {
    // Stripping the query can remove the '://' itself ('?https://host'
    // leaves ''), so only slice an authority that is still there — anything
    // left is returned for the validator to reject, never a RangeError.
    final authorityStart = schemeEnd + 3;
    final pathStart = url.indexOf('/', authorityStart);
    final authorityEnd = pathStart < 0 ? url.length : pathStart;
    var authority = url.substring(authorityStart, authorityEnd);
    if (authority.contains('@')) {
      // The panel is authenticated with the API key header, so a user:pass@
      // part is a paste mistake — and it would end up in error messages that
      // echo the request URL. Drop everything up to the last '@'.
      authority = authority.substring(authority.lastIndexOf('@') + 1);
    }
    url = url.substring(0, authorityStart) + authority + url.substring(authorityEnd);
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
