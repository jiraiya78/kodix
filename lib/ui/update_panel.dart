import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/updater.dart';
import '../data/version.dart';
import 'theme.dart';
import 'widgets.dart';

/// This version, and the way to a newer one.
class UpdatePanel extends StatelessWidget {
  const UpdatePanel({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([updater, library]),
    builder: (context, _) {
      final u = updater, next = u.update;
      final text = switch (u.stage) {
        UpdateStage.idle => 'Updates come from github.com/$updateRepository.',
        UpdateStage.checking => 'Looking for a new version',
        UpdateStage.current => 'This is the newest version.',
        UpdateStage.available => 'Version ${next!.version} is ready to download (${(next.size / 1e6).round()} MB).',
        UpdateStage.downloading => 'Downloading version ${next!.version}: ${(u.progress * 100).round()}%',
        UpdateStage.installing => 'Installing version ${next!.version}',
        UpdateStage.failed => u.problem,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Kodix $appVersion', style: Type.row),
          const SizedBox(height: 6),
          Text(text, style: u.stage == UpdateStage.failed ? Type.small.copyWith(color: warning) : Type.small),
          if (next != null && next.notes.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(next.notes, maxLines: 8, overflow: TextOverflow.ellipsis, style: Type.small),
          ],
          if (u.stage == UpdateStage.downloading) ...[const SizedBox(height: 12), ProgressLine(u.progress)],
          const SizedBox(height: 16),
          // The button stays in place while busy, so that a remote does not lose its spot.
          PillButton(
            label: u.busy
                ? 'Please wait'
                : next != null
                ? 'Update now'
                : 'Check for updates',
            primary: next != null && !u.busy,
            onPressed: u.busy
                ? () {}
                : next != null
                ? u.start
                : u.check,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Choice(
                label: 'Check when Kodix starts',
                selected: library.autoUpdate,
                onPressed: () => library.setAutoUpdate(true),
              ),
              Choice(label: 'Only when I ask', selected: !library.autoUpdate, onPressed: () => library.setAutoUpdate(false)),
            ],
          ),
        ],
      );
    },
  );
}
