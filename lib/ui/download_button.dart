import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/downloads.dart';
import '../data/models.dart';
import 'downloads_page.dart';
import 'theme.dart';
import 'widgets.dart';

String sizeText(int bytes) => bytes >= 1 << 30
    ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
    : '${(bytes / (1 << 20)).round()} MB';

/// Download, or how far it is. A film gets a button with words, an episode a round one.
class DownloadButton extends StatelessWidget {
  const DownloadButton(this.title, this.item, {super.key, this.round = false});
  final Title title;
  final VideoItem item;
  final bool round;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library.downloads, library.downloads.progress]),
    builder: (context, _) {
      final d = library.downloads[item.path];
      final (icon, label) = switch (d?.state) {
        null => (Icons.download_outlined, 'Download'),
        DownloadState.waiting => (Icons.schedule, 'Waiting'),
        DownloadState.loading => (Icons.downloading, 'Downloading ${(d!.fraction * 100).floor()}%'),
        DownloadState.paused => (Icons.pause_circle_outline, 'Paused'),
        DownloadState.failed => (Icons.error_outline, 'Download failed'),
        DownloadState.done => (Icons.download_done, 'Downloaded'),
      };
      // Once asked for, it is handled in Downloads.
      void pressed() => d == null ? unawaited(askDownload(context, title, item)) : openDownloads(context);
      return round
          ? RoundButton(icon: icon, label: label, onPressed: pressed)
          : PillButton(label: label, icon: icon, onPressed: pressed);
    },
  );
}

/// Shows what the file needs and what the device has, and only then starts.
Future<void> askDownload(BuildContext context, Title title, VideoItem item) async {
  final go = await showDialog<int>(context: context, builder: (_) => _Ask(title, item));
  if (go != null) await library.downloads.add(title, item, go);
}

class _Ask extends StatefulWidget {
  const _Ask(this.title, this.item);
  final Title title;
  final VideoItem item;

  @override
  State<_Ask> createState() => _AskState();
}

class _AskState extends State<_Ask> {
  late final Future<Space> _room = library.downloads.room(widget.item);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _room,
    builder: (context, s) {
      final room = s.data;
      final after = room == null ? 0 : room.free - room.size;
      final fits = room != null && !room.away && !room.tooBig && after >= spareBytes;
      final elsewhere = library.downloadPlace == null ? null : library.downloadPlaceName ?? 'the chosen drive';
      final device = elsewhere ?? (Platform.isAndroid ? 'this device' : 'this computer');
      Widget warn(String text) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Text(text, style: Type.body.copyWith(color: warning)),
      );
      return ChoiceDialog(
        title: 'Download ${widget.title.name}${widget.item.isEpisode ? '  ${widget.item.code}' : ''}',
        body: [
          if (s.hasError)
            const Text('The server can\'t be reached, so it can\'t be downloaded now.', style: Type.body)
          else if (room == null)
            const Text('Checking the space…', style: Type.body)
          else if (room.away)
            warn('$device is not connected. Plug it in, or choose another place under Settings, Downloads.')
          else ...[
            if (elsewhere != null) _line('Save to', elsewhere),
            _line('Size of the file', sizeText(room.size)),
            _line('Free on $device', sizeText(room.free)),
            _line('Left after download', after < 0 ? 'Not enough' : sizeText(after)),
            if (room.tooBig)
              warn(
                '$device is formatted as FAT32, which can\'t hold files over 4 GB. '
                'Choose another place under Settings, Downloads, or format the drive as exFAT (this erases it).',
              )
            else if (!fits)
              warn('There is not enough space. Kodix leaves ${sizeText(spareBytes)} free.'),
            if (room.unsure)
              warn('Kodix can\'t tell how $device is formatted. If it is FAT32, this file over 4 GB will fail.'),
          ],
        ],
        actions: [
          if (fits)
            PillButton(
              label: 'Download',
              icon: Icons.download,
              primary: true,
              autofocus: true,
              onPressed: () => Navigator.pop(context, room.size),
            ),
          PillButton(key: ValueKey(fits), label: 'Cancel', autofocus: !fits, onPressed: () => Navigator.pop(context)),
        ],
      );
    },
  );

  Widget _line(String name, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(child: Text(name, style: Type.body)),
        const SizedBox(width: 12),
        Text(value, style: Type.label.copyWith(fontSize: 16)),
      ],
    ),
  );
}

class ChoiceDialog extends StatelessWidget {
  const ChoiceDialog({super.key, required this.title, required this.body, required this.actions});
  final String title;
  final List<Widget> body, actions;

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: surface,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Type.row),
            const SizedBox(height: 16),
            ...body,
            const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, children: actions),
          ],
        ),
      ),
    ),
  );
}
