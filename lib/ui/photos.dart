import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app.dart';
import '../data/models.dart';
import '../net/files.dart';
import 'theme.dart';
import 'widgets.dart';
import 'window_frame.dart';

/// Small copies kept on this device, so an album opens instantly the second time.
class Thumbs {
  static final _jobs = Queue<Future<void> Function()>();
  static int _running = 0;

  static File _file(String path) =>
      File(p.join(library.root.path, 'thumbs', '${path.toLowerCase().codeUnits.fold(7, (h, c) => (h * 31 + c) & 0x1fffffffffffff)}.png'));

  static Future<File?> get(String path, bool Function() wanted) async {
    final f = _file(path);
    if (await f.exists()) return f;
    final done = Completer<File?>();
    // Newest request first: that is the row on screen.
    _jobs.addFirst(() async {
      try {
        if (!wanted()) return done.complete(null);
        final codec = await ui.instantiateImageCodec(await readWhole(path), targetWidth: 420);
        final image = (await codec.getNextFrame()).image;
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        codec.dispose();
        await f.parent.create(recursive: true);
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsBytes(png!.buffer.asUint8List());
        await tmp.rename(f.path);
        done.complete(f);
      } on Exception catch (e) {
        debugPrint('Thumbnail $path: $e');
        done.complete(null);
      }
    });
    _pump();
    return done.future;
  }

  static void _pump() {
    while (_running < 4 && _jobs.isNotEmpty) {
      _running++;
      _jobs.removeFirst()().whenComplete(() {
        _running--;
        _pump();
      });
    }
  }
}

class _Thumb extends StatefulWidget {
  const _Thumb(this.path, {super.key});
  final String path;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  File? _file;

  @override
  void initState() {
    super.initState();
    Thumbs.get(widget.path, () => mounted).then((f) => mounted ? setState(() => _file = f) : null);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: surface,
    child: _file == null ? const SizedBox.expand() : SizedBox.expand(child: FileArt(_file!, width: 280)),
  );
}

class PhotosPage extends StatelessWidget {
  const PhotosPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final albums = library.albums;
      return RemoteScroll(builder: (scroll) => CustomScrollView(controller: scroll, 
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight + 24, context.gutter, 24),
            sliver: const SliverToBoxAdapter(child: Text('Photos', style: Type.page)),
          ),
          if (albums.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyNote('No photos yet', 'Add a photo folder in Settings. Each folder becomes an album.'),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.gutter, 0, context.gutter, 48 + context.bottomInset),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: context.compact ? 210 : 320,
                  crossAxisSpacing: 18,
                  mainAxisSpacing: 22,
                  childAspectRatio: context.compact ? .95 : 1.18,
                ),
                itemCount: albums.length,
                itemBuilder: (_, i) => _AlbumCard(albums[i], key: ValueKey(albums[i].path)),
              ),
            ),
        ],
      ));
    },
  );
}

class _AlbumCard extends StatelessWidget {
  const _AlbumCard(this.album, {super.key});
  final PhotoAlbum album;

  @override
  Widget build(BuildContext context) => Pressable(
    label: '${album.name}, ${album.photos.length} photos',
    onPressed: () => Navigator.push(context, fadeRoute<void>(_AlbumPage(album))),
    builder: (context, lit) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: AnimatedScale(
              scale: lit ? 1.04 : 1,
              duration: const Duration(milliseconds: 220),
              child: _Thumb(album.photos.first),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(album.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.label),
        Text(album.photos.length == 1 ? '1 photo' : '${album.photos.length} photos', style: Type.small),
      ],
    ),
  );
}

class _AlbumPage extends StatelessWidget {
  const _AlbumPage(this.album);
  final PhotoAlbum album;

