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

/// The folders of [path], outermost first: `/world/plugins` is [world, plugins].
List<String> pathSegments(String path) => path.split('/').where((segment) => segment.isNotEmpty).toList();

/// A name that stays one entry inside its folder: no slash, no control
/// character, no space at either end, and not `.` or `..`.
bool isValidEntryName(String name) =>
    name.isNotEmpty &&
    name.trim() == name &&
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
