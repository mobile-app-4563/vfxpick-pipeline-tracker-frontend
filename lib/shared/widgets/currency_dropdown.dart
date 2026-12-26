import 'package:flutter/material.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/production_service.dart';
import 'custom_dropdown.dart';
import 'custom_text_field.dart';

/// Asks for a new currency and stores it in the database for everybody.
/// Returns the stored spelling, or null when cancelled.
Future<String?> showAddCurrencyDialog(BuildContext context) =>
    showDialog<String>(
      context: context,
      builder: (_) => const _AddCurrencyDialog(),
    );

/// Currency picker fed by [AppConstants.currencies], with a button to add a
/// currency that is missing. An empty [value] means "no currency".
class CurrencyDropdown extends StatefulWidget {
  const CurrencyDropdown({
    super.key,
    required this.value,
    required this.onChanged,
    this.labelText = 'Currency',
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String labelText;

  @override
  State<CurrencyDropdown> createState() => _CurrencyDropdownState();
}

class _CurrencyDropdownState extends State<CurrencyDropdown> {
  Future<void> _add() async {
    final added = await showAddCurrencyDialog(context);
    if (added != null && mounted) widget.onChanged(added);
  }

  @override
  Widget build(BuildContext context) {
    final options = AppConstants.currencies;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: CustomDropdown<String>(
            labelText: widget.labelText,
            value: widget.value,
            items: [
              '',
              ...options,
              if (widget.value.isNotEmpty && !options.contains(widget.value))
                widget.value,
            ],
            itemToString: (c) => c.isEmpty ? 'Not set' : c,
            onChanged: (c) => widget.onChanged(c ?? ''),
          ),
        ),
        IconButton(
          tooltip: 'Add currency',
          icon: const Icon(Icons.add_circle_outline),
          onPressed: _add,
        ),
      ],
    );
  }
}

class _AddCurrencyDialog extends StatefulWidget {
  const _AddCurrencyDialog();

  @override
  State<_AddCurrencyDialog> createState() => _AddCurrencyDialogState();
}

class _AddCurrencyDialogState extends State<_AddCurrencyDialog> {
  final _name = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Currency is required');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final response = await ProductionService().addCurrency(name);
    if (!mounted) return;
    if (response['success'] == true) {
      Navigator.pop(context, (response['currency'] ?? name).toString());
    } else {
      setState(() {
        _saving = false;
        _error = response['error']?.toString() ?? 'Failed to add the currency';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add Currency'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CustomTextField(
              controller: _name,
              labelText: 'Currency',
              hintText: 'e.g. AED',
              prefixIcon: Icons.payments_outlined,
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
          ],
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
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add'),
        ),
      ],
    );
  }
}
