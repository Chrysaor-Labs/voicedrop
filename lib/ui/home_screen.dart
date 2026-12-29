import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../models/action_item.dart';
import '../../state/voicedrop_controller.dart';
import '../../theme/voicedrop_theme.dart';
import 'widgets/action_item_card.dart';
import 'widgets/edit_task_sheet.dart';
import 'widgets/quick_dump_sheet.dart';
import 'widgets/settings_sheet.dart';
import 'widgets/voice_dock.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final VoiceDropController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  VoiceDropController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only stop/clean up on paused/detached so OS permission dialogs (inactive)
    // do not interrupt first-time microphone authorization.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      controller.handleAppBackgrounded();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final palette = VoiceDropTheme.of(context);
        final pending = controller.filteredPendingTasks;
        final completed = controller.filteredCompletedTasks;
        final hasAnyVisible = pending.isNotEmpty ||
            (completed.isNotEmpty &&
                (controller.filter == TaskFilter.done ||
                    controller.showCompleted));

        return Scaffold(
          backgroundColor: palette.background,
          body: Stack(
            children: [
              CustomScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverToBoxAdapter(
                    child: _TopHeader(
                      controller: controller,
                      onOpenSettings: () => _openSettings(context),
                    ),
                  ),
                  if (controller.bannerMessage != null)
                    SliverToBoxAdapter(
                      child: _NoticeBanner(
                        message: controller.bannerMessage!,
                        onDismiss: controller.clearBanner,
                      ),
                    ),
                  if (controller.isLoading)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(child: CupertinoActivityIndicator()),
                    )
                  else if (!hasAnyVisible)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _EmptyState(
                        filter: controller.filter,
                        onTrySample: () async {
                          final added = await controller.loadSampleVoiceDump();
                          if (context.mounted && added > 0) {
                            _showFeedback(
                              context,
                              'Added $added items from sample note',
                            );
                          }
                        },
                        onQuickType: () => _openQuickDump(context),
                      ),
                    )
                  else ...[
                    if (pending.isNotEmpty)
                      SliverList.builder(
                        itemCount: pending.length,
                        itemBuilder: (context, index) {
                          final item = pending[index];
                          return ActionItemCard(
                            item: item,
                            onToggleDone: () =>
                                controller.toggleTaskDone(item.id),
                            onTapEdit: () => _openEditSheet(context, item),
                            onDismissComplete: () =>
                                controller.toggleTaskDone(item.id),
                            onDismissDelete: () =>
                                _deleteWithUndo(context, item),
                          );
                        },
                      ),
                    if (completed.isNotEmpty)
                      SliverToBoxAdapter(
                        child: _CompletedSectionHeader(
                          count: completed.length,
                          expanded: controller.filter == TaskFilter.done ||
                              controller.showCompleted,
                          forceExpanded: controller.filter == TaskFilter.done,
                          onToggleExpand: controller.toggleShowCompleted,
                          onClearCompleted: controller.clearCompleted,
                        ),
                      ),
                    if (completed.isNotEmpty &&
                        (controller.filter == TaskFilter.done ||
                            controller.showCompleted))
                      SliverList.builder(
                        itemCount: completed.length,
                        itemBuilder: (context, index) {
                          final item = completed[index];
                          return ActionItemCard(
                            item: item,
                            onToggleDone: () =>
                                controller.toggleTaskDone(item.id),
                            onTapEdit: () => _openEditSheet(context, item),
                            onDismissComplete: () =>
                                controller.toggleTaskDone(item.id),
                            onDismissDelete: () =>
                                _deleteWithUndo(context, item),
                          );
                        },
                      ),
                    const SliverToBoxAdapter(child: SizedBox(height: 160)),
                  ],
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: VoiceDock(
                  phase: controller.phase,
                  liveTranscript: controller.liveTranscript,
                  soundLevel: controller.soundLevel,
                  elapsedSeconds: controller.elapsedSeconds,
                  isAccessibleSession: controller.isAccessibleCapture,
                  errorMessage: controller.captureErrorMessage,
                  onHoldStart: controller.startHoldCapture,
                  onHoldEnd: controller.finishCapture,
                  onCancel: controller.cancelCapture,
                  onAccessibilityToggle: controller.toggleAccessibleCapture,
                  onDismissError: controller.dismissCaptureError,
                  onOpenQuickType: () => _openQuickDump(context),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _deleteWithUndo(BuildContext context, ActionItem item) async {
    await controller.deleteTask(item.id);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 102),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        content: Text('Removed "${item.title}"'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: controller.undoDelete,
        ),
      ),
    );
  }

  void _showFeedback(BuildContext context, String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 102),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _openQuickDump(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => QuickDumpSheet(
        onSubmit: (transcript) async {
          final count = await controller.submitTranscript(transcript);
          if (context.mounted && count > 0) {
            _showFeedback(
              context,
              'Captured $count item${count == 1 ? '' : 's'}',
            );
          }
          return count;
        },
      ),
    );
  }

  void _openEditSheet(BuildContext context, ActionItem item) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => EditTaskSheet(
        item: item,
        onSave: controller.updateTask,
        onDelete: () => _deleteWithUndo(context, item),
      ),
    );
  }

  void _openSettings(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SettingsSheet(controller: controller),
    );
  }
}

