import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/files.dart';
import 'package:pterodactyl_mobile/models.dart';

FileEntry file(String name, {bool isFile = true}) => FileEntry(name: name, isFile: isFile);

void main() {
  group('paths', () {
    test('the last part of a path is the file\'s name', () {
      expect(baseName('/server.properties'), 'server.properties');
      expect(baseName('/world/#my plugins/bukkit.yml'), 'bukkit.yml');
    });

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
      for (final name in [
        '', ' ', ' plugins', 'plugins ', '.', '..', 'a/b', '/etc', 'a\nb', 'a\x00b', //
        '.. ', '. ', '..\u200b', 'config.yml\u200b', '\u2800config.yml', 'config.yml\u00a0',
      ]) {
        expect(isValidEntryName(name), isFalse, reason: name.codeUnits.toString());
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

  Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));

  /// Decodes [text] as a file and insists it is editable.
  TextFile textFile(String text) {
    final file = decodeTextFile(bytes(text)).file;
    expect(file, isNotNull, reason: 'should be editable: ${text.codeUnits}');
    return file!;
  }

  String saved(TextFile file, String edited) => utf8.decode(encodeTextFile(file, edited));

  group('decodeTextFile', () {
    test('opens plain text, properties, YAML, JSON, a log, Unicode and an empty file', () {
      for (final text in [
        '',
        'motd=Hello world\n',
        'spawn-protection: 16\n',
        'rules:\n  - "no griefing"\n',
        '{"a": [1, 2], "b": null}\n',
        '[12:00:01 INFO]: Done (0.912s)! For help, type "help"\n',
        'żółw 🐢\n',
      ]) {
        final result = decodeTextFile(bytes(text));
        expect(result.problem, isNull, reason: text);
        expect(result.file!.text, text);
        expect(result.file!.lineEnding, '\n');
      }
    });

    test('Windows line endings open with \\n in the editor and the style remembered', () {
      final file = textFile('a\r\nb\r\n');
      expect(file.text, 'a\nb\n');
      expect(file.lineEnding, '\r\n');
      expect(file.endsWithLineBreak, isTrue);
    });

    test('a byte order mark is taken out for the editor and remembered', () {
      final file = textFile('\uFEFFmotd=A\n');
      expect(file.text, 'motd=A\n');
      expect(file.hasBom, isTrue);
      expect(textFile('motd=A\n').hasBom, isFalse);
    });

    test('the last line break is remembered either way', () {
      expect(textFile('a\nb\n').endsWithLineBreak, isTrue);
      expect(textFile('a\nb').endsWithLineBreak, isFalse);
      expect(textFile('a\r\n').endsWithLineBreak, isTrue);
    });

    test('not valid UTF-8 is not a text file', () {
      expect(decodeTextFile(Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0xff])).problem, TextFileProblem.binary); // zip, jar
      expect(decodeTextFile(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d])).problem, TextFileProblem.binary); // png
      expect(decodeTextFile(Uint8List.fromList([0xff, 0xfe, 0x61, 0x00, 0x62, 0x00])).problem, TextFileProblem.binary); // UTF-16
    });

    test('a NUL byte means binary even when everything else is text', () {
      expect(decodeTextFile(bytes('level-name=world\x00')).problem, TextFileProblem.binary);
      // An ELF binary starts with plain ASCII; the NULs right after give it away.
      expect(decodeTextFile(Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 0x02, 0x01, 0x01, 0x00])).problem,
          TextFileProblem.binary);
    });

    test('mixed or old Mac line breaks are refused, never rewritten', () {
      expect(decodeTextFile(bytes('a\r\nb\nc\r\n')).problem, TextFileProblem.lineBreaks);
      expect(decodeTextFile(bytes('a\rb')).problem, TextFileProblem.lineBreaks);
      expect(decodeTextFile(bytes('a\r')).problem, TextFileProblem.lineBreaks);
      expect(decodeTextFile(bytes('a\r\nb\r\n')).problem, isNull);
      expect(decodeTextFile(bytes('a\nb\n')).problem, isNull);
    });

    test('over 1 MB is too large; exactly 1 MB still opens', () {
      expect(decodeTextFile(Uint8List(maxEditFileBytes + 1)).problem, TextFileProblem.tooLarge);
      final atLimit = Uint8List(maxEditFileBytes);
      atLimit.fillRange(0, atLimit.length, 0x61);
      expect(decodeTextFile(atLimit).problem, isNull);
    });

    test('a file is never both editable and a problem', () {
      final refused = decodeTextFile(Uint8List(2));
      expect(refused.file, isNull);
      expect(refused.problem, TextFileProblem.binary);
    });
  });

  group('encodeTextFile', () {
    const editable = [
      '',
      'motd=Hello\n',
      '{"a": 1}\n',
      'żółw 🐢\n',
      'a\nb',
      'a\n\n\n',
      '\n',
      'a\r\nb\r\n',
      'a\r\nb',
      '\uFEFFmotd=A\n',
      '\uFEFFa\r\n',
      '\uFEFF\uFEFFa\n', // a second mark is part of the text
    ];

    test('an untouched file is written back byte for byte', () {
      for (final text in editable) {
        final file = textFile(text);
        expect(encodeTextFile(file, file.text), bytes(text), reason: text.codeUnits.toString());
      }
    });

    test('Windows line endings stay Windows, whatever the keyboard sent', () {
      expect(saved(textFile('a\r\nb\r\n'), 'a\nb\nc\n'), 'a\r\nb\r\nc\r\n');
      expect(saved(textFile('a\r\nb'), 'a\r\nb\r\nx'), 'a\r\nb\r\nx'); // a stray CRLF is not doubled
      expect(saved(textFile('a\r\n'), 'x'), 'x\r\n');
    });

    test('a pasted old Mac line break becomes the file\'s own', () {
      expect(saved(textFile('a\n'), 'b\rc\n'), 'b\nc\n');
      expect(saved(textFile('a\r\n'), 'b\rc\n'), 'b\r\nc\r\n');
    });

    test('Linux line endings stay Linux', () {
      expect(saved(textFile('a\nb'), 'a\r\nb\r\nc'), 'a\nb\nc');
    });

    test('the last line break stays exactly as it was', () {
      // None in the file: none after saving, even when Enter was pressed at the very end.
      expect(saved(textFile('a\nb'), 'a\nb\nc\n\n'), 'a\nb\nc');
      // One in the file: still one when it was removed without being seen.
      expect(saved(textFile('a\nb\n'), 'a\nb'), 'a\nb\n');
      expect(saved(textFile('a\nb\n'), 'a\nb\n\n'), 'a\nb\n\n'); // blank lines before it are the user's
    });

    test('a byte order mark stays, and none appears', () {
      expect(encodeTextFile(textFile('\uFEFFa\n'), 'a\nb\n'), [0xEF, 0xBB, 0xBF, ...bytes('a\nb\n')]);
      expect(encodeTextFile(textFile('a\n'), 'a\nb\n'), bytes('a\nb\n'));
    });

    test('a file that was empty stays without a last line break', () {
      expect(saved(textFile(''), 'enable-command-block=true\n'), 'enable-command-block=true');
    });
  });

  group('sameBytes', () {
    test('equal lengths and equal bytes, nothing else', () {
      expect(sameBytes([1, 2, 3], [1, 2, 3]), isTrue);
      expect(sameBytes([1, 2, 3], [1, 2, 4]), isFalse);
      expect(sameBytes([1, 2], [1, 2, 0]), isFalse);
      expect(sameBytes([], []), isTrue);
    });
  });
}
