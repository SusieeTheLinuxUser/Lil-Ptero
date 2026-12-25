import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/format.dart';

void main() {
  group('formatBytes', () {
    test('bytes under 1024 shown as B', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1023), '1023 B');
    });
    test('kilobytes', () => expect(formatBytes(1024), '1.0 KB'));
    test('megabytes', () => expect(formatBytes(1024 * 1024), '1.0 MB'));
    test('gigabytes', () => expect(formatBytes(1024 * 1024 * 1024), '1.0 GB'));
    test('terabytes', () => expect(formatBytes(1024 * 1024 * 1024 * 1024), '1.0 TB'));
    test('rounds up at the byte-to-kilobyte boundary', () {
      expect(formatBytes(1024 * 1024 - 1), '1024.0 KB');
    });
    test('units cap at terabytes', () {
      expect(formatBytes(1024 * 1024 * 1024 * 1024 * 1024), '1024.0 TB');
    });
    test('the biggest possible byte count still formats without crashing', () {
      expect(formatBytes(9223372036854775807), '8388608.0 TB');
    });
    test('a negative value stays plain bytes (never enters the loop)', () {
      expect(formatBytes(-1), '-1 B');
      expect(formatBytes(-1024), '-1024 B');
    });
  });

  group('formatUptime', () {
    test('zero', () => expect(formatUptime(Duration.zero), '0s'));
    test('seconds', () => expect(formatUptime(const Duration(seconds: 59)), '59s'));
    test('minutes', () => expect(formatUptime(const Duration(seconds: 60)), '1m 0s'));
    test('hours', () => expect(formatUptime(const Duration(minutes: 60)), '1h 0m'));
    test('minutes are truncated inside the hour', () {
      expect(formatUptime(const Duration(hours: 23, minutes: 59, seconds: 59)), '23h 59m');
    });
    test('days', () => expect(formatUptime(const Duration(hours: 24)), '1d 0h'));
    test('a day plus a second still shows whole hours', () {
      expect(formatUptime(const Duration(days: 1, seconds: 1)), '1d 0h');
    });
    test('large uptimes keep counting days', () {
      expect(formatUptime(const Duration(days: 366, hours: 5)), '366d 5h');
    });
  });

  group('normalizePanelUrl', () {
    test('adds https:// when no scheme is given', () {
      expect(normalizePanelUrl('panel.example.com'), 'https://panel.example.com');
    });
    test('leaves an explicit scheme alone', () {
      expect(normalizePanelUrl('http://panel.example.com'), 'http://panel.example.com');
      expect(normalizePanelUrl('https://panel.example.com'), 'https://panel.example.com');
    });
    test('strips a trailing slash', () {
      expect(normalizePanelUrl('panel.example.com/'), 'https://panel.example.com');
    });
    test('strips all trailing slashes', () {
      expect(normalizePanelUrl('panel.example.com//'), 'https://panel.example.com');
    });
    test('repairs a scheme with missing or doubled slashes', () {
      expect(normalizePanelUrl('https:/panel.example.com'), 'https://panel.example.com');
      expect(normalizePanelUrl('http:/panel.example.com'), 'http://panel.example.com');
      expect(normalizePanelUrl('https:///panel.example.com'), 'https://panel.example.com');
    });
    test('treats a protocol-relative host as https', () {
      expect(normalizePanelUrl('//panel.example.com'), 'https://panel.example.com');
      expect(normalizePanelUrl('///panel.example.com'), 'https://panel.example.com');
    });
    test('trims surrounding whitespace', () {
      expect(normalizePanelUrl('  panel.example.com  '), 'https://panel.example.com');
    });
    test('strips a query string pasted from a browser link', () {
      // Left in, '...?x' + '/api/client' would parse as one query and every
      // request would go to the panel root.
      expect(normalizePanelUrl('https://panel.example.com/?utm_source=forum'), 'https://panel.example.com');
      expect(normalizePanelUrl('panel.example.com?tab=servers'), 'https://panel.example.com');
    });
    test('strips a fragment', () {
      expect(normalizePanelUrl('https://panel.example.com/#/login'), 'https://panel.example.com');
    });
    test('keeps the path while dropping query and fragment', () {
      expect(normalizePanelUrl('https://panel.example.com/ptero?x=1#y'), 'https://panel.example.com/ptero');
    });
    test('drops a panel page path copied from the browser', () {
      // The setup text sends people to their account settings, where the
      // browser shows /account/api; kept, every request would go to
      // /account/api/api/client and miss the client API at the root.
      expect(normalizePanelUrl('https://panel.example.com/account/api'), 'https://panel.example.com');
      expect(normalizePanelUrl('panel.example.com/server/1a2b3c4d/files'), 'https://panel.example.com');
      expect(normalizePanelUrl('https://panel.example.com:8443/auth/login?redirect=x'), 'https://panel.example.com:8443');
      expect(normalizePanelUrl('https://panel.example.com/admin'), 'https://panel.example.com');
      expect(normalizePanelUrl('https://panel.example.com/api/client/'), 'https://panel.example.com');
      expect(normalizePanelUrl('https://panel.example.com/Account'), 'https://panel.example.com');
      // Only a leading panel page: a sub-path proxy keeps its path, and a path
      // that merely starts with the same letters is not a panel page.
      expect(normalizePanelUrl('https://example.com/ptero/account'), 'https://example.com/ptero/account');
      expect(normalizePanelUrl('https://example.com/servers'), 'https://example.com/servers');
      expect(normalizePanelUrl('https://example.com/apis'), 'https://example.com/apis');
    });
    test('drops userinfo from the authority', () {
      expect(normalizePanelUrl('https://alice:s3cret@panel.example.com'), 'https://panel.example.com');
      expect(normalizePanelUrl('https://u:p@ss@panel.example.com:8443/p/'), 'https://panel.example.com:8443/p');
    });
    test('a backslash before @ does not rewrite the host', () {
      // Dart's Uri (like a browser) reads '\' as a path separator in http(s)
      // URLs, so in 'https://panel.example.com\@evil.example' the host is
      // panel.example.com and '\@evil.example' is the path. Reading the
      // authority up to the next '/' only would take 'panel.example.com\@evil.example'
      // as the authority, strip at the '@', and send the API key to evil.example.
      final normalized = normalizePanelUrl(r'https://panel.example.com\@evil.example');
      expect(Uri.parse(normalized).host, 'panel.example.com');
      expect(Uri.parse(normalizePanelUrl(r'https://panel.example.com\@evil.example:8443/p?x=1')).host,
          'panel.example.com');
      // A real userinfo part (no backslash) is still dropped, keeping the host.
      expect(Uri.parse(normalizePanelUrl('https://panel.example.com@evil.example')).host, 'evil.example');
    });
    test('keeps port and IPv6 host while stripping the query', () {
      expect(normalizePanelUrl('https://[::1]:8080/x?y'), 'https://[::1]:8080/x');
    });
    test('a query that swallows the scheme does not throw, it is rejected by the validator', () {
      // '?https://host' strips down to '' and prefixes to 'https:' — no
      // authority, so the validator rejects it; never a RangeError from
      // slicing past a missing '://'.
      expect(normalizePanelUrl('?https://host'), 'https:');
      expect(normalizePanelUrl('#https://host'), 'https:');
      expect(normalizePanelUrl('x?https://host'), 'https://x');
    });
    test('a URL inside the query or fragment is not mistaken for a scheme', () {
      // Scheme detection must ignore '://' inside the query/fragment, so a
      // scheme-less host still gets the https:// prefix.
      expect(normalizePanelUrl('panel.example.com?next=https://other.example'), 'https://panel.example.com');
      expect(normalizePanelUrl('panel.example.com#https://other.example'), 'https://panel.example.com');
      expect(normalizePanelUrl('//host?u=https://x'), 'https://host');
    });
  });

  group('formatDateTime', () {
    test('year, month, day, hour and minute, each padded', () {
      expect(formatDateTime(DateTime(2024, 5, 1, 12, 34, 56)), '2024-05-01 12:34');
      expect(formatDateTime(DateTime(2024, 11, 30, 9, 5)), '2024-11-30 09:05');
    });

    test('a time from the panel (UTC) is shown in the phone\'s time zone', () {
      final utc = DateTime.utc(2024, 5, 1, 12, 0);
      final shownInUtcTime = formatDateTime(utc) == '2024-05-01 12:00';
      expect(shownInUtcTime, utc.toLocal().timeZoneOffset == Duration.zero);
    });

    test('no date is an empty string', () {
      expect(formatDateTime(null), '');
    });
  });
}
