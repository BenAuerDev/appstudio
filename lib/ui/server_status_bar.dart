import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shad/shad.dart';

import '../process/database_repair_view.dart';
import '../process/full_restart_view.dart';
import '../runner/server_status.dart';
import '../theme/app_theme.dart';
import '../widgets/first_that_fits.dart';
import 'reset_database_dialog.dart';
import 'server_status_indicator.dart';

/// The toolbar's status, with a way out beside it while the server is down:
/// **View Logs**, which opens the server log, and **Try Again**, a Full
/// Restart.
///
/// A stopped server is almost always a failed one — Full Restart replaced the
/// only control that stopped it on purpose — and the two things a user wants
/// then are why, and another go. Both already existed (Logs → Show Logs, the
/// Full Restart icon), but neither says so next to the red square.
///
/// **Reset Database takes Try Again's place when the local database is
/// damaged** ([DatabaseRepairView]): another go would fail the same way, and
/// the reset — behind a confirmation, since it deletes the data — is the go
/// that can work.
///
/// The buttons fold to icons when the status area is too narrow for their
/// labels, so they fit in the [StudioToolbar.minStatusWidth] the toolbar keeps
/// for the status in every state. The stopped messages are all short, which
/// is what leaves room for them.
class ServerStatusBar extends StatelessWidget {
  const ServerStatusBar({
    super.key,
    required this.status,
    required this.process,
    required this.database,
    required this.onViewLogs,
  });

  final ServerStatusView status;
  final FullRestartView process;
  final DatabaseRepairView database;
  final VoidCallback onViewLogs;

  @override
  Widget build(BuildContext context) {
    final indicator = ServerStatusIndicator(status: status);

    return ListenableBuilder(
      listenable: Listenable.merge([status, process, database]),
      builder: (context, _) {
        final stopped = status.serverStatus.kind == ServerStatusKind.stopped &&
            !process.isTransitioning;
        final damaged = database.databaseIsDamaged;
        final retry = damaged
            ? () => unawaited(confirmDatabaseReset(context, database))
            : () => unawaited(process.restart());
        final onRetry = process.canRestart ? retry : null;
        final retryLabel = damaged ? 'Reset Database' : 'Try Again';
        final retryIcon =
            damaged ? LucideIcons.databaseBackup : LucideIcons.rotateCcw;

        return LayoutBuilder(
          builder: (context, constraints) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Always the same slot, so the indicator keeps its state when the
              // actions come and go. Flexible while alone, so a long busy
              // message ellipsizes; sized to itself beside the actions, which
              // take whatever is left — the stopped messages are all short. The
              // longest, "Database error", still ellipsizes rather than push
              // the actions' icon form out of the status's minimum width.
              Flexible(
                flex: stopped ? 0 : 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: stopped
                        ? math.max(
                            0,
                            constraints.maxWidth - 12 - _compactActionsWidth,
                          )
                        : double.infinity,
                  ),
                  child: indicator,
                ),
              ),
              if (stopped) ...[
                const SizedBox(width: 12),
                Flexible(
                  child: FirstThatFits(
                    children: [
                      for (final compact in const [false, true])
                        _RecoveryActions(
                          onViewLogs: onViewLogs,
                          onRetry: onRetry,
                          retryLabel: retryLabel,
                          retryIcon: retryIcon,
                          compact: compact,
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// The two actions as icon buttons, and the gap between them.
  static const _compactActionsWidth = 2 * kToolbarIconButtonSize + 8;
}

class _RecoveryActions extends StatelessWidget {
  const _RecoveryActions({
    required this.onViewLogs,
    required this.onRetry,
    required this.retryLabel,
    required this.retryIcon,
    required this.compact,
  });

  final VoidCallback onViewLogs;

  /// Try Again, or Reset Database when a retry cannot work.
  final VoidCallback? onRetry;
  final String retryLabel;
  final IconData retryIcon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _action(
          label: 'View Logs',
          icon: LucideIcons.scrollText,
          primary: false,
          onPressed: onViewLogs,
        ),
        const SizedBox(width: 8),
        _action(
          label: retryLabel,
          icon: retryIcon,
          primary: true,
          onPressed: onRetry,
        ),
      ],
    );
  }

  Widget _action({
    required String label,
    required IconData icon,
    required bool primary,
    required VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    if (compact) {
      // Icon-only, so the tooltip carries the name.
      final button = primary
          ? ShadIconButton(
              semanticLabel: label,
              enabled: enabled,
              onPressed: onPressed,
              width: kToolbarIconButtonSize,
              height: kToolbarIconButtonSize,
              icon: Icon(icon, size: 16),
            )
          : ShadIconButton.outline(
              semanticLabel: label,
              enabled: enabled,
              onPressed: onPressed,
              width: kToolbarIconButtonSize,
              height: kToolbarIconButtonSize,
              icon: Icon(icon, size: 16),
            );
      return ShadTooltip(
        builder: (context) => Text(label),
        child: ShadGestureDetector(child: button),
      );
    }
    final text = Text(label);
    return primary
        ? ShadButton(
            size: ShadButtonSize.sm,
            enabled: enabled,
            onPressed: onPressed,
            child: text,
          )
        : ShadButton.outline(
            size: ShadButtonSize.sm,
            enabled: enabled,
            onPressed: onPressed,
            child: text,
          );
  }
}
