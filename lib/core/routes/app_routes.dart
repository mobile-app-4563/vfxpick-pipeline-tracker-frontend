import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../providers/access_provider.dart';
import '../../modules/access_provider/view/access_provider_screen.dart';
import '../../modules/audit_logs/view/audit_logs_screen.dart';
import '../../modules/auth/controller/auth_controller.dart';
import '../../modules/auth/view/login_screen.dart';
import '../../modules/assets/view/assets_screen.dart';
import '../../modules/bidding/view/active_shows_screen.dart';
import '../../modules/feedback/view/feedback_screen.dart';
import '../../modules/home/view/home_screen.dart';
import '../../modules/notifications/view/notifications_screen.dart';
import '../../modules/reports/view/reports_screen.dart';
import '../../modules/review/view/review_screen.dart';
import '../../modules/tasks/view/tasks_screen.dart';
import '../../modules/teams/view/teams_screen.dart';
import '../../modules/inventory/view/inventory_screen.dart';
import '../../modules/profile/view/profile_screen.dart';
import '../../modules/user_management/view/user_management_screen.dart';
import '../../shared/widgets/main_layout.dart';

class AppRoutes {
  static GoRouter createRouter(
    AuthController authController,
    AccessProvider accessProvider,
  ) {
    return GoRouter(
      refreshListenable: Listenable.merge([authController, accessProvider]),
      initialLocation: '/home',
      redirect: (BuildContext context, GoRouterState state) {
        if (authController.isInitializing) return null;

        final isLoggedIn = authController.isAuthenticated;
        final role = authController.currentUser?.role ?? '';
        final department = authController.currentUser?.department;
        final path = state.uri.path;
        // Self-registration was removed: accounts are created from
        // User Management, so /login is the only unauthenticated page.
        final isGoingToAuth = path == '/login';

        if (authController.hasToken && authController.hasExpiredToken) {
          authController.expireSession();
          return '/login';
        }

        if (!isLoggedIn && !isGoingToAuth) return '/login';
        if (isLoggedIn && isGoingToAuth) return '/home';
        if (isLoggedIn &&
            !accessProvider.canAccessPath(role, path, department: department)) {
          return '/home';
        }
        return null;
      },
      routes: [
        GoRoute(
          path: '/login',
          builder: (context, state) => const LoginScreen(),
        ),
        ShellRoute(
          builder: (context, state, child) =>
              MainLayout(pageTitle: state.uri.path, child: child),
          routes: [
            GoRoute(
              path: '/home',
              builder: (context, state) => const HomeScreen(),
            ),

            GoRoute(
              path: '/active-shows',
              builder: (context, state) => const ActiveShowsScreen(),
            ),
            // Former URL of Active Shows: old links and bookmarks still work.
            GoRoute(
              path: '/bidding',
              redirect: (context, state) => '/active-shows',
            ),
            // The two spreadsheet grids are built and kept alive by
            // MainLayout (see [MainLayout.keptAliveRoutes]) so unsaved edits,
            // undo history, scroll and selection survive visiting other
            // pages. Their routes only mark the location.
            GoRoute(
              path: '/projects',
              builder: (context, state) => const SizedBox.shrink(),
            ),
            GoRoute(
              path: '/production-management',
              builder: (context, state) => const SizedBox.shrink(),
            ),
            GoRoute(
              path: '/assets',
              builder: (context, state) => const AssetsScreen(),
            ),
            GoRoute(
              path: '/tasks',
              builder: (context, state) => const TasksScreen(),
            ),
            GoRoute(
              path: '/review',
              builder: (context, state) => const ReviewScreen(),
            ),
            GoRoute(
              path: '/feedback',
              builder: (context, state) => const FeedbackScreen(),
            ),
            GoRoute(
              path: '/reports',
              builder: (context, state) => const ReportsScreen(),
            ),
            GoRoute(
              path: '/teams',
              builder: (context, state) => const TeamsScreen(),
            ),
            GoRoute(
              path: '/notifications',
              builder: (context, state) => const NotificationsScreen(),
            ),
            GoRoute(
              path: '/access-provider',
              builder: (context, state) => const AccessProviderScreen(),
            ),
            GoRoute(
              path: '/inventory',
              builder: (context, state) => const InventoryScreen(),
            ),
            GoRoute(
              path: '/user-management',
              builder: (context, state) => const UserManagementScreen(),
            ),
            GoRoute(
              path: '/profile',
              builder: (context, state) => const ProfileScreen(),
            ),
            GoRoute(
              path: '/audit-logs',
              builder: (context, state) => const AuditLogsScreen(),
            ),
          ],
        ),
      ],
    );
  }
}
