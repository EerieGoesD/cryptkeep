import 'package:flutter/material.dart';

import '../../models/category.dart';
import '../../models/vault_entry.dart';
import '../../services/kdbx_export_service.dart';
import '../../utils/file_saver.dart';

/// Asks for a password and saves the vault as a KeePass file. Used from the
/// vault's menu and from the page shown when the free trial has ended: a
/// person's passwords are always theirs to take. Returns what to say, or null
/// when they backed out.
Future<String?> exportVault(
  BuildContext context,
  List<VaultEntry> entries,
  List<Category> categories, {
  VoidCallback? onStart,
}) async {
  if (entries.isEmpty) return 'No entries to export';

  final passwordCtrl = TextEditingController();
  final confirmCtrl = TextEditingController();
  bool obscure = true;

  final exportPassword = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('Export Vault'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Set a password to protect the exported .kdbx file.',
              style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: passwordCtrl,
              obscureText: obscure,
              decoration: InputDecoration(
                labelText: 'Password',
                suffixIcon: IconButton(
                  icon: Icon(
                    obscure ? Icons.visibility_off : Icons.visibility,
                    color: const Color(0xFF94A3B8),
                  ),
                  onPressed: () => setDialogState(() => obscure = !obscure),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: confirmCtrl,
              obscureText: obscure,
              decoration: const InputDecoration(labelText: 'Confirm Password'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              final pw = passwordCtrl.text;
              if (pw.isEmpty) return;
              if (pw != confirmCtrl.text) {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Passwords do not match')),
                );
                return;
              }
              Navigator.pop(ctx, pw);
            },
            child: const Text('Export'),
          ),
        ],
      ),
    ),
  );
  passwordCtrl.dispose();
  confirmCtrl.dispose();
  if (exportPassword == null || !context.mounted) return null;

  onStart?.call();
  try {
    final bytes = await KdbxExportService.export(
      entries: entries,
      categories: categories,
      password: exportPassword,
    );
    final saved = await saveFileBytes('cryptkeep_export.kdbx', bytes);
    return saved ? 'Exported ${entries.length} entries' : null;
  } catch (e) {
    debugPrint('Export error: $e');
    return 'Export failed';
  }
}