class _TopHeader extends StatelessWidget {
  const _TopHeader({
    required this.controller,
    required this.onOpenSettings,
  });

  final VoiceDropController controller;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final topPad = MediaQuery.viewPaddingOf(context).top;
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, topPad + 16, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _formattedDate(DateTime.now()),
                      style: textTheme.labelMedium?.copyWith(
                        color: palette.secondaryLabel,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text('VoiceDrop', style: textTheme.displaySmall),
                  ],
                ),
              ),
              Semantics(
                button: true,
                label: 'Open settings',
                child: InkResponse(
                  onTap: onOpenSettings,
                  radius: 24,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: palette.surface,
                      shape: BoxShape.circle,
                      border: Border.all(color: palette.hairline, width: 0.8),
                    ),
                    child: Icon(
                      CupertinoIcons.slider_horizontal_3,
                      color: palette.label,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final filter in TaskFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _FilterPill(
                      label: _filterLabel(filter),
                      selected: controller.filter == filter,
                      onTap: () => controller.setFilter(filter),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _filterLabel(TaskFilter filter) {
    return switch (filter) {
      TaskFilter.all => 'Inbox (${controller.pendingCount})',
      TaskFilter.today => 'Today',
      TaskFilter.urgent =>
        controller.urgentCount > 0 ? 'Urgent (${controller.urgentCount})' : 'Urgent',
      TaskFilter.done => 'Done (${controller.completedCount})',
    };
  }

  String _formattedDate(DateTime dt) {
    const weekdays = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
    const months = [
      'JAN',
      'FEB',
      'MAR',
      'APR',
      'MAY',
      'JUN',
      'JUL',
      'AUG',
      'SEP',
      'OCT',
      'NOV',
      'DEC',
    ];
    return '${weekdays[dt.weekday - 1]} · ${months[dt.month - 1]} ${dt.day}';
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 160),
          constraints: const BoxConstraints(minHeight: 38),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? palette.label : palette.surface,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: selected ? palette.label : palette.hairline,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: selected ? palette.background : palette.secondaryLabel,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _CompletedSectionHeader extends StatelessWidget {
  const _CompletedSectionHeader({
    required this.count,
    required this.expanded,
    required this.forceExpanded,
    required this.onToggleExpand,
    required this.onClearCompleted,
  });

  final int count;
  final bool expanded;
  final bool forceExpanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onClearCompleted;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 4),
      child: Row(
        children: [
          GestureDetector(
            onTap: forceExpanded ? null : onToggleExpand,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  if (!forceExpanded) ...[
                    Icon(
                      expanded
                          ? CupertinoIcons.chevron_down
                          : CupertinoIcons.chevron_right,
                      size: 14,
                      color: palette.secondaryLabel,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    'Completed ($count)',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: palette.secondaryLabel,
                        ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: onClearCompleted,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 44),
              foregroundColor: palette.secondaryLabel,
            ),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.message,
    required this.onDismiss,
  });

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.hairline),
        ),
        child: Row(
          children: [
            Icon(CupertinoIcons.info_circle, size: 18, color: palette.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 13,
                  color: palette.label,
                  height: 1.3,
                ),
              ),
            ),
            IconButton(
              onPressed: onDismiss,
              icon: Icon(CupertinoIcons.xmark, size: 16, color: palette.label),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.filter,
    required this.onTrySample,
    required this.onQuickType,
  });

  final TaskFilter filter;
  final VoidCallback onTrySample;
  final VoidCallback onQuickType;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final isInbox = filter == TaskFilter.all;

    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 150),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: palette.surface,
              shape: BoxShape.circle,
              border: Border.all(color: palette.hairline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Icon(
              CupertinoIcons.mic_fill,
              size: 28,
              color: palette.accent,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            isInbox
                ? 'Hold below to capture a thought'
                : 'Nothing in ${filter.label}',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            isInbox
                ? 'Speak naturally for as long as you need. Release when done and VoiceDrop organizes it offline.'
                : 'Switch back to Inbox or hold to record a new note below.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          if (isInbox) ...[
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: onQuickType,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 44),
                    foregroundColor: palette.label,
                    backgroundColor: palette.surface,
                    side: BorderSide(color: palette.hairline),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: Icon(
                    CupertinoIcons.keyboard,
                    size: 16,
                    color: palette.secondaryLabel,
                  ),
                  label: const Text('Quick Type'),
                ),
                TextButton.icon(
                  onPressed: onTrySample,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 44),
                    foregroundColor: palette.secondaryLabel,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: Icon(
                    CupertinoIcons.waveform,
                    size: 16,
                    color: palette.secondaryLabel,
                  ),
                  label: const Text('Try Sample'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
