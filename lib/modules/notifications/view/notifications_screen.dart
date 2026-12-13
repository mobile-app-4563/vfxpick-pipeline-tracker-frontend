import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/access_provider.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../controller/notification_controller.dart';
import '../model/notification_model.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<NotificationController>().loadNotifications();
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<NotificationController>();
    final user = context.read<AuthController>().currentUser;
    final deleteEnabled = context
        .watch<AccessProvider>()
        .deleteEnabledForDepartment(user?.department);
    final hasItems = controller.notifications.isNotEmpty;

    return ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'Notifications',
        icon: Icons.notifications_outlined,
        subtitle: controller.isLoading && !hasItems
            ? 'Loading…'
            : 'Task, project and deadline updates for you',
        stats: _headerStats(controller),
      ),
      toolbar: GridToolbar(
        groups: [
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.done_all,
                label: 'Mark all read',
                kind: GridButtonKind.primary,
                badge: controller.unreadCount,
                onPressed: hasItems ? controller.markAllAsRead : null,
              ),
              GridButton(
                icon: Icons.refresh,
                label: 'Refresh',
                busy: controller.isLoading && hasItems,
                onPressed: controller.loadNotifications,
              ),
            ],
          ),
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.delete_outline,
                label: 'Clear all',
                kind: GridButtonKind.danger,
                tooltip: deleteEnabled
                    ? null
                    : 'Deleting is disabled for your department',
                onPressed: !hasItems || !deleteEnabled
                    ? null
                    : controller.clearAll,
              ),
            ],
          ),
        ],
      ),
      child: _body(controller),
    );
  }

  List<GridStat> _headerStats(NotificationController controller) {
    final items = controller.notifications;
    if (items.isEmpty && controller.isLoading) return const [];
    final now = DateTime.now();
    var today = 0;
    var deadlines = 0;
    for (final n in items) {
      final t = n.timestamp.toLocal();
      if (t.year == now.year && t.month == now.month && t.day == now.day) {
        today++;
      }
      if (n.type.toLowerCase().contains('deadline')) deadlines++;
    }
    final unread = controller.unreadCount;
    return [
      GridStat(
        label: 'total',
        value: '${items.length}',
        icon: Icons.inbox_outlined,
      ),
      GridStat(
        label: 'unread',
        value: '$unread',
        icon: Icons.mark_email_unread_outlined,
        color: unread > 0 ? GridPalette.accent : GridPalette.muted,
        highlight: unread > 0,
      ),
      GridStat(
        label: 'today',
        value: '$today',
        icon: Icons.today_outlined,
        color: GridPalette.info,
      ),
      GridStat(
        label: 'deadline alerts',
        value: '$deadlines',
        icon: Icons.alarm,
        color: deadlines > 0 ? GridPalette.warning : GridPalette.muted,
      ),
    ];
  }

  Widget _body(NotificationController controller) {
    if (controller.isLoading && controller.notifications.isEmpty) {
      return const GridLoadingState(message: 'Loading notifications…');
    }
    if (controller.notifications.isEmpty) {
      return const GridEmptyState(
        icon: Icons.notifications_none,
        title: 'No notifications',
        message: 'You are all caught up.',
      );
    }
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      child: RefreshIndicator(
        onRefresh: controller.loadNotifications,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: controller.notifications.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final n = controller.notifications[i];
            return _NotificationRow(
              notification: n,
              onMarkRead: () => controller.markAsRead(n.id),
            );
          },
        ),
      ),
    );
  }
}

class _NotificationRow extends StatefulWidget {
  const _NotificationRow({required this.notification, required this.onMarkRead});

  final NotificationModel notification;
  final VoidCallback onMarkRead;

  @override
  State<_NotificationRow> createState() => _NotificationRowState();
}

class _NotificationRowState extends State<_NotificationRow> {
  bool _hover = false;

  static (IconData, Color) _typeStyle(String type) {
    final t = type.toLowerCase();
    if (t.contains('deadline')) return (Icons.alarm, GridPalette.warning);
    if (t.contains('approved')) return (Icons.verified_outlined, GridPalette.accent);
    if (t.contains('assigned')) return (Icons.assignment_ind_outlined, GridPalette.info);
    if (t.contains('task')) return (Icons.task_alt, GridPalette.info);
    if (t.contains('project')) return (Icons.movie_filter_outlined, const Color(0xFFA78BFA));
    return (Icons.notifications_outlined, GridPalette.muted);
  }

  String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final n = widget.notification;
    final (icon, color) = _typeStyle(n.type);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        color: _hover
            ? GridPalette.surfaceHigh.withValues(alpha: 0.6)
            : (n.isRead ? Colors.transparent : GridPalette.accent.withValues(alpha: 0.04)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 10,
              height: 34,
              child: n.isRead
                  ? null
                  : Center(
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: GridPalette.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
            ),
            const SizedBox(width: 6),
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: color.withValues(alpha: n.isRead ? 0.08 : 0.16),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 18, color: n.isRead ? GridPalette.faint : color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.message,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      fontWeight: n.isRead ? FontWeight.w400 : FontWeight.w600,
                      color: n.isRead ? GridPalette.muted : GridPalette.text,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      StatusBadge(label: n.type, color: color),
                      Text(
                        _fmt(n.timestamp),
                        style: const TextStyle(fontSize: 11.5, color: GridPalette.faint),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (!n.isRead)
              IconButton(
                tooltip: 'Mark as read',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.check, size: 18, color: GridPalette.muted),
                onPressed: widget.onMarkRead,
              ),
          ],
        ),
      ),
    );
  }
}
