import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/library.dart';
import '../data/catalogue.dart';
import '../data/models.dart';
import '../data/picture.dart';
import '../data/sound.dart';
import '../data/source_path.dart';
import '../net/files.dart';
import '../net/smb_login.dart';
import 'catalogue_panel.dart';
import 'find_folders.dart';
import 'storage_choice.dart';
import 'theme.dart';
import 'update_panel.dart';
import 'widgets.dart';

const _kindNames = {SourceKind.movies: 'Movies', SourceKind.series: 'Series', SourceKind.photos: 'Photos'};
const _subtitleChoices = ['Off', 'English', 'Malay', 'Indonesian', 'Arabic', 'Chinese', 'Tamil', 'Hindi', 'Japanese', 'Korean'];

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _path = TextEditingController();
  final _user = TextEditingController(), _password = TextEditingController();
  final _key = TextEditingController(text: library.tmdbKey == library.builtInKey ? '' : library.tmdbKey);
  SourceKind _kind = SourceKind.movies;
  String? _problem;
  bool _checking = false;

  @override
  void dispose() {
    _path.dispose();
    _user.dispose();
    _password.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _browse() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Use this folder');
    if (dir != null) setState(() => _path.text = dir);
  }

  Future<void> _find() async {
    final found = await Navigator.push(context, fadeRoute<Found>(const FindFolders()));
    if (found == null || !mounted) return;
    _path.text = found.path;
    _user.text = found.user;
    _password.text = found.password;
    await _add();
  }

  Future<void> _add() async {
    final path = cleanSourcePath(_path.text);
    final wrong = sourcePathProblem(path);
    if (wrong != null) return setState(() => _problem = wrong);
    setState(() {
      _checking = true;
      _problem = null;
    });
    final user = _user.text.trim(), password = _password.text;
    String? problem;
    if (user.isNotEmpty) {
      problem = _reason(path, await SmbLogin.connect(path, user, password));
    } else {
      await SmbLogin.connectSaved([path]);
      final code = await SmbLogin.connect(path);
      if (const [5, 86, 1326, 1327].contains(code)) {
        problem = 'This folder needs a user name and password. Fill them in and choose Add again.';
      } else if (isWebUrl(path)) {
        problem = _reason(path, code);
      }
    }
    try {
      if (problem == null) {
        await listFolder(path).timeout(const Duration(seconds: 45));
      }
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      problem = code == 5 || code == 1326 || code == 86 || code == 1272
          ? 'This folder needs a user name and password. Fill them in and choose Add again.'
          : 'Can\'t open that folder. Check the spelling and that the server is on.';
    } on TimeoutException {
      problem = 'The server did not answer. Check that it is on and on the same network.';
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _problem = problem;
    });
    if (problem != null) return;
    if (user.isNotEmpty && !await SmbLogin.save(path, user, password)) {
      setState(() => _problem = 'The password could not be stored, so you will have to enter it again next time.');
    }
    _password.clear();
    _path.clear();
    unawaited(library.addSource(MediaSource(path, _kind)));
  }

  /// What went wrong, in words that fit the kind of folder.
  String? _reason(String path, int code) => !isWebUrl(path)
      ? smbProblem(code)
      : switch (code) {
          0 => null,
          1326 => 'The user name or password is wrong.',
          5 || 67 => 'That address does not offer files over WebDAV.',
          2 => 'The server has no folder with that name.',
          53 => 'The server did not answer. Check the address and your connection.',
          _ => 'Could not connect (error $code).',
        };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) => RemoteScroll(
      builder: (scroll) => ListView(
        controller: scroll,
        padding: EdgeInsets.fromLTRB(
          context.gutter,
          context.navHeight + 24,
          context.gutter,
          60 + context.bottomInset + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Settings', style: Type.page),
                  const SizedBox(height: 28),
                  const UpdatePanel(),
                  const StorageChoice(),
                  const SizedBox(height: 48),
                  ..._folders(),
                  const SizedBox(height: 48),
                  if (library.sources.isNotEmpty) ...[
                    const CataloguePanel(),
                    const SizedBox(height: 48),
                    const LibraryNumbers(),
                    const SizedBox(height: 48),
                  ],
                  ..._artwork(),
                  const SizedBox(height: 48),
                  const Text('Previews', style: Type.row),
                  const SizedBox(height: 6),
                  const Text('Short scenes from a film play behind its page after a few seconds.', style: Type.small),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Choice(label: 'Play by themselves', selected: library.autoPreview, onPressed: () => library.setAutoPreview(true)),
                      Choice(label: 'Only when I press', selected: !library.autoPreview, onPressed: () => library.setAutoPreview(false)),
                    ],
                  ),
                  const SizedBox(height: 48),
                  const Text('Picture', style: Type.row),
                  const SizedBox(height: 6),
                  Text(PictureQuality.about(android: Platform.isAndroid), style: Type.small),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final q in PictureQuality.values)
                        Choice(label: q.label, selected: library.picture == q, onPressed: () => library.setPicture(q)),
                    ],
                  ),
                  if (Platform.isAndroid) ...[
                    const SizedBox(height: 24),
                    const Text(
                      'Match the screen to the film for smoother movement. A TV may go black for a moment when a film starts.',
                      style: Type.small,
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Choice(label: 'Match', selected: library.matchScreen, onPressed: () => library.setMatchScreen(true)),
                        Choice(
                          label: 'Leave as it is',
                          selected: !library.matchScreen,
                          onPressed: () => library.setMatchScreen(false),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 48),
                  const Text('Sound', style: Type.row),
                  const SizedBox(height: 6),
                  const Text(
                    'Even brings all films to the same loudness: quiet ones up, loud ones down. '
                    'You can also change this while a film plays.',
                    style: Type.small,
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final b in SoundBoost.values)
                        Choice(label: b.label, selected: library.sound == b, onPressed: () => library.setSound(b)),
                    ],
                  ),
                  const SizedBox(height: 48),
                  const Text('Subtitles', style: Type.row),
                  const SizedBox(height: 6),
                  const Text('Turned on by themselves when a film has them in this language.', style: Type.small),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final l in _subtitleChoices)
                        Choice(
                          label: l,
                          selected: library.subtitleLanguage == l,
                          onPressed: () => library.setSubtitleLanguage(l),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  bool get _network => SmbLogin.serverOf(cleanSourcePath(_path.text)) != null;

  Widget _addButton() => PillButton(label: _checking ? 'Checking' : 'Add', primary: true, onPressed: _checking ? () {} : _add);

  /// Fields side by side, or stacked on a phone.
  Widget _line(List<Widget> parts) => context.compact
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, w) in parts.indexed)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
                child: w,
              ),
          ],
        )
      : Row(
          children: [
            for (final (i, w) in parts.indexed) ...[
              if (i > 0) const SizedBox(width: 10),
              if (w is FieldKeys) Expanded(child: w) else w,
            ],
          ],
        );

  String _about(MediaSource s) {
    if (!s.enabled) return 'Off. Its titles are hidden.';
    if (library.offline.contains(s.path)) return 'Unreachable';
    final c = library.catalogue;
    // Nothing is counted until every folder has been read.
    if (c.running && c.stage == Stage.folders && !library.titles.any((t) => t.items.any((i) => insideOf(s.path, i.path) != null))) {
      return 'Being read';
    }
    final sharing = sharingText(library.catalogue.sharingOf(s));
    return [sourceNumbers(s), if (sharing.isNotEmpty) sharing].join('. ');
  }

  List<Widget> _folders() => [
    const Text('Folders', style: Type.row),
    const SizedBox(height: 14),
    for (final s in library.sources)
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            SizedBox(width: 84, child: Text(_kindNames[s.kind]!, style: Type.label)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.path, style: Type.small.copyWith(fontSize: 14, color: ivory)),
                  Text(_about(s), style: Type.small),
                ],
              ),
            ),
            Choice(
              label: s.enabled ? 'On' : 'Off',
              selected: s.enabled,
              onPressed: () => library.setSourceEnabled(s, !s.enabled),
            ),
            const SizedBox(width: 8),
            RoundButton(
              icon: Icons.close,
              label: 'Remove from Kodix (files stay on the server)',
              size: 38,
              onPressed: () => library.removeSource(s),
            ),
          ],
        ),
      ),
    if (library.sources.isNotEmpty) const SizedBox(height: 18),
    Row(
      children: [
        for (final k in SourceKind.values) ...[
          Choice(label: _kindNames[k]!, selected: _kind == k, onPressed: () => setState(() => _kind = k)),
          const SizedBox(width: 8),
        ],
      ],
    ),
    const SizedBox(height: 12),
    Align(alignment: Alignment.centerLeft, child: PillButton(label: 'Find on the network', icon: Icons.search, primary: true, onPressed: _find)),
    const SizedBox(height: 10),
    const Text('Or type the address, or a web folder (https://...):', style: Type.small),
    const SizedBox(height: 10),
    _line([
      FieldKeys(
        child: TextField(
          controller: _path,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _add(),
          decoration: InputDecoration(hintText: (Platform.isAndroid ? 'server/share/' : r'\\server\share\') + _kindNames[_kind]!),
        ),
      ),
      // Android's folder picker does not reach network shares.
      if (!Platform.isAndroid) PillButton(label: 'Browse', onPressed: _browse),
      if (!_network) _addButton(),
    ]),
    if (_network) ...[
      const SizedBox(height: 10),
      _line([
        FieldKeys(
          child: TextField(
            controller: _user,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(hintText: 'User name on the server'),
          ),
        ),
        FieldKeys(
          child: TextField(
            controller: _password,
            obscureText: true,
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(hintText: 'Password'),
          ),
        ),
        _addButton(),
      ]),
      if (cleanSourcePath(_path.text).startsWith('http://')) ...[
        const SizedBox(height: 8),
        Text(
          'With http, the password and your films travel unprotected. Use https outside your home.',
          style: Type.small.copyWith(color: warning),
        ),
      ],
      const SizedBox(height: 8),
      Text(switch (SmbLogin.savedUser(cleanSourcePath(_path.text))) {
        final user? => 'Signed in as $user. Leave these empty to keep using that.',
        null =>
          'Leave empty if the folder is open to everyone. '
              '${Platform.isWindows ? 'Windows Credential Manager keeps the password.' : 'The password is kept encrypted on this device.'}',
      }, style: Type.small),
    ],
    if (_problem != null) ...[
      const SizedBox(height: 12),
      Text(_problem!, style: Type.body.copyWith(color: warning, fontSize: 14)),
    ],
  ];

  List<Widget> _artwork() {
    const credit = Text('This product uses the TMDB API but is not endorsed or certified by TMDB.', style: Type.small);
    // Only worth showing when there is something to do about it.
    if (library.builtInKey.isNotEmpty && library.keyStatus != KeyStatus.rejected && library.tmdbKey == library.builtInKey) {
      return const [
        Text('Artwork and descriptions', style: Type.row),
        SizedBox(height: 6),
        Text('Kodix has its own TMDB key, so there is nothing to set up.', style: Type.small),
        SizedBox(height: 10),
        credit,
      ];
    }
    final status = switch (library.keyStatus) {
      KeyStatus.none => 'Without a key, Kodix uses only the artwork and details stored next to your files.',
      KeyStatus.unchecked => 'Key saved. It has not been confirmed with TMDB yet.',
      KeyStatus.good => 'Key works.',
      KeyStatus.rejected => 'TMDB does not accept this key. Copy it again from your TMDB account, under Settings, API.',
    };
    return [
      const Text('Artwork and descriptions', style: Type.row),
      const SizedBox(height: 6),
      const Text(
        'Get a free key at themoviedb.org: create an account, then open Settings, API. '
        'Kodix sends TMDB only the names and years of your titles. One device with a key is enough: '
        'if Kodix may write to your folder, the others copy the artwork from there.',
        style: Type.small,
      ),
      const SizedBox(height: 16),
      _line([
        FieldKeys(
          child: TextField(
            controller: _key,
            obscureText: true,
            onSubmitted: library.setTmdbKey,
            decoration: const InputDecoration(hintText: 'TMDB API key'),
          ),
        ),
        PillButton(label: 'Save', onPressed: () => library.setTmdbKey(_key.text)),
      ]),
      const SizedBox(height: 10),
      Text(status, style: Type.small),
      const SizedBox(height: 10),
      credit,
    ];
  }
}
