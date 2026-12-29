import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/constants.dart';
import '../../core/l10n.dart';

/// The colours of a list or a tag, as on the web (`NameDialog.tsx`).
const List<(String, String)> _colours = <(String, String)>[
  ('Gray', '#6b7280'), ('Red', '#dc2626'), ('Orange', '#ea580c'), ('Amber', '#d97706'),
  ('Green', '#16a34a'), ('Teal', '#0d9488'), ('Blue', '#2563eb'), ('Purple', '#7c3aed'),
  ('Pink', '#db2777'),
];

/// The name and colour of a list or a tag, and the way to delete it. [save] gets
/// what was changed, and needs a connection. True when delete was chosen; asking
/// about that is for the caller.
Future<bool> showNameDialog(
  BuildContext context, {
  required String what,
  required String name,
  required String? color,
  required Future<void> Function(String? name, String? color) save,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _NameDialog(what: what, name: name, color: color, save: save),
    ) ??
    false;

class _NameDialog extends StatefulWidget {
  const _NameDialog(
      {required this.what, required this.name, required this.color, required this.save});
  final String what;
  final String name;
  final String? color;
  final Future<void> Function(String? name, String? color) save;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.name);
  late String? _color = widget.color;
  bool _busy = false;
  String _said = '';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    final String? newName = name == widget.name ? null : name;
    final String? newColor = _color == widget.color ? null : _color;
    if (newName == null && newColor == null) return Navigator.of(context).pop();
    setState(() {
      _busy = true;
      _said = '';
    });
    try {
      await widget.save(newName, newColor);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _said = e is ApiException && !e.hadResponse
            ? tr('No connection, so nothing was changed.')
            : tr.said('$e');
      });
    }
  }

  Widget _swatch(String label, String value) {
    final bool chosen = _color == value;
    void pick() => setState(() => _color = value);
    return Semantics(
      label: tr(label),
      button: true,
      selected: chosen,
      onTap: pick,
      excludeSemantics: true,
      child: Tooltip(
        message: tr(label),
        child: InkWell(
          onTap: pick,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: CircleAvatar(
              radius: 16,
              backgroundColor: semanticColor(value),
              child: chosen ? const Icon(Icons.check, size: 18, color: Colors.white) : null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr(widget.what == 'list' ? 'Edit list' : 'Edit tag')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              maxLength: 50,
              decoration: InputDecoration(
                  labelText: tr(widget.what == 'list' ? 'Name of the list' : 'Name of the tag')),
              onChanged: (_) => setState(() => _said = ''),
              onSubmitted: (_) => _save(),
            ),
            Wrap(children: [for (final (String l, String v) in _colours) _swatch(l, v)]),
            if (_said.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(_said,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(true),
          style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
          child: Text(tr(widget.what == 'list' ? 'Delete list' : 'Delete tag')),
        ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: _busy || _name.text.trim().isEmpty ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}
