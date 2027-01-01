import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import '../l10n/l10n.dart';

/// Each status's dot colour, and how it reads in text.
enum AgentStatus {
  working(Color(0xFFF9E2AF), 'Working…'), // yellow
  blocked(Color(0xFFF38BA8), 'Needs you'), // red
  monitoring(Color(0xFF89DCEB), 'Monitoring…'), // sky: its turn is over but a background shell it started runs on
  done(Color(0xFFA6E3A1), 'Done'), // green
  idle(Color(0xFF6C7086), 'Idle'), // overlay grey
  unknown(Color(0xFF6C7086), ''); // no agent: idle's grey, but the dot is hollow

  const AgentStatus(this.color, this.label);
  final Color color;
  final String label;

  /// Localized display label for this status.
  String localizedLabel(AppLocalizations l10n) => switch (this) {
        working => l10n.statusWorking,
        blocked => l10n.statusBlocked,
        monitoring => l10n.statusMonitoring,
        done => l10n.statusDone,
        idle => l10n.statusIdle,
        unknown => '',
      };

  static const draftColor = Color(0xFFFAB387); // peach

  /// Its colour as text or a mark on the theme's surface: as is in dark, and in light its hue at tone 40,
  /// as the theme's own colours, since the pastel shades fade into a light surface.
  Color on(BuildContext context) => readable(context, color);

  /// [on], for a colour of the palette that's no status.
  static Color readable(BuildContext context, Color color) => readableOn(Theme.of(context).brightness, color);

  /// The green of what's connected, added or to push.
  static Color green(Brightness brightness) => readableOn(brightness, done.color);

  static Color readableOn(Brightness brightness, Color color) {
    if (brightness == Brightness.dark) return color;
    final hct = Hct.fromInt(color.value);
    return Color(TonalPalette.of(hct.hue, hct.chroma).get(40));
  }

  static AgentStatus fromString(String? status) =>
      values.where((s) => s.name == status?.toLowerCase()).firstOrNull ?? unknown;
}

/// Filled in the status color; hollow when there's no agent.
class StatusDot extends StatelessWidget {
  final String? status;
  final double size;

  const StatusDot(this.status, {super.key, this.size = 8});

  @override
  Widget build(BuildContext context) {
    final s = AgentStatus.fromString(status);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: s == AgentStatus.unknown ? null : s.on(context),
        border: Border.all(color: s.on(context), width: 1.5),
      ),
    );
  }
}

/// Herdr's status marks: a ring spinning while it works or monitors, a filled dot when it's done or needs you, a still
/// ring while it idles, and nothing with no agent.
class StatusGlyph extends StatelessWidget {
  final String? status;
  final double size;

  const StatusGlyph(this.status, {super.key, this.size = 12});

  @override
  Widget build(BuildContext context) {
    final s = AgentStatus.fromString(status);
    return SizedBox.square(
      dimension: size,
      child: switch (s) {
        AgentStatus.unknown => null,
        AgentStatus.working || AgentStatus.monitoring =>
          CircularProgressIndicator(strokeWidth: size / 6, color: s.on(context)),
        AgentStatus.done || AgentStatus.blocked =>
          DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: s.on(context))),
        _ => DecoratedBox(
            decoration:
                BoxDecoration(shape: BoxShape.circle, border: Border.all(color: s.on(context), width: size / 6))),
      },
    );
  }
}
