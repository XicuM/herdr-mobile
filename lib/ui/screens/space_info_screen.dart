import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../models/session.dart';
import '../../services/herdr_client.dart';
import '../widgets/workspaces.dart';

/// WhatsApp-style info page for a space: shows its icon, name, folder/git details,
/// and lets the user rename the space, pick a local image or emoji icon (without
/// modifying the repository's `logo.*`), reset the icon, or close the space.
class SpaceInfoScreen extends StatelessWidget {
  final HerdrClientService client;
  final String machine;
  final String workspaceId;
  final VoidCallback? onClosed;
  final Future<Uint8List?> Function()? pickImage;

  const SpaceInfoScreen({
    super.key,
    required this.client,
    required this.machine,
    required this.workspaceId,
    this.onClosed,
    this.pickImage,
  });

  static const int _maxFallbackBytes = 2 * 1024 * 1024;

  static Future<Uint8List?> _resizeIcon(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 256);
      try {
        final frame = await codec.getNextFrame();
        try {
          final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) return data.buffer.asUint8List();
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      // Non-raster bytes or headless decoding failure: keep the original bytes if small enough.
    }
    if (bytes.length > _maxFallbackBytes) return null;
    return bytes;
  }

  Future<Uint8List?> _defaultPickImage() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return client.pickImage();
    }
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'images', extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp']),
      ],
    );
    if (file == null) return null;
    return file.readAsBytes();
  }

  Future<void> _rename(BuildContext context, WorkspaceModel ws) async {
    final l10n = context.l10n;
    final name = await prompt(
      context,
      l10n.wsRenameSpace,
      l10n.wsSpaceName,
      initial: ws.name,
      hint: ws.label,
    );
    if (name != null && name != ws.name) {
      await client.renameWorkspace(ws.id, name, on: machine);
    }
  }

  Future<void> _pickEmoji(BuildContext context, WorkspaceModel ws) async {
    final controller = TextEditingController(text: client.spaceEmoji(machine, ws.id) ?? '');
    final res = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.spaceChooseEmoji),
        content: TextField(
          controller: controller,
          autofocus: true,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 28),
          decoration: InputDecoration(
            labelText: dialogContext.l10n.commonIcon,
            hintText: '✨',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(dialogContext.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(dialogContext.l10n.commonOk),
          ),
        ],
      ),
    );
    if (res == null) return;
    client.setSpaceEmoji(machine, ws.id, res);
  }

  Future<void> _showIconSheet(BuildContext context, WorkspaceModel ws) async {
    final l10n = context.l10n;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(l10n.spaceChooseImage),
            onTap: () => Navigator.pop(sheetContext, 'image'),
          ),
          ListTile(
            leading: const Icon(Icons.emoji_emotions_outlined),
            title: Text(l10n.spaceChooseEmoji),
            onTap: () => Navigator.pop(sheetContext, 'emoji'),
          ),
          if (client.hasCustomSpaceIcon(machine, ws.id))
            ListTile(
              leading: const Icon(Icons.restore),
              title: Text(l10n.spaceResetIcon),
              onTap: () => Navigator.pop(sheetContext, 'reset'),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case 'image':
        final raw = await (pickImage ?? _defaultPickImage)();
        if (raw == null || raw.isEmpty) return;
        final processed = await _resizeIcon(raw);
        if (processed != null) client.setSpaceImage(machine, ws.id, processed);
      case 'emoji':
        await _pickEmoji(context, ws);
      case 'reset':
        client.resetSpaceIcon(machine, ws.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: ListenableBuilder(
        listenable: client,
        builder: (context, _) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          final l10n = context.l10n;
          final ws = client.snapshotOf(machine)?.workspaces.where((w) => w.id == workspaceId).firstOrNull;
          if (ws == null) return const SizedBox.shrink();
          final hasCustom = client.hasCustomSpaceIcon(machine, ws.id);
          final git = gitTail(ws, false, scheme, l10n: l10n);
          final folder = ws.folder.isNotEmpty ? shortPath(ws.folder) : '';
          final showMachine = client.machines.length > 1;
          return ListView(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: () => _showIconSheet(context, ws),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          ProjectIcon(
                            name: ws.git?.name ?? ws.displayName,
                            icon: client.spaceIconOf(machine, ws),
                            emoji: client.spaceEmoji(machine, ws.id),
                            cover: client.spaceImage(machine, ws.id) != null,
                            size: 96,
                          ),
                          Positioned(
                            right: -4,
                            bottom: -4,
                            child: Material(
                              color: scheme.primaryContainer,
                              shape: const CircleBorder(),
                              elevation: 1,
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Icon(
                                  Icons.edit_outlined,
                                  size: 16,
                                  color: scheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            ws.displayName,
                            style: theme.textTheme.headlineSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                        IconButton(
                          tooltip: l10n.wsRenameSpace,
                          icon: const Icon(Icons.edit_outlined, size: 20),
                          onPressed: () => _rename(context, ws),
                        ),
                      ],
                    ),
                    if (folder.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        folder,
                        style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ],
                    if (git != null) ...[
                      const SizedBox(height: 6),
                      DefaultTextStyle.merge(
                        style: theme.textTheme.bodySmall,
                        child: git,
                      ),
                    ],
                    if (showMachine) ...[
                      const SizedBox(height: 6),
                      Text(
                        client.nameOf(machine),
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(l10n.wsRenameSpace),
                onTap: () => _rename(context, ws),
              ),
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: Text(l10n.spaceChangeIcon),
                onTap: () => _showIconSheet(context, ws),
              ),
              if (hasCustom)
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: Text(l10n.spaceResetIcon),
                  onTap: () => client.resetSpaceIcon(machine, ws.id),
                ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(Icons.close, color: scheme.error),
                title: Text(l10n.terminalCloseSpace, style: TextStyle(color: scheme.error)),
                onTap: () {
                  closeWithUndo(
                    context,
                    client,
                    l10n.wsClosed,
                    ['$machine/${ws.id}'],
                    () => client.deleteWorkspace(ws.id, on: machine),
                  );
                  Navigator.pop(context);
                  onClosed?.call();
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
