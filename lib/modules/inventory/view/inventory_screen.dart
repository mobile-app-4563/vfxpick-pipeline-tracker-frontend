import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/services/inventory_service.dart';
import '../../../core/utils/size_config.dart';
import '../../auth/controller/auth_controller.dart';
import '../../../shared/widgets/module_ui.dart';

class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key});

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  final InventoryService _service = InventoryService();
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _users = [];
  bool _loading = true;
  String? _error;

  String _searchQuery = '';
  String _selectedCategoryFilter = 'All';
  String _selectedStatusFilter = 'All';

  final List<String> _categories = [
    'Workstation',
    'Monitor',
    'Tablet',
    'Software License',
    'Server/Network',
    'Other',
  ];

  final List<String> _statuses = [
    'Available',
    'Assigned',
    'Maintenance',
    'Retired',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final itemsResp = await _service.getInventoryItems();
      final usersResp = await _service.getAssignableUsers();

      final rawItems = itemsResp['inventory'] as List<dynamic>? ?? const [];
      final rawUsers = usersResp['users'] as List<dynamic>? ?? const [];

      if (mounted) {
        setState(() {
          _items = rawItems.map((e) => Map<String, dynamic>.from(e)).toList();
          _users = rawUsers.map((e) => Map<String, dynamic>.from(e)).toList();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _delete(int itemId) async {
    final user = Provider.of<AuthController>(
      context,
      listen: false,
    ).currentUser;
    if (!Provider.of<AccessProvider>(
      context,
      listen: false,
    ).deleteEnabledForDepartment(user?.department)) {
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Item'),
        content: const Text(
          'Are you sure you want to delete this inventory item?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GridPalette.danger,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await _service.deleteInventoryItem(itemId);
        _load();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error: $e'),
              backgroundColor: AppColors.priorityHigh,
            ),
          );
        }
      }
    }
  }

  Future<void> _addOrEdit([Map<String, dynamic>? item]) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => _InventoryDialog(
        service: _service,
        item: item,
        users: _users,
        categories: _categories,
        statuses: _statuses,
      ),
    );
    if (result == true) _load();
  }

  List<Map<String, dynamic>> get _filteredItems {
    return _items.where((item) {
      final name = (item['itemName'] ?? '').toString().toLowerCase();
      final serial = (item['serialNumber'] ?? '').toString().toLowerCase();
      final category = (item['category'] ?? '').toString();
      final status = (item['status'] ?? '').toString();

      final matchesSearch =
          name.contains(_searchQuery.toLowerCase()) ||
          serial.contains(_searchQuery.toLowerCase());

      final matchesCategory =
          _selectedCategoryFilter == 'All' ||
          category == _selectedCategoryFilter;
      final matchesStatus =
          _selectedStatusFilter == 'All' || status == _selectedStatusFilter;

      return matchesSearch && matchesCategory && matchesStatus;
    }).toList();
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Available':
        return GridPalette.accent;
      case 'Assigned':
        return GridPalette.info;
      case 'Maintenance':
        return GridPalette.warning;
      case 'Retired':
        return GridPalette.danger;
      default:
        return GridPalette.muted;
    }
  }

  int _countStatus(String status) =>
      _items.where((i) => i['status'] == status).length;

  @override
  Widget build(BuildContext context) {
    final authController = Provider.of<AuthController>(context);
    final user = authController.currentUser;
    final canEdit =
        user != null &&
        (user.role == 'Admin' ||
            user.role == 'Production' ||
            user.role == 'Management');
    final canDelete = Provider.of<AccessProvider>(
      context,
    ).deleteEnabledForDepartment(user?.department);

    return ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'Inventory',
        icon: Icons.inventory_2_outlined,
        subtitle: _loading && _items.isEmpty
            ? 'Loading…'
            : 'Studio hardware, workstations, Wacom tablets & software licenses',
        stats: _loading || _error != null || _items.isEmpty
            ? const []
            : _headerStats(),
      ),
      toolbar: _buildToolbar(canEdit),
      child: _buildBody(canEdit, canDelete),
    );
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats() {
    final total = _items.length;
    final available = _countStatus('Available');
    final assigned = _countStatus('Assigned');
    final maintenance = _countStatus('Maintenance');
    final retired = _countStatus('Retired');
    final licenses = _items
        .where((i) => i['category'] == 'Software License')
        .length;
    return [
      GridStat(
        label: 'items',
        value: '$total',
        icon: Icons.inventory_2_outlined,
      ),
      GridStat(
        label: 'available',
        value: '$available',
        icon: Icons.check_circle_outline,
        color: GridPalette.accent,
      ),
      GridStat(
        label: 'assigned',
        value: '$assigned',
        icon: Icons.assignment_ind_outlined,
        color: GridPalette.info,
      ),
      GridStat(
        label: 'in maintenance',
        value: '$maintenance',
        icon: Icons.build_outlined,
        color: maintenance > 0 ? GridPalette.warning : GridPalette.muted,
        highlight: maintenance > 0,
      ),
      if (retired > 0)
        GridStat(
          label: 'retired',
          value: '$retired',
          icon: Icons.block_outlined,
          color: GridPalette.danger,
        ),
      GridStat(
        label: licenses == 1 ? 'license' : 'licenses',
        value: '$licenses',
        icon: Icons.key_outlined,
        tooltip: 'Software license items',
      ),
    ];
  }

  Widget _buildToolbar(bool canEdit) {
    final List<String> catOptions = ['All', ..._categories];
    final statusLabels = ['All', ..._statuses];
    final statusIndex = statusLabels.indexOf(_selectedStatusFilter);

    return GridToolbar(
      groups: [
        if (canEdit)
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.add,
                label: 'Add Item',
                kind: GridButtonKind.primary,
                onPressed: () => _addOrEdit(),
              ),
            ],
          ),
        GridToolbarGroup(
          children: [
            ToolbarSearchField(
              hint: 'Search items or serial…',
              width: 240,
              onChanged: (val) {
                setState(() {
                  _searchQuery = val;
                });
              },
            ),
            SizedBox(
              width: 190,
              height: 36,
              child: DropdownButtonFormField<String>(
                initialValue: _selectedCategoryFilter,
                isDense: true,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(
                    Icons.category_outlined,
                    size: 17,
                    color: GridPalette.muted,
                  ),
                  prefixIconConstraints: BoxConstraints(minWidth: 34),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                style: const TextStyle(fontSize: 13, color: GridPalette.text),
                items: catOptions
                    .map(
                      (c) => DropdownMenuItem(
                        value: c,
                        child: Text(
                          c == 'All' ? 'All categories' : c,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (val) {
                  if (val != null) {
                    setState(() {
                      _selectedCategoryFilter = val;
                    });
                  }
                },
              ),
            ),
          ],
        ),
        // Placed directly in the toolbar (not a GridToolbarGroup) so its
        // horizontal scroller gets a bounded width.
        SegmentTabs(
          labels: statusLabels,
          selected: statusIndex < 0 ? 0 : statusIndex,
          counts: [
            _items.length,
            for (final s in _statuses) _countStatus(s),
          ],
          onSelected: (i) {
            setState(() {
              _selectedStatusFilter = statusLabels[i];
            });
          },
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.refresh,
              label: 'Refresh',
              busy: _loading,
              onPressed: _loading ? null : _load,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBody(bool canEdit, bool canDelete) {
    if (_loading) return const GridLoadingState(message: 'Loading inventory…');
    if (_error != null && _items.isEmpty) {
      return GridEmptyState(
        icon: Icons.error_outline,
        title: 'Could not load inventory',
        message: _error!,
        color: GridPalette.danger,
        action: GridButton(
          icon: Icons.refresh,
          label: 'Retry',
          kind: GridButtonKind.primary,
          onPressed: _load,
        ),
      );
    }

    final filtered = _filteredItems;
    if (filtered.isEmpty) {
      return GridEmptyState(
        icon: Icons.inventory_2_outlined,
        title: 'No items match filters',
        message: 'Try modifying your search or filters, or add a new item.',
        action: canEdit
            ? GridButton(
                icon: Icons.add,
                label: 'Add Item',
                kind: GridButtonKind.primary,
                onPressed: () => _addOrEdit(),
              )
            : null,
      );
    }

    return SectionCard(
      title: 'Items',
      subtitle: filtered.length == _items.length
          ? '${_items.length} item(s)'
          : '${filtered.length} of ${_items.length} item(s) shown',
      icon: Icons.list_alt_outlined,
      expandChild: true,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          itemCount: filtered.length,
          separatorBuilder: (ctx, index) =>
              const Divider(height: 1, thickness: 1, color: GridPalette.border),
          itemBuilder: (ctx, idx) =>
              _buildItemRow(filtered[idx], canEdit, canDelete),
        ),
      ),
    );
  }

  Widget _buildItemRow(
    Map<String, dynamic> item,
    bool canEdit,
    bool canDelete,
  ) {
    final id = item['id'] as int;
    final name = (item['itemName'] ?? '').toString();
    final category = (item['category'] ?? '').toString();
    final serial = (item['serialNumber'] ?? 'N/A').toString();
    final status = (item['status'] ?? 'Available').toString();
    final assignedName = (item['assignedToName'] ?? 'Unassigned').toString();
    final notes = (item['notes'] ?? '').toString();
    final unassigned = assignedName == 'Unassigned';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: GridPalette.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              category == 'Software License'
                  ? Icons.key_outlined
                  : Icons.computer_outlined,
              color: GridPalette.accent,
              size: 19,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: GridPalette.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusBadge(
                      label: status,
                      color: _statusColor(status),
                      dot: true,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '$category  •  Serial: $serial',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: GridPalette.muted),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(
                      unassigned
                          ? Icons.person_off_outlined
                          : Icons.person_outline,
                      size: 13,
                      color: unassigned ? GridPalette.faint : GridPalette.info,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        unassigned ? 'Unassigned' : 'Assigned to $assignedName',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: unassigned
                              ? GridPalette.faint
                              : GridPalette.text,
                        ),
                      ),
                    ),
                  ],
                ),
                if (notes.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    notes,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: GridPalette.faint,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (canEdit) ...[
            const SizedBox(width: 8),
            IconButton(
              icon: const Icon(
                Icons.edit_outlined,
                size: 18,
                color: GridPalette.muted,
              ),
              onPressed: () => _addOrEdit(item),
              tooltip: 'Edit item',
            ),
            if (canDelete)
              IconButton(
                icon: const Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: GridPalette.danger,
                ),
                onPressed: () => _delete(id),
                tooltip: 'Delete item',
              ),
          ],
        ],
      ),
    );
  }
}

