import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../net/device.dart';
import 'download_button.dart';
import 'theme.dart';
import 'widgets.dart';

/// Where downloads go, chosen once. Shown only where there can be a choice.
class StorageChoice extends StatefulWidget {
  const StorageChoice({super.key});

  @override
  State<StorageChoice> createState() => _StorageChoiceState();
}

class _StorageChoiceState extends State<StorageChoice> {
  var _drives = <(Storage, int)>[];

  @override
  void initState() {
    super.initState();
    _look();
  }

  /// Drives come and go, so they are asked for each time Settings opens.
  Future<void> _look() async {
    final found = [for (final s in await storages()) (s, await freeBytes(s.path))];
    if (mounted) setState(() => _drives = found);
  }

  @override
  Widget build(BuildContext context) {
    if (_drives.isEmpty) return const SizedBox.shrink();
    final chosen = library.downloadPlace;
    final away = chosen != null && !_drives.any((d) => d.$1.path == chosen);
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Save downloads to', style: Type.row),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (s, free) in _drives)
                Choice(
                  label: '${s.name}  ·  ${sizeText(free)} free${s.fat32 == true ? '  ·  FAT32' : ''}',
                  selected: s.removable ? chosen == s.path : chosen == null,
                  onPressed: () {
                    setState(() => library.setDownloadPlace(s.removable ? s.path : null, s.removable ? s.name : null));
                    _look();
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            away
                ? '${library.downloadPlaceName ?? 'The chosen drive'} is not connected. Plug it in or choose another place.'
                : _drives.length == 1
                ? 'Plug in a USB drive or SD card to keep downloads there instead.'
                : 'Used for new downloads; earlier ones stay where they are. '
                      'FAT32 drives can\'t hold files over 4 GB. Removing Kodix removes its downloads from the drive too.',
            style: Type.small,
          ),
        ],
      ),
    );
  }
}