  @override
  Widget build(BuildContext context) => BackScope(
    child: Scaffold(
      body: AmbientBackground(
        child: RemoteScroll(builder: (scroll) => CustomScrollView(controller: scroll, 
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.gutter - 12, context.topInset + 8, context.gutter, 22),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: () => Navigator.maybePop(context)),
                    const SizedBox(width: 12),
                    Expanded(child: Text(album.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.page)),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.gutter, 0, context.gutter, 48 + context.bottomInset),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: context.compact ? 130 : 240,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemCount: album.photos.length,
                itemBuilder: (context, i) => Pressable(
                  label: p.basename(album.photos[i]),
                  radius: 4,
                  autofocus: i == 0,
                  onPressed: () => Navigator.push(context, fadeRoute<void>(_Viewer(album, i))),
                  builder: (_, lit) => ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: AnimatedOpacity(
                      opacity: lit ? 1 : .92,
                      duration: const Duration(milliseconds: 140),
                      child: _Thumb(album.photos[i], key: ValueKey(album.photos[i])),
                    ),
                  ),
                ),
              ),
            ),
          ],
        )),
      ),
    ),
  );
}

ImageProvider _photo(String path) => isRemoteUrl(path) ? _ShareImage(path) : FileImage(File(path));

class _ShareImage extends ImageProvider<_ShareImage> {
  const _ShareImage(this.path);
  final String path;

  @override
  Future<_ShareImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_ShareImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
    codec: readWhole(path).then(ui.ImmutableBuffer.fromUint8List).then(decode),
    scale: 1,
  );

  @override
  bool operator ==(Object other) => other is _ShareImage && other.path == path;
  @override
  int get hashCode => path.hashCode;
}

class _Viewer extends StatefulWidget {
  const _Viewer(this.album, this.start);
  final PhotoAlbum album;
  final int start;

  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  late int _i = widget.start;
  Timer? _show;
  final _zoom = TransformationController();

  List<String> get _photos => widget.album.photos;

  ImageProvider _image(int i) {
    final view = View.of(context).physicalSize;
    return ResizeImage(_photo(_photos[i]), width: view.width.round(), height: view.height.round(), policy: ResizeImagePolicy.fit);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ahead();
  }

  @override
  void dispose() {
    _show?.cancel();
    _zoom.dispose();
    super.dispose();
  }

  // Neighbours load early, so moving on never shows a gap.
  void _ahead() {
    for (final n in [_i + 1, _i - 1]) {
      if (n >= 0 && n < _photos.length) precacheImage(_image(n), context, onError: (_, _) {});
    }
  }

  void _step(int by) {
    _zoom.value = Matrix4.identity();
    setState(() => _i = (_i + by) % _photos.length);
    _ahead();
  }

  void _slideshow() => setState(() {
    if (_show != null) {
      _show!.cancel();
      _show = null;
    } else {
      _show = Timer.periodic(const Duration(seconds: 5), (_) => _step(1));
    }
  });

  @override
  Widget build(BuildContext context) => BackScope(
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.space): _slideshow,
        const SingleActivator(LogicalKeyboardKey.select): _slideshow,
        const SingleActivator(LogicalKeyboardKey.keyF): () => setFullscreen(!fullscreen.value),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                key: ValueKey(_i),
                transformationController: _zoom,
                maxScale: 6,
                // A swipe turns the page, unless the photo is zoomed in.
                onInteractionEnd: (e) {
                  final speed = e.velocity.pixelsPerSecond.dx;
                  if (_zoom.value.getMaxScaleOnAxis() < 1.02 && speed.abs() > 300) _step(speed < 0 ? 1 : -1);
                },
                child: Image(
                  image: _image(_i),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => EmptyNote('Can\'t open this photo', p.basename(_photos[_i])),
                ),
              ),
              Positioned(
                left: context.gutter - 12,
                top: context.topInset + 8,
                child: RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: () => Navigator.maybePop(context)),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 20,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    RoundButton(icon: Icons.chevron_left, label: 'Previous', onPressed: () => _step(-1)),
                    RoundButton(
                      icon: _show == null ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      label: _show == null ? 'Start slideshow' : 'Stop slideshow',
                      onPressed: _slideshow,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('${_i + 1} of ${_photos.length}', style: Type.label.copyWith(shadows: const [Shadow(blurRadius: 6)])),
                    ),
                    RoundButton(icon: Icons.chevron_right, label: 'Next', onPressed: () => _step(1)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
