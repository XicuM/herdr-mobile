import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import '../../models/delivery.dart';
import '../../models/transcript.dart';
import '../../services/attached_image.dart';

/// The files an agent sent, for its chat to show, and what can be done with them.
class ChatFiles {
  const ChatFiles(this.list,
      {required this.download,
      required this.cancel,
      required this.open,
      required this.seen,
      required this.cached,
      required this.load,
      required this.measure,
      required this.view});
  final List<Delivery> list;
  final void Function(Delivery d) download;
  final void Function(Delivery d) cancel;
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

/// Download (showing a cancelable progress wheel while fetching), then Install (an APK, on Android)
/// or Open, and Share.
class FileActions extends StatelessWidget {
  const FileActions(
    this.d, {
    super.key,
    required this.download,
    required this.cancel,
    required this.open,
    this.offline = false,
  });
  final Delivery d;
  final void Function(Delivery d) download;
  final void Function(Delivery d) cancel;
  final void Function(Delivery d, {bool share}) open;
  final bool offline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([d.progress, d.gone, d.localPath]),
        builder: (context, _) {
          if (d.progress.value case final progress?) {
            return SizedBox(
              width: 44,
              height: 44,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.square(
                    dimension: 36,
                    child: CircularProgressIndicator(
                      value: progress > 0 ? progress : null,
                      strokeWidth: 3,
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.commonStopDownload,
                    icon: const Icon(Icons.stop_rounded, size: 18),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                    onPressed: () => cancel(d),
                  ),
                ],
              ),
            );
          }
          if (d.gone.value) {
            final scheme = Theme.of(context).colorScheme;
            return Text(context.l10n.fileNoLongerThere,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant));
          }
          final ready = (d.path != null && File(d.path!).existsSync()) || (d.machine == 'local' && !Platform.isAndroid);
          if (ready) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.tonal(
                  onPressed: () => open(d),
                  child: Text(d.isApk && Platform.isAndroid ? context.l10n.commonInstall : context.l10n.commonOpen),
                ),
                if (Platform.isAndroid)
                  IconButton(
                    tooltip: context.l10n.commonShare,
                    icon: const Icon(Icons.share_outlined, size: 20),
                    onPressed: () => open(d, share: true),
                  ),
              ],
            );
          }
          return IconButton.filledTonal(
            tooltip: context.l10n.commonDownload,
            icon: const Icon(Icons.download_rounded, size: 20),
            onPressed: offline ? null : () => download(d),
          );
        },
      );
}

/// A file the agent sent, in its chat where it was sent: a picture shows as a clean preview bubble,
/// anything else says what it is with a download button.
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
  bool _loading = false;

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
      if (_image == null && !_loading) _load();
    }
  }

  void _load() {
    if (!isImageName(widget.d.name)) return;
    _image = _shown(widget.files.cached(widget.d));
    if (_image != null || widget.offline) return;
    _loading = true;
    widget.files.load(widget.d).then((bytes) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_shown(bytes) != null) _image = bytes;
      });
    });
  }

  static Uint8List? _shown(Uint8List? bytes) => bytes != null && AttachedImage.mimeOf(bytes) != null ? bytes : null;

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (isImageName(d.name)) {
      if (_image case final bytes?) {
        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Card.filled(
              color: scheme.surfaceContainerHigh,
              margin: const EdgeInsets.symmetric(vertical: 8),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => widget.files.view(d, bytes),
                    child: Semantics(
                      label: d.name,
                      image: true,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 320),
                        child: Image(
                          image: ResizeImage(
                            MemoryImage(bytes),
                            width: (320 * MediaQuery.devicePixelRatioOf(context)).round(),
                            policy: ResizeImagePolicy.fit,
                          ),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                  if (d.title?.isNotEmpty == true)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Text(d.title!, style: theme.textTheme.bodyMedium),
                    ),
                ],
              ),
            ),
          ),
        );
      }
      if (_loading) {
        return Align(
          alignment: Alignment.centerLeft,
          child: Card.filled(
            color: scheme.surfaceContainerHigh,
            margin: const EdgeInsets.symmetric(vertical: 8),
            clipBehavior: Clip.antiAlias,
            child: const SizedBox(
              width: 240,
              height: 160,
              child: Center(
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            ),
          ),
        );
      }
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Card.filled(
          color: scheme.surfaceContainerHigh,
          margin: const EdgeInsets.symmetric(vertical: 8),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Icon(
                  d.isApk ? Icons.android : isImageName(d.name) ? Icons.image_outlined : Icons.insert_drive_file_outlined,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(d.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                      if (d.detail.isNotEmpty)
                        Text(
                          d.detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FileActions(
                  d,
                  download: widget.files.download,
                  cancel: widget.files.cancel,
                  open: widget.files.open,
                  offline: widget.offline,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
