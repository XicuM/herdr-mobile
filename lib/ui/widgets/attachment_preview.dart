import 'dart:convert';
import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import '../../services/attached_image.dart';

/// A file waiting in the message box to go with the message.
class Attachment {
  Attachment(this.file);

  final AttachedFile file;

  /// Where it is on the agent's machine, once uploaded.
  String? path;

  late final bool isImage = AttachedImage.mimeOf(file.bytes) != null;

  /// What it says when it is text, else null.
  late final String? text = () {
    if (isImage || file.bytes.contains(0)) return null;
    try {
      return utf8.decode(file.bytes);
    } on FormatException {
      return null;
    }
  }();

  String get size {
    final n = file.bytes.length;
    if (n < 1024) return '$n B';
    if (n < 1024 * 1024) return '${(n / 1024).round()} KB';
    return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// The files that go with the message, above its box: images as thumbnails, others by name and size.
/// Tapping one opens it ([onOpen]), when it is an image or text; its ✕ takes it out ([onRemove]).
class AttachmentPreviews extends StatelessWidget {
  const AttachmentPreviews({super.key, required this.attachments, required this.onOpen, required this.onRemove});

  final List<Attachment> attachments;
  final ValueChanged<Attachment> onOpen;
  final ValueChanged<Attachment> onRemove;

  static const _height = 72.0;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: _height + 8,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          itemCount: attachments.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, i) => _tile(context, attachments[i]),
        ),
      );

  Widget _tile(BuildContext context, Attachment a) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final uploading = a.path == null;
    final opens = a.isImage || a.text != null;
    return Material(
      key: ObjectKey(a),
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: opens ? () => onOpen(a) : null,
        child: Stack(
          children: [
            if (a.isImage)
              Semantics(
                label: a.file.name,
                image: true,
                child: Ink.image(
                  width: 112,
                  height: _height,
                  fit: BoxFit.cover,
                  // Decoded near the size it's shown at: a photo's full size is tens of MB.
                  image: ResizeImage(
                    MemoryImage(a.file.bytes),
                    width: (112 * MediaQuery.devicePixelRatioOf(context)).round(),
                  ),
                  onImageError: (_, __) {},
                ),
              )
            else
              Container(
                width: 208,
                height: _height,
                padding: const EdgeInsets.fromLTRB(12, 0, 44, 0),
                child: Row(
                  children: [
                    Icon(a.text != null ? Icons.description_outlined : Icons.insert_drive_file_outlined,
                        color: scheme.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(a.file.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
                          Text(a.size,
                              maxLines: 1,
                              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (uploading)
              Positioned.fill(
                child: ColoredBox(
                  color: scheme.surface.withValues(alpha: 0.6),
                  child: const Center(
                    child: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                ),
              ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                tooltip: context.l10n.attachRemove(a.file.name),
                constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                padding: EdgeInsets.zero,
                icon: CircleAvatar(
                  radius: 12,
                  backgroundColor: scheme.inverseSurface,
                  child: Icon(Icons.close, size: 16, color: scheme.onInverseSurface),
                ),
                onPressed: () => onRemove(a),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An attached image, whole, to pinch and drag.
class AttachedImageView extends StatelessWidget {
  const AttachedImageView({super.key, required this.file, this.actions});

  final AttachedFile file;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis), actions: actions),
        body: SizedBox.expand(
          child: InteractiveViewer(
            maxScale: 8,
            child: Image.memory(
              file.bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Center(child: Text(context.l10n.attachCantShowImage)),
            ),
          ),
        ),
      );
}
