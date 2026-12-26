import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../data/scanner.dart' show naturalOrder;
import '../net/discover.dart';
import '../net/files.dart';
import '../net/smb_login.dart';
import 'theme.dart';
import 'widgets.dart';

/// The folder the viewer picked, and how they signed in to get there.
typedef Found = ({String path, String user, String password});

/// Picks a shared folder without typing its address: computer, sign-in, folder.
class FindFolders extends StatefulWidget {
  const FindFolders({super.key, this.find = findHosts, this.names = SmbLogin.shareNames});
  final Stream<Host> Function() find;
  final Future<(List<String>, int)> Function(String server, [String? user, String? password]) names;

  @override
  State<FindFolders> createState() => _FindFoldersState();
}

class _FindFoldersState extends State<FindFolders> {
  final _user = TextEditingController(), _password = TextEditingController();
  final _hosts = <Host>[];
  StreamSubscription<Host>? _search;
  bool _searching = true, _busy = false, _signIn = false;
  Host? _host;
  List<String>? _shares;

  /// The share, then the folders gone into.
  final _trail = <String>[];
  List<String> _folders = [];
  String? _problem;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void dispose() {
    _search?.cancel();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _look() {
    _search?.cancel();
    setState(() {
      _searching = true;
      _hosts.clear();
    });
    _search = widget.find().listen(
      (h) => setState(
        () => _hosts
          ..add(h)
          ..sort((a, b) => a.name.compareTo(b.name)),
      ),
      onDone: () => setState(() => _searching = false),
      onError: (Object _) => setState(() => _searching = false),
    );
  }

  String get _path {
    final parts = [_host!.name, ..._trail];
    return Platform.isAndroid ? 'smb://${parts.join('/')}' : '\\\\${parts.join(r'\')}';
  }

  /// Tries without a name first; most often a password was saved, or none is needed.
  Future<void> _open(Host h) async {
    setState(() {
      _host = h;
      _shares = null;
      _signIn = false;
      _problem = null;
      _user.text = SmbLogin.savedUser(Platform.isAndroid ? 'smb://${h.name}/x' : '\\\\${h.name}\\x') ?? '';
      _password.clear();
    });
    await _list(quiet: true);
  }

  Future<void> _list({bool quiet = false}) async {
    final user = _user.text.trim();
    final typed = _password.text.isNotEmpty;
    setState(() {
      _busy = true;
      _problem = null;
    });
    final (names, code) = await widget.names(_host!.name, typed ? user : null, typed ? _password.text : null);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (code == 0) {
        _shares = names;
        _signIn = false;
      } else {
        _signIn = true;
        if (!quiet) _problem = smbProblem(code);
      }
    });
  }

  Future<void> _into(String name) async {
    final first = _trail.isEmpty;
    _trail.add(name);
    setState(() {
      _busy = true;
      _problem = null;
    });
    final path = _path;
    try {
      if (first) {
        final typed = _password.text.isNotEmpty;
        final code = await SmbLogin.connect(path, typed ? _user.text.trim() : null, typed ? _password.text : null);
        if (smbProblem(code) != null) throw FileSystemException(smbProblem(code)!);
        // Listing needs the password at hand on Android, which signs in by itself.
        if (typed) await SmbLogin.save(path, _user.text.trim(), _password.text);
      }
      final inside = await listFolder(path).timeout(const Duration(seconds: 45));
      _folders = [
        for (final f in inside.folders)
          if (!p.basename(f).startsWith('.') && !p.basename(f).startsWith(r'$')) p.basename(f),
      ]..sort(naturalOrder);
    } on Exception catch (e) {
      _trail.removeLast();
      _problem = e is FileSystemException && e.message.endsWith('.')
          ? e.message
          : 'Can\'t open that folder. This user may not be allowed to.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _up() async {
    if (_busy) return;
    if (_trail.length > 1) {
      final back = _trail.removeAt(_trail.length - 2);
      _trail.removeLast();
      await _into(back);
    } else if (_trail.isNotEmpty) {
      setState(_trail.clear);
    } else if (_host != null) {
      setState(() => _host = null);
    } else {
      Navigator.pop(context);
    }
  }

  void _use() => Navigator.pop<Found>(context, (
    path: _path,
    user: _password.text.isEmpty ? '' : _user.text.trim(),
    password: _password.text,
  ));

  Widget _row(IconData icon, String name, String detail, VoidCallback onPressed, {bool first = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Pressable(
      label: name,
      autofocus: first,
      onPressed: onPressed,
      builder: (_, lit) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: Colors.white.withValues(alpha: lit ? .16 : .07),
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: ivory),
            const SizedBox(width: 12),
            Expanded(child: Text(name, style: Type.label)),
            if (detail.isNotEmpty) Text(detail, style: Type.small),
          ],
        ),
      ),
    ),
  );

  List<Widget> _computers() => [
    Text(_searching ? 'Looking for computers that share folders' : 'Computers that share folders', style: Type.small),
    const SizedBox(height: 14),
    for (final (i, h) in _hosts.indexed)
      KeyedSubtree(
        key: ValueKey(h.name),
        child: _row(Icons.computer, h.name, h.address == h.name ? '' : h.address, () => _open(h), first: i == 0),
      ),
    if (!_searching && _hosts.isEmpty)
      const Text(
        'None found. Check that the server is on and on the same network, or type the address instead.',
        style: Type.body,
      ),
    if (!_searching) ...[
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: PillButton(label: 'Look again', onPressed: _look),
      ),
    ],
  ];

  List<Widget> _login() => [
    Text('Sign in to ${_host!.name}', style: Type.small),
    const SizedBox(height: 14),
    FieldKeys(
      child: TextField(
        controller: _user,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: (_) => _list(),
        decoration: const InputDecoration(hintText: 'User name on the server'),
      ),
    ),
    const SizedBox(height: 10),
    FieldKeys(
      child: TextField(
        controller: _password,
        obscureText: true,
        onSubmitted: (_) => _list(),
        decoration: const InputDecoration(hintText: 'Password'),
      ),
    ),
    const SizedBox(height: 14),
    Align(
      alignment: Alignment.centerLeft,
      child: PillButton(label: 'Show folders', primary: true, onPressed: _list),
    ),
  ];

  List<Widget> _choose() => [
    if (_trail.isEmpty) ...[
      Text('Shared folders on ${_host!.name}', style: Type.small),
      const SizedBox(height: 14),
      for (final (i, s) in _shares!.indexed) _row(Icons.folder_shared_outlined, s, '', () => _into(s), first: i == 0),
      if (_shares!.isEmpty) const Text('This computer shares no folders.', style: Type.body),
    ] else ...[
      Text(_trail.join('  ›  '), style: Type.small),
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: PillButton(label: 'Use this folder', primary: true, autofocus: true, onPressed: _use),
      ),
      const SizedBox(height: 14),
      for (final f in _folders) _row(Icons.folder_outlined, f, '', () => _into(f)),
    ],
  ];

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _host == null,
    onPopInvokedWithResult: (popped, _) => popped ? null : _up(),
    child: Scaffold(
      body: BackScope(
        child: RemoteScroll(builder: (scroll) => ListView(controller: scroll, 
          padding: EdgeInsets.fromLTRB(
            context.gutter,
            context.topInset + 16,
            context.gutter,
            40 + MediaQuery.viewPaddingOf(context).bottom + MediaQuery.viewInsetsOf(context).bottom,
          ),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: _up),
                        const SizedBox(width: 8),
                        const Expanded(child: Text('Find a folder', style: Type.page)),
                      ],
                    ),
                    const SizedBox(height: 24),
                    if (_busy)
                      const Text('One moment', style: Type.small)
                    else if (_host == null)
                      ..._computers()
                    else if (_signIn)
                      ..._login()
                    else if (_shares != null)
                      ..._choose(),
                    if (_problem != null) ...[
                      const SizedBox(height: 12),
                      Text(_problem!, style: Type.body.copyWith(color: warning, fontSize: 14)),
                    ],
                  ],
                ),
              ),
            ),
          ],
        )),
      ),
    ),
  );
}
