import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/files.dart';
import 'package:pterodactyl_mobile/models.dart';

FileEntry file(String name, {bool isFile = true}) => FileEntry(name: name, isFile: isFile);

void main() {
  group('paths', () {
    test('joining never doubles the slash at the root and keeps every character of a name', () {
      expect(joinPath(rootPath, 'world'), '/world');
      expect(joinPath('/world', 'my plugins'), '/world/my plugins');
      expect(joinPath('/a', 'b #?%+ ó.txt'), '/a/b #?%+ ó.txt');
    });

    test('the parent of the root is the root', () {
      expect(parentPath('/'), '/');
      expect(parentPath('/world'), '/');
      expect(parentPath('/world/plugins'), '/world');
      expect(parentPath('/world/a b/c d.txt'), '/world/a b');
    });

    test('segments skip the empty parts', () {
      expect(pathSegments('/'), []);
      expect(pathSegments('/world/plugins'), ['world', 'plugins']);
      expect(pathSegments('/world/#weird folder/'), ['world', '#weird folder']);
    });
  });

  group('isValidEntryName', () {
    test('accepts names a Minecraft server really has', () {
      for (final name in [
        'plugins',
        'server.properties',
        'my world (1)',
        'bukkit.yml.bak #2',
        'żółw.txt',
        'a+b.txt',
        '50%.txt',
        "it's.txt",
      ]) {
        expect(isValidEntryName(name), isTrue, reason: name);
      }
    });

    test('refuses names that would leave the folder or break the listing', () {
      for (final name in ['', ' ', ' plugins', 'plugins ', '.', '..', 'a/b', '/etc', 'a\nb', 'a\x00b']) {
        expect(isValidEntryName(name), isFalse, reason: name);
      }
    });
  });

  group('sortFileEntries', () {
    test('folders come first, then files, each by name ignoring case', () {
      final sorted = sortFileEntries([
        file('server.properties'),
        file('world', isFile: false),
        file('Bukkit.yml'),
        file('Plugins', isFile: false),
        file('eula.txt'),
      ]);

      expect(sorted.map((entry) => entry.name), ['Plugins', 'world', 'Bukkit.yml', 'eula.txt', 'server.properties']);
    });

    test('names that differ only in case keep a steady order', () {
      final sorted = sortFileEntries([file('README.txt'), file('readme.txt')]);
      expect(sorted.map((entry) => entry.name), ['README.txt', 'readme.txt']);
    });
  });

  group('fileErrorMessage', () {
    test('403 says the account may not do that', () {
      expect(fileErrorMessage(ApiException('You do not have permission for this action', statusCode: 403)),
          'This account is not allowed to do that. Subusers need the file permissions.');
    });

    test('404 says it is gone and to refresh', () {
      expect(fileErrorMessage(ApiException('Request failed (404)', statusCode: 404)),
          'That file or folder is gone. Refresh the list.');
    });

    test('409 says the server is busy', () {
      expect(fileErrorMessage(ApiException('Request failed (409)', statusCode: 409)),
          'The server is busy right now. Try again in a moment.');
    });

    test('429 says to wait', () {
      expect(fileErrorMessage(ApiException('Panel is rate limiting requests. Please wait and try again.', statusCode: 429)),
          'Too many requests. Wait a moment and try again.');
    });

    test('no connection keeps its own text', () {
      const message = 'Could not reach panel. Check your connection and try again.';
      expect(fileErrorMessage(ApiException(message)), message);
    });

    test('other failures show the client\'s safe text with the status number', () {
      expect(fileErrorMessage(ApiException('Request failed (500)', statusCode: 500)), 'Request failed (500)');
      expect(fileErrorMessage(ApiException('Invalid API key', statusCode: 401)), 'Invalid API key');
    });
  });
}