class _InventoryDialog extends StatefulWidget {
  final InventoryService service;
  final Map<String, dynamic>? item;
  final List<Map<String, dynamic>> users;
  final List<String> categories;
  final List<String> statuses;

  const _InventoryDialog({
    required this.service,
    this.item,
    required this.users,
    required this.categories,
    required this.statuses,
  });

  @override
  State<_InventoryDialog> createState() => _InventoryDialogState();
}

class _InventoryDialogState extends State<_InventoryDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _serialCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String? _selectedCategory;
  String? _selectedStatus;
  String? _selectedUserId;

  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.item != null) {
      _nameCtrl.text = widget.item!['itemName'] ?? '';
      _serialCtrl.text = widget.item!['serialNumber'] ?? '';
      _notesCtrl.text = widget.item!['notes'] ?? '';
      _selectedCategory = widget.item!['category'];
      _selectedStatus = widget.item!['status'];
      _selectedUserId = widget.item!['assignedToUserId'];
    } else {
      _selectedCategory = widget.categories.first;
      _selectedStatus = widget.statuses.first;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _serialCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.item != null;

    return AlertDialog(
      title: Text(isEdit ? 'Edit Inventory Item' : 'Add Inventory Item'),
      content: SizedBox(
        width: SizeConfig.scaleWidth(context, 420),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: SizeConfig.scaleHeight(context, 12),
              children: [
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Colors.red,
                      fontSize: SizeConfig.fontSize(context, 12),
                    ),
                  ),
                TextFormField(
                  controller: _nameCtrl,
                  decoration: _dialogInputDecoration(
                    context,
                    labelText: 'Item Name*',
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Name is required'
                      : null,
                ),
                DropdownButtonFormField<String>(
                  value: _selectedCategory,
                  decoration: _dialogInputDecoration(
                    context,
                    labelText: 'Category*',
                  ),
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 6),
                  ),
                  items: widget.categories
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (val) => setState(() => _selectedCategory = val),
                  validator: (v) => (v == null) ? 'Required' : null,
                ),
                TextFormField(
                  controller: _serialCtrl,
                  decoration: _dialogInputDecoration(
                    context,
                    labelText: 'Serial Number / License Key',
                  ),
                ),
                DropdownButtonFormField<String>(
                  value: _selectedStatus,
                  decoration: _dialogInputDecoration(
                    context,
                    labelText: 'Status*',
                  ),
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 6),
                  ),
                  items: widget.statuses
                      .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                      .toList(),
                  onChanged: (val) {
                    setState(() {
                      _selectedStatus = val;
                      if (val != 'Assigned') {
                        _selectedUserId = null;
                      }
                    });
                  },
                  validator: (v) => (v == null) ? 'Required' : null,
                ),
                if (_selectedStatus == 'Assigned')
                  DropdownButtonFormField<String>(
                    value: _selectedUserId,
                    decoration: _dialogInputDecoration(
                      context,
                      labelText: 'Assign To User',
                    ),
                    borderRadius: BorderRadius.circular(
                      SizeConfig.scaleWidth(context, 6),
                    ),
                    items: [
                      const DropdownMenuItem<String>(
                        value: null,
                        child: Text('Unassigned'),
                      ),
                      ...widget.users.map(
                        (u) => DropdownMenuItem<String>(
                          value: u['userId'],
                          child: Text('${u['name']} (${u['department']})'),
                        ),
                      ),
                    ],
                    onChanged: (val) => setState(() => _selectedUserId = val),
                  ),
                TextFormField(
                  controller: _notesCtrl,
                  maxLines: 3,
                  decoration: _dialogInputDecoration(
                    context,
                    labelText: 'Notes',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
          ),
          child: _saving
              ? SizedBox(
                  height: SizeConfig.scaleHeight(context, 18),
                  width: SizeConfig.scaleWidth(context, 18),
                  child: const CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Save', style: TextStyle(color: Colors.white)),
        ),
      ],
    );
  }

  InputDecoration _dialogInputDecoration(
    BuildContext context, {
    required String labelText,
  }) {
    // Borders, fill and focus colour come from GridPageTheme.
    return InputDecoration(labelText: labelText, isDense: true);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    final payload = {
      'itemName': _nameCtrl.text.trim(),
      'category': _selectedCategory,
      'serialNumber': _serialCtrl.text.trim(),
      'status': _selectedStatus,
      'assignedToUserId': _selectedUserId,
      'notes': _notesCtrl.text.trim(),
    };

    try {
      if (widget.item != null) {
        final id = widget.item!['id'] as int;
        await widget.service.updateInventoryItem(id, payload);
      } else {
        await widget.service.addInventoryItem(payload);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }
}
