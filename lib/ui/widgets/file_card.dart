import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../models/delivery.dart';
import '../../models/transcript.dart';
import '../../services/attached_image.dart';

/// The files an agent sent, for its chat to show, and what can be done with them.
class ChatFiles {
  const ChatFiles(this.list,
      {required this.open,
      required this.seen,
      required this.cached,
      required this.load,
      required this.measure,
      required this.view});
  final List<Delivery> list;
  final void Function(Delivery d, {bool share}) open;

  /// It has been on screen.
  final void Function(Delivery d) seen;
  final Uint8List? Function(Delivery d) cached;
  final Future<Uint8List?> Function(Delivery d) load;

  /// Fills in its size, when that isn't known.
  final Future<void> Function(Delivery d) measure;

  /// Shows a picture whole.
  final void Function(Delivery d, Uint8List bytes) view;
}

/// Install (an APK, on Android) or Open, which downloads it first showing how far, and Share.
class FileActions extends StatelessWidget {
  const FileActions(this.d, {super.key, required this.open, this.offline = false});
  final Delivery d;
  final void Function(Delivery d, {bool share}) open;
  final bool offline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([d.progress, d.gone]),
        builder: (context, _) {
          if (d.progress.value case final progress?) {
            return SizedBox(
              width: 72,
              height: 48,
              child: Center(child: LinearProgressIndicator(value: progress > 0 ? progress : null)),
            );
          }
          if (d.gone.value) {
            final scheme = Theme.of(context).colorScheme;
            return Text('No longer there',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant));
          }
          final can = !offline || d.path != null;
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FilledButton.tonal(
                onPressed: can ? () => open(d) : null,
                child: Text(d.isApk && Platform.isAndroid ? 'Install' : 'Open'),
              ),
              if (Platform.isAndroid)
                IconButton(
                  tooltip: 'Share',
                  icon: const Icon(Icons.share_outlined, size: 20),
                  onPressed: can ? () => open(d, share: true) : null,
                ),
            ],
          );
        },
      );
}

/// A file the agent sent, in its chat where it was sent: a picture shows, anything else says what it is.
class ChatFileCard extends StatefulWidget {
  const ChatFileCard(this.d, {super.key, required this.files, this.offline = false});
  final Delivery d;
  final ChatFiles files;
  final bool offline;

  @override
  State<ChatFileCard> createState() => _ChatFileCardState();
}

class _ChatFileCardState extends State<ChatFileCard> {
  Uint8List? _image;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.files.seen(widget.d);
    });
    _measure();
    _load();
  }

  void _measure() {
    if (widget.d.size > 0 || widget.offline) return;
    widget.files.measure(widget.d).then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(ChatFileCard old) {
    super.didUpdateWidget(old);
    if (old.offline && !widget.offline) {
      _measure();
      if (_image == null) _load();
    }
  }

  void _load() {
    if (!isImageName(widget.d.name)) return;
    _image = _shown(widget.files.cached(widget.d));
    if (_image != null || widget.offline) return;
    widget.files.load(widget.d).then((bytes) {
      if (mounted && _shown(bytes) != null) setState(() => _image = bytes);
    });
  }

  static Uint8List? _shown(Uint8List? bytes) => bytes != null && AttachedImage.mimeOf(bytes) != null ? bytes : null;

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Card.filled(
          color: scheme.surfaceContainerHigh,
          margin: const EdgeInsets.symmetric(vertical: 8),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_image case final bytes?)
                InkWell(
                  onTap: () => widget.files.view(d, bytes),
                  child: Semantics(
                    label: d.name,
                    image: true,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: Image(
                        image: ResizeImage(MemoryImage(bytes),
                            width: (480 * MediaQuery.devicePixelRatioOf(context)).round(),
                            policy: ResizeImagePolicy.fit),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(d.isApk ? Icons.android : isImageName(d.name) ? Icons.image_outlined : Icons.insert_drive_file_outlined,
                        color: scheme.onSurfaceVariant),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(d.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                          if (d.detail.isNotEmpty)
                            Text(d.detail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FileActions(d, open: widget.files.open, offline: widget.offline),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
