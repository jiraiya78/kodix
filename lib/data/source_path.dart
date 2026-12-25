import 'dart:io';

/// Accepts what people actually type: smb:// links, forward slashes, quotes.
String cleanSourcePath(String raw, {bool? windows}) {
  var s = raw.trim().replaceAll('"', '');
  if (!(windows ?? Platform.isWindows)) return _shareUrl(s);
  final smb = RegExp(r'^(?:smb|file):/*', caseSensitive: false).firstMatch(s);
  if (smb != null) {
    final rest = s.substring(smb.end);
    s = RegExp(r'^[a-z]:', caseSensitive: false).hasMatch(rest) ? rest : '//${rest.split('@').last}';
  }
  s = s.replaceAll('/', r'\');
  while (s.endsWith(r'\') && s.length > 3) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Android has no paths for shares, so there they are always smb://server/share.
String _shareUrl(String raw) {
  final s = raw.replaceAll(r'\', '/').replaceFirst(RegExp(r'^smb:/*', caseSensitive: false), '//');
  // "server/share" is enough; phone keyboards hide the backslash.
  if (s.startsWith('/') && !s.startsWith('//')) return raw;
  final parts = s.split('/').where((x) => x.isNotEmpty).toList();
  if (parts.isEmpty) return '';
  return 'smb://${[parts.first.split('@').last, ...parts.skip(1)].join('/')}';
}

String? sourcePathProblem(String s) {
  if (s.isEmpty) return 'Enter the server and shared folder first.';
  if (s.startsWith('smb://') && s.substring(6).split('/').length < 2) {
    return 'Add the shared folder after the server name, like server/Movies.';
  }
  if (s.startsWith(r'\\') && s.substring(2).split(r'\').where((x) => x.isNotEmpty).length < 2) {
    return 'Add the shared folder after the server name, like \\\\server\\Movies.';
  }
  return null;
}
