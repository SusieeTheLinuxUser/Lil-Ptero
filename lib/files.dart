import 'dart:convert';
import 'dart:typed_data';

import 'api_client.dart';
import 'models.dart';

/// The server's root folder. Every path sent to the panel starts with a slash
/// and never ends with one.
const rootPath = '/';

String joinPath(String directory, String name) => directory == rootPath ? '/$name' : '$directory/$name';

/// The folder above [path]. The root is its own parent.
String parentPath(String path) {
  final cut = path.lastIndexOf('/');
  return cut <= 0 ? rootPath : path.substring(0, cut);
}

/// The last part of [path]: `/world/server.properties` is `server.properties`.
String baseName(String path) => path.substring(path.lastIndexOf('/') + 1);

/// The folders of [path], outermost first: `/world/plugins` is [world, plugins].
List<String> pathSegments(String path) => path.split('/').where((segment) => segment.isNotEmpty).toList();

bool sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// What the panel (Laravel's TrimStrings) cuts off both ends of every name it is
// sent: spaces, but also invisible characters that Dart's trim() keeps.
final _panelTrims = RegExp(
  r'^[\s\p{Cc}\p{Cf}\u034F\u115F\u1160\u17B4\u17B5\u2065\u2800\u3164\uFFA0\u{1D159}]'
  r'|[\s\p{Cc}\p{Cf}\u034F\u115F\u1160\u17B4\u17B5\u2065\u2800\u3164\uFFA0\u{1D159}]$',
  unicode: true,
);

/// A name that stays one entry inside its folder: no slash, no control
/// character, not `.` or `..`, and nothing at either end that the panel cuts
/// off. A listed name that fails this must not be sent: `config.yml ` would
/// reach `config.yml`, and `.. ` the folder above.
bool isValidEntryName(String name) =>
    name.isNotEmpty &&
    !_panelTrims.hasMatch(name) &&
    name != '.' &&
    name != '..' &&
    !name.contains(RegExp(r'[/\x00-\x1f\x7f]'));

/// Folders first, then files; inside each group by name, ignoring case.
List<FileEntry> sortFileEntries(Iterable<FileEntry> entries) {
  final sorted = entries.toList();
  int group(FileEntry entry) => entry.isFile ? 1 : 0;
  sorted.sort((a, b) {
    final byGroup = group(a).compareTo(group(b));
    if (byGroup != 0) return byGroup;
    final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return byName != 0 ? byName : a.name.compareTo(b.name);
  });
  return sorted;
}

/// What the file screens say when a call fails. Only the status decides:
/// never the panel's answer or the name that was asked for.
String fileErrorMessage(ApiException e) {
  switch (e.statusCode) {
    case 403:
      return 'This account is not allowed to do that. Subusers need the file permissions.';
    case 404:
      return 'That file or folder is gone. Refresh the list.';
    case 409:
      return 'The server is busy right now. Try again in a moment.';
    case 429:
      return 'Too many requests. Wait a moment and try again.';
    default:
      return e.message;
  }
}

/// The largest file the editor opens.
const maxEditFileBytes = 1024 * 1024;

/// Why the editor leaves a file alone.
enum TextFileProblem { tooLarge, binary, lineBreaks }

String textFileProblemText(TextFileProblem problem) => switch (problem) {
      TextFileProblem.tooLarge => 'This file is larger than 1 MB, so it can\'t be opened in the editor.',
      TextFileProblem.binary =>
        'This is not a text file (a binary or an archive), so it can\'t be edited here.',
      TextFileProblem.lineBreaks =>
        'This file mixes Windows and Linux line breaks, or uses old Mac ones. '
            'The editor can\'t save those back unchanged, so it leaves the file alone.',
    };

/// A text file as the editor shows it, plus what it needs to be saved back
/// exactly as it was found.
class TextFile {
  /// What the editor works on: `\n` line breaks and no byte order mark.
  final String text;
  final String lineEnding; // '\n' or '\r\n'
  final bool endsWithLineBreak;
  final bool hasBom;

  /// As read from the server, or as last saved to it.
  final Uint8List bytes;

  const TextFile({
    required this.text,
    required this.lineEnding,
    required this.endsWithLineBreak,
    required this.hasBom,
    required this.bytes,
  });
}

/// A [problem] means the editor has no safe way to write the file back, so it
/// leaves it alone and says why.
class DecodedTextFile {
  final TextFile? file;
  final TextFileProblem? problem;

  const DecodedTextFile({this.file, this.problem});
}

DecodedTextFile decodeTextFile(Uint8List bytes) {
  if (bytes.length > maxEditFileBytes) return const DecodedTextFile(problem: TextFileProblem.tooLarge);
  // Read the mark off the bytes: utf8.decode takes it out, and the file would
  // lose it on the next save.
  final hasBom = bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
  final String body;
  try {
    body = utf8.decode(bytes);
  } on FormatException {
    return const DecodedTextFile(problem: TextFileProblem.binary);
  }
  // The surest sign of a binary. No text file a Minecraft server has, has one.
  if (body.contains('\x00')) return const DecodedTextFile(problem: TextFileProblem.binary);
  final usesCrlf = body.contains('\r\n');
  // What is left once every CRLF pair is cut out: a '\r' there is a lone one
  // (old Mac line breaks), a '\n' a bare LF next to CRLFs. The editor can't
  // keep those apart line by line, so it doesn't open the file at all rather
  // than silently rewrite every line.
  final rest = body.replaceAll('\r\n', '');
  if (rest.contains('\r') || (usesCrlf && rest.contains('\n'))) {
    return const DecodedTextFile(problem: TextFileProblem.lineBreaks);
  }
  final text = usesCrlf ? body.replaceAll('\r\n', '\n') : body;
  return DecodedTextFile(
    file: TextFile(
      text: text,
      lineEnding: usesCrlf ? '\r\n' : '\n',
      endsWithLineBreak: text.endsWith('\n'),
      hasBom: hasBom,
      bytes: bytes,
    ),
  );
}

/// The bytes to write for the editor's [edited] text. Line breaks, the byte
/// order mark and the last line break stay the file's, whatever the keyboard did.
Uint8List encodeTextFile(TextFile file, String edited) {
  // A lone '\r' can only be pasted in. Left alone it would save a file with
  // mixed line breaks, which the editor then refuses to open.
  var text = edited.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (file.endsWithLineBreak) {
    if (!text.endsWith('\n')) text += '\n';
  } else {
    text = text.replaceAll(RegExp(r'\n+$'), '');
  }
  if (file.lineEnding != '\n') text = text.replaceAll('\n', file.lineEnding);
  return Uint8List.fromList([if (file.hasBom) ...[0xEF, 0xBB, 0xBF], ...utf8.encode(text)]);
}
