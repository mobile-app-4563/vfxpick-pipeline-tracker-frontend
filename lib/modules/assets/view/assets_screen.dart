import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/domain_models.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/utils/size_config.dart';
import '../../../core/services/asset_service.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';

class AssetsScreen extends StatefulWidget {
  const AssetsScreen({super.key});

  @override
  State<AssetsScreen> createState() => _AssetsScreenState();
}

class _AssetsScreenState extends State<AssetsScreen> {
  final AssetService _service = AssetService();
  List<AttachmentModel> _assets = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final resp = await _service.getAssets();
      _assets = ((resp['assets'] as List<dynamic>?) ?? const [])
          .map((e) => AttachmentModel.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _delete(AttachmentModel a) async {
    final user = context.read<AuthController>().currentUser;
    if (!context.read<AccessProvider>().deleteEnabledForDepartment(
      user?.department,
    )) {
      return;
    }
    try {
      await _service.deleteAsset(a.attachmentId);
      await _load();
    } catch (_) {
      // ignore
    }
  }

  Future<void> _add() async {
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => _AssetDialog(service: _service),
    );
    if (added == true) _load();
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats() {
    final types = <String>{};
    final shots = <String>{};
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    var linked = 0;
    var recent = 0;
    for (final a in _assets) {
      final t = (a.fileType ?? '').trim().toLowerCase();
      if (t.isNotEmpty) types.add(t);
      final s = (a.shotId ?? '').trim();
      if (s.isNotEmpty) {
        linked++;
        shots.add(s);
      }
      if (a.createdAt != null && a.createdAt!.isAfter(weekAgo)) recent++;
    }
    return [
      GridStat(
        label: 'assets',
        value: '${_assets.length}',
        icon: Icons.folder_outlined,
      ),
      GridStat(
        label: 'linked to shots',
        value: '$linked',
        icon: Icons.link,
        color: GridPalette.info,
        tooltip: '${shots.length} distinct shot(s)',
      ),
      GridStat(
        label: 'unlinked',
        value: '${_assets.length - linked}',
        icon: Icons.link_off,
        color: GridPalette.muted,
      ),
      GridStat(
        label: types.length == 1 ? 'file type' : 'file types',
        value: '${types.length}',
        icon: Icons.category_outlined,
      ),
      GridStat(
        label: 'added this week',
        value: '$recent',
        icon: Icons.fiber_new_outlined,
        color: recent > 0 ? GridPalette.accent : GridPalette.muted,
        highlight: recent > 0,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'Assets',
        icon: Icons.folder_copy_outlined,
        subtitle: _loading && _assets.isEmpty
            ? 'Loading\u2026'
            : 'Shared documents & supporting material',
        stats: _assets.isEmpty ? const [] : _headerStats(),
      ),
      toolbar: GridToolbar(
        groups: [
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.add,
                label: 'Add Asset',
                kind: GridButtonKind.primary,
                onPressed: _add,
              ),
            ],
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
      ),
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const GridLoadingState(message: 'Loading assets\u2026');
    if (_error != null && _assets.isEmpty) {
      return GridEmptyState(
        icon: Icons.error_outline,
        title: 'Could not load assets',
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
    final user = context.read<AuthController>().currentUser;
    final deleteEnabled = context
        .watch<AccessProvider>()
        .deleteEnabledForDepartment(user?.department);
    if (_assets.isEmpty) {
      return GridEmptyState(
        icon: Icons.folder_outlined,
        title: 'No assets',
        message: 'Add shared documents or reference material.',
        action: GridButton(
          icon: Icons.add,
          label: 'Add Asset',
          kind: GridButtonKind.primary,
          onPressed: _add,
        ),
      );
    }
    return SectionCard(
      title: 'Documents',
      subtitle: '${_assets.length} file(s)',
      icon: Icons.description_outlined,
      expandChild: true,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          itemCount: _assets.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, thickness: 1, color: GridPalette.border),
          itemBuilder: (_, i) => _assetRow(_assets[i], deleteEnabled),
        ),
      ),
    );
  }

  Widget _assetRow(AttachmentModel a, bool deleteEnabled) {
    final type = (a.fileType ?? '').trim();
    final shot = (a.shotId ?? '').trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: GridPalette.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.insert_drive_file_outlined,
              size: 18,
              color: GridPalette.accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  a.fileName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: GridPalette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Uploaded by ${a.uploaderName ?? 'Unknown'}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: GridPalette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          StatusBadge(
            label: type.isEmpty ? 'file' : type,
            color: GridPalette.info,
          ),
          if (shot.isNotEmpty) ...[
            const SizedBox(width: 6),
            StatusBadge(label: shot, color: GridPalette.accent, icon: Icons.link),
          ],
          if (deleteEnabled) ...[
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(
                Icons.delete_outline,
                size: 18,
                color: GridPalette.muted,
              ),
              onPressed: () => _delete(a),
            ),
          ],
        ],
      ),
    );
  }
}

class _AssetDialog extends StatefulWidget {
  final AssetService service;
  const _AssetDialog({required this.service});

  @override
  State<_AssetDialog> createState() => _AssetDialogState();
}

class _AssetDialogState extends State<_AssetDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _type = TextEditingController();
  final _shotId = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _type.dispose();
    _shotId.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Asset'),
      content: SizedBox(
        width: SizeConfig.scaleWidth(context, 380),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              if (_error != null)
                Text(_error!, style: const TextStyle(color: Colors.red)),
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'File name'),
                validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
              ),
              TextFormField(
                controller: _url,
                decoration: const InputDecoration(labelText: 'File URL'),
                validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
              ),
              TextFormField(
                controller: _type,
                decoration: const InputDecoration(
                  labelText: 'File type (optional)',
                ),
              ),
              TextFormField(
                controller: _shotId,
                decoration: const InputDecoration(
                  labelText: 'Shot ID (optional)',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? SizedBox(
                  height: SizeConfig.iconSize(context, 18),
                  width: SizeConfig.iconSize(context, 18),
                  child: CircularProgressIndicator(
                    strokeWidth: SizeConfig.scaleWidth(context, 2),
                  ),
                )
              : const Text('Save'),
        ),
      ],
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.addAsset({
        'fileName': _name.text.trim(),
        'fileUrl': _url.text.trim(),
        if (_type.text.trim().isNotEmpty) 'fileType': _type.text.trim(),
        if (_shotId.text.trim().isNotEmpty) 'shotId': _shotId.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }
}
