import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../../users/model/user_model.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _formKey = GlobalKey<FormState>();

  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _employeeIdController = TextEditingController();
  final _currentPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  String _selectedLevel = '';
  bool _isLoading = true;
  bool _isSaving = false;

  List<Map<String, dynamic>> _seniors = const [];
  Map<String, dynamic>? _manager;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadProfile());
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _employeeIdController.dispose();
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    final authController = context.read<AuthController>();
    final user = authController.currentUser;
    if (user != null) {
      _populateFromUser(user);
    }
    setState(() => _isLoading = true);

    final profile = await authController.fetchProfile();
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      if (profile != null) {
        final userJson = profile['user'];
        if (userJson is Map<String, dynamic>) {
          _populateFromUser(UserModel.fromJson(userJson));
        }
        _seniors = (profile['seniors'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false);
        final manager = profile['manager'];
        _manager = manager is Map<String, dynamic>
            ? Map<String, dynamic>.from(manager)
            : null;
      }
    });
  }

  void _populateFromUser(UserModel user) {
    _nameController.text = user.name;
    _emailController.text = user.email;
    _phoneController.text = user.phone;
    _employeeIdController.text = user.employeeId;
    _selectedLevel = user.level;
  }

  Future<void> _handleSave() async {
    if (!_formKey.currentState!.validate()) return;

    final newPassword = _newPasswordController.text;
    if (newPassword.isNotEmpty &&
        newPassword != _confirmPasswordController.text) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('New passwords do not match'),
          backgroundColor: AppColors.priorityHigh,
        ),
      );
      return;
    }

    final authController = context.read<AuthController>();
    setState(() => _isSaving = true);

    final updated = await authController.updateProfile(
      name: _nameController.text,
      email: _emailController.text,
      phone: _phoneController.text,
      employeeId: _employeeIdController.text,
      avatar: null,
      level: _selectedLevel,
      currentPassword: _currentPasswordController.text,
      newPassword: newPassword,
    );

    if (!mounted) return;
    setState(() => _isSaving = false);

    if (updated != null) {
      _currentPasswordController.clear();
      _newPasswordController.clear();
      _confirmPasswordController.clear();
      _populateFromUser(updated);
      await _loadProfile();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Profile updated successfully'),
          backgroundColor: AppColors.statusCompleted,
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            authController.errorMessage ?? 'Failed to update profile',
          ),
          backgroundColor: AppColors.priorityHigh,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final authController = context.watch<AuthController>();
    final user = authController.currentUser;

    if (_isLoading) {
      return ModulePage(
        maxWidth: 1100,
        header: GridPageHeader(
          title: user?.name ?? 'Profile',
          icon: Icons.account_circle_outlined,
          subtitle: 'Loading profile…',
        ),
        child: const SizedBox(
          height: 420,
          child: GridLoadingState(message: 'Loading profile…'),
        ),
      );
    }

    final isMobile = SizeConfig.isMobile(context);

    return ModulePage(
      maxWidth: 1100,
      header: GridPageHeader(
        title: (user?.name.isNotEmpty ?? false) ? user!.name : 'Profile',
        icon: Icons.account_circle_outlined,
        subtitle: [
          if ((user?.role ?? '').isNotEmpty) user!.role,
          if ((user?.department ?? '').isNotEmpty) user!.department,
        ].join('  ·  '),
        stats: _headerStats(user),
        trailing: [
          GridButton(
            icon: Icons.save_outlined,
            label: _isSaving ? 'Saving…' : 'Save Changes',
            kind: GridButtonKind.primary,
            busy: _isSaving,
            onPressed: _isSaving ? null : _handleSave,
          ),
        ],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildIdentityCard(context, user),
            const SizedBox(height: 16),
            if (isMobile)
              _buildMobileLayout(context)
            else
              _buildDesktopLayout(context),
          ],
        ),
      ),
    );
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(UserModel? user) {
    final level = user?.level ?? '';
    final employeeId = _employeeIdController.text.trim();
    return [
      GridStat(
        label: 'level',
        value: level.isEmpty ? '—' : level,
        icon: Icons.stars_outlined,
        color: level.isEmpty ? GridPalette.warning : GridPalette.accent,
        highlight: level.isEmpty,
        tooltip: level.isEmpty ? 'Pick your level below' : null,
      ),
      if (employeeId.isNotEmpty)
        GridStat(
          label: 'employee ID',
          value: employeeId,
          icon: Icons.badge_outlined,
        ),
      GridStat(
        label: 'manager',
        value: _manager == null
            ? 'None'
            : (_manager!['name'] ?? 'Assigned').toString(),
        icon: Icons.supervisor_account_outlined,
        color: _manager == null ? GridPalette.muted : GridPalette.info,
      ),
      GridStat(
        label: _seniors.length == 1 ? 'senior' : 'seniors',
        value: '${_seniors.length}',
        icon: Icons.groups_outlined,
        color: GridPalette.info,
      ),
    ];
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Layout builders
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildMobileLayout(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildAccountCard(context),
        const SizedBox(height: 16),
        _buildPasswordCard(context),
        const SizedBox(height: 16),
        _buildManagerCard(context),
        const SizedBox(height: 16),
        _buildSeniorsCard(context),
      ],
    );
  }

  Widget _buildDesktopLayout(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildAccountCard(context),
              const SizedBox(height: 16),
              _buildPasswordCard(context),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 4,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildManagerCard(context),
              const SizedBox(height: 16),
              _buildSeniorsCard(context),
            ],
          ),
        ),
      ],
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Identity card (avatar + role/department read-only)
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildIdentityCard(BuildContext context, UserModel? user) {
    final avatarText = (user?.avatar.isNotEmpty ?? false)
        ? user!.avatar
        : ((user?.name.isNotEmpty ?? false)
              ? user!.name.characters.first.toUpperCase()
              : 'U');

    return SectionCard(
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: GridPalette.accent.withValues(alpha: 0.16),
              shape: BoxShape.circle,
              border: Border.all(
                color: GridPalette.accent.withValues(alpha: 0.5),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              avatarText,
              style: const TextStyle(
                color: GridPalette.accent,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user?.name ?? 'User',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: GridPalette.text,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if ((user?.role ?? '').isNotEmpty)
                      StatusBadge(
                        label: user!.role,
                        color: GridPalette.accent,
                        icon: Icons.badge_outlined,
                      ),
                    if ((user?.department ?? '').isNotEmpty)
                      StatusBadge(
                        label: user!.department,
                        color: GridPalette.info,
                        icon: Icons.business_outlined,
                      ),
                    if ((user?.level.isNotEmpty ?? false))
                      StatusBadge(
                        label: user!.level,
                        color: GridPalette.warning,
                        icon: Icons.stars_outlined,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                const Row(
                  children: [
                    Icon(Icons.lock_outline, size: 13, color: GridPalette.faint),
                    SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        'Role & department cannot be changed from here.',
                        style: TextStyle(
                          fontSize: 12,
                          color: GridPalette.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Editable form cards
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildAccountCard(BuildContext context) {
    return SectionCard(
      title: 'Account',
      subtitle: 'Your personal details',
      icon: Icons.person_outline,
      child: Column(
        children: [
          CustomTextField(
            controller: _nameController,
            labelText: 'Full Name',
            prefixIcon: Icons.person_outline,
            validator: (value) {
              if ((value ?? '').trim().isEmpty) {
                return 'Name is required';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          CustomTextField(
            controller: _emailController,
            labelText: 'Email',
            prefixIcon: Icons.email_outlined,
            keyboardType: TextInputType.emailAddress,
            validator: (value) {
              final email = (value ?? '').trim();
              if (email.isEmpty) return 'Email is required';
              if (!email.contains('@')) return 'Enter a valid email';
              return null;
            },
          ),
          const SizedBox(height: 12),
          CustomTextField(
            controller: _phoneController,
            labelText: 'Phone',
            prefixIcon: Icons.phone_outlined,
            keyboardType: TextInputType.phone,
          ),
          const SizedBox(height: 12),
          CustomTextField(
            controller: _employeeIdController,
            labelText: 'Employee ID',
            prefixIcon: Icons.badge_outlined,
          ),
          const SizedBox(height: 12),
          CustomDropdown<String>(
            labelText: 'Level (Senior List)',
            hintText: 'Select your level',
            prefixIcon: Icons.stars_outlined,
            value: _selectedLevel.isEmpty ? null : _selectedLevel,
            items: AppConstants.artistLevels,
            itemToString: (level) => level,
            onChanged: (level) {
              if (level == null) return;
              setState(() => _selectedLevel = level);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPasswordCard(BuildContext context) {
    return SectionCard(
      title: 'Change Password',
      subtitle: 'Leave blank to keep your current password',
      icon: Icons.lock_reset_outlined,
      iconColor: GridPalette.warning,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CustomTextField(
            controller: _currentPasswordController,
            labelText: 'Current Password',
            prefixIcon: Icons.lock_outline,
            isPassword: true,
          ),
          const SizedBox(height: 12),
          CustomTextField(
            controller: _newPasswordController,
            labelText: 'New Password',
            prefixIcon: Icons.lock_reset_outlined,
            isPassword: true,
            validator: (value) {
              if ((value ?? '').isNotEmpty && value!.length < 6) {
                return 'Password must be at least 6 characters';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          CustomTextField(
            controller: _confirmPasswordController,
            labelText: 'Confirm New Password',
            prefixIcon: Icons.lock_outline,
            isPassword: true,
            validator: (value) {
              if ((value ?? '').isNotEmpty &&
                  value != _newPasswordController.text) {
                return 'Passwords do not match';
              }
              return null;
            },
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: GridButton(
              icon: Icons.save_outlined,
              label: _isSaving ? 'Saving…' : 'Save Changes',
              kind: GridButtonKind.primary,
              busy: _isSaving,
              onPressed: _isSaving ? null : _handleSave,
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Team visibility cards (Manager + Senior List — read only)
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildManagerCard(BuildContext context) {
    return SectionCard(
      title: 'Your Manager',
      icon: Icons.supervisor_account_outlined,
      iconColor: GridPalette.info,
      child: _manager == null
          ? _emptyMessage('No manager assigned yet.')
          : _managerTile(_manager!),
    );
  }

  Widget _buildSeniorsCard(BuildContext context) {
    return SectionCard(
      title: 'Senior List',
      subtitle: _seniors.isEmpty
          ? 'Your department'
          : '${_seniors.length} in your department',
      icon: Icons.groups_outlined,
      iconColor: GridPalette.info,
      child: _seniors.isEmpty
          ? _emptyMessage('No seniors found in your department.')
          : Column(
              children: [
                for (var i = 0; i < _seniors.length; i++) ...[
                  _seniorTile(_seniors[i]),
                  if (i < _seniors.length - 1)
                    const Divider(height: 16, color: GridPalette.border),
                ],
              ],
            ),
    );
  }

  Widget _emptyMessage(String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        message,
        style: const TextStyle(fontSize: 13, color: GridPalette.muted),
      ),
    );
  }

  Widget _managerTile(Map<String, dynamic> manager) {
    return _personTile(
      name: manager['name'] ?? 'Manager',
      subtitle: manager['role'] ?? '',
      avatar: manager['avatar'] ?? '',
      icon: Icons.supervisor_account_outlined,
    );
  }

  Widget _seniorTile(Map<String, dynamic> senior) {
    return _personTile(
      name: senior['name'] ?? '',
      subtitle: [
        if (senior['level'] != null && senior['level'].toString().isNotEmpty)
          senior['level'].toString(),
        if (senior['role'] != null && senior['role'].toString().isNotEmpty)
          senior['role'].toString(),
      ].join(' • '),
      avatar: senior['avatar'] ?? '',
      icon: Icons.stars_outlined,
    );
  }

  Widget _personTile({
    required String name,
    required String subtitle,
    required String avatar,
    required IconData icon,
  }) {
    final avatarText = avatar.isNotEmpty ? avatar : 'U';
    return Row(
      children: [
        CircleAvatar(
          radius: 17,
          backgroundColor: GridPalette.accent.withValues(alpha: 0.15),
          child: Text(
            avatarText,
            style: const TextStyle(
              color: GridPalette.accent,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: GridPalette.text,
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: GridPalette.muted),
                ),
              ],
            ],
          ),
        ),
        Icon(icon, size: 17, color: GridPalette.faint),
      ],
    );
  }
}
