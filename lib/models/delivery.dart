import 'dart:convert';
import 'package:flutter/foundation.dart';

/// A file an agent sent the user (via `herdr-mobile.deliver` label or `tools/herdr-send`),
/// or a binary file tapped in the terminal, offered until opened or dismissed.
class Delivery {
  Delivery({
    required this.machine,
    required this.id,
    this.labelKey = '',
    required this.remotePath,
    required this.name,
    required this.mime,
    this.size = 0,
    this.title,
    this.paneId,
  });

  /// The label an agent offers a file with, a `.<id>` after it.
  static const label = 'herdr-mobile.deliver';

  final String machine;
  final String id;

  /// The terminal label key holding this delivery (`herdr-mobile.deliver.<id>`), or empty for ad-hoc taps.
  final String labelKey;
  final String remotePath;
  final String name;
  final String mime;

  /// In bytes; 0 while unknown, as when the label is only a path.
  int size;
  final String? title;

  /// The sending agent's pane; null if offered on every pane.
  final String? paneId;

  /// How much has arrived (0–1) while downloading, else null.
  final progress = ValueNotifier<double?>(null);

  /// It wasn't there when asked for.
  final gone = ValueNotifier<bool>(false);

  /// When it was sent: by its id, which starts with the computer's time in seconds, as `tools/herdr-send` and
  /// the skill (`FileSkill`) make it; else when the phone first saw it, which the client fills in.
  late DateTime? sentAt = _idTime(id);

  static DateTime? _idTime(String id) {
    final s = int.tryParse(RegExp(r'^\d{10}(?!\d)').stringMatch(id) ?? '');
    // The end of that second, so it's after the command that sent it.
    return s == null ? null : DateTime.fromMillisecondsSinceEpoch(s * 1000 + 999);
  }

  /// Where it was saved locally, so opening it again doesn't fetch it again.
  final localPath = ValueNotifier<String?>(null);

  String? get path => localPath.value;
  set path(String? value) => localPath.value = value;

  bool get isApk => mime == 'application/vnd.android.package-archive';

  String get sizeLabel {
    if (size <= 0) return '';
    if (size >= 1 << 30) return '${(size / (1 << 30)).toStringAsFixed(1)} GB';
    if (size >= 1 << 20) return '${(size / (1 << 20)).toStringAsFixed(1)} MB';
    if (size >= 1 << 10) return '${(size / (1 << 10)).round()} KB';
    return '$size B';
  }

  /// The title, then its size: what the alert and the card say under its name.
  String get detail => [if (title?.isNotEmpty == true) title!, if (sizeLabel.isNotEmpty) sizeLabel].join(' · ');

  static String mimeForName(String name) {
    final dot = name.lastIndexOf('.');
    final ext = dot >= 0 ? name.substring(dot).toLowerCase() : '';
    return switch (ext) {
      '.apk' => 'application/vnd.android.package-archive',
      '.pdf' => 'application/pdf',
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.svg' => 'image/svg+xml',
      '.mp4' => 'video/mp4',
      '.mov' => 'video/quicktime',
      '.webm' => 'video/webm',
      '.mp3' => 'audio/mpeg',
      '.wav' => 'audio/wav',
      '.ogg' => 'audio/ogg',
      '.zip' => 'application/zip',
      '.tar' => 'application/x-tar',
      '.gz' || '.tgz' => 'application/gzip',
      '.json' => 'application/json',
      '.csv' => 'text/csv',
      '.md' || '.txt' || '.log' => 'text/plain',
      '.html' || '.htm' => 'text/html',
      '.xml' => 'application/xml',
      '.doc' => 'application/msword',
      '.docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      '.xls' => 'application/vnd.ms-excel',
      '.xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      '.ppt' => 'application/vnd.ms-powerpoint',
      '.pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      _ => 'application/octet-stream',
    };
  }

  static bool isBinaryName(String name) {
    final lower = name.toLowerCase();
    const exts = [
      '.apk', '.pdf', '.png', '.jpg', '.jpeg', '.webp', '.gif',
      '.mp4', '.mov', '.webm', '.mp3', '.wav', '.ogg',
      '.zip', '.tar', '.gz', '.tgz',
      '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.dmg', '.deb', '.appimage',
    ];
    return exts.any(lower.endsWith);
  }

  static String _basename(String path) {
    final slash = path.lastIndexOf('/');
    return slash >= 0 ? path.substring(slash + 1) : path;
  }

  /// Parses a delivery from a terminal's label (`key` is `herdr-mobile.deliver` or `herdr-mobile.deliver.<id>`).
  /// Accepts either a JSON object (`{id, path, name, size, mime, title}`) or a plain file path.
  static Delivery? fromLabel(String machine, String paneId, String labelKey, String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    const prefix = '$label.';
    final fallbackId = labelKey.startsWith(prefix) ? labelKey.substring(prefix.length) : '';
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map) return null;
        final path = decoded['path'];
        if (path is! String || path.trim().isEmpty) return null;
        final remotePath = path.trim();
        final rawName = decoded['name'];
        final name = rawName is String && rawName.trim().isNotEmpty ? rawName.trim() : _basename(remotePath);
        final rawId = decoded['id'];
        final id = rawId is String && rawId.trim().isNotEmpty
            ? rawId.trim()
            : (fallbackId.isNotEmpty ? fallbackId : remotePath);
        final rawSize = decoded['size'];
        final size = rawSize is num ? rawSize.toInt() : 0;
        final rawMime = decoded['mime'];
        final mime = rawMime is String && rawMime.trim().isNotEmpty ? rawMime.trim() : mimeForName(name);
        final rawTitle = decoded['title'];
        final title = rawTitle is String && rawTitle.trim().isNotEmpty ? rawTitle.trim() : null;
        return Delivery(
          machine: machine,
          id: id,
          labelKey: labelKey,
          remotePath: remotePath,
          name: name,
          mime: mime,
          size: size,
          title: title,
          paneId: paneId,
        );
      } catch (_) {
        return null;
      }
    }
    final name = _basename(trimmed);
    return Delivery(
      machine: machine,
      id: fallbackId.isNotEmpty ? fallbackId : trimmed,
      labelKey: labelKey,
      remotePath: trimmed,
      name: name,
      mime: mimeForName(name),
      paneId: paneId,
    );
  }
}
