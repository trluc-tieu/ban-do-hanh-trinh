import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Compact, accessible `(?)` help button following progressive disclosure.
/// Keeps main screens clean by moving detailed explanations into an on-demand dialog.
class InfoHelpButton extends StatelessWidget {
  final String title;
  final String description;
  final List<String> tips;
  final Color? iconColor;
  final double iconSize;

  const InfoHelpButton({
    super.key,
    required this.title,
    required this.description,
    this.tips = const [],
    this.iconColor,
    this.iconSize = 18,
  });

  static void showHelpDialog(
    BuildContext context, {
    required String title,
    required String description,
    List<String> tips = const [],
  }) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.help_outline_rounded, color: AppTheme.primary, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                description,
                style: const TextStyle(fontSize: 13.5, height: 1.45),
              ),
              if (tips.isNotEmpty) ...[
                const SizedBox(height: 12),
                ...tips.map(
                  (tip) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: Icon(Icons.check_circle_outline_rounded,
                              size: 15, color: AppTheme.primary),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(tip, style: const TextStyle(fontSize: 12.5, height: 1.35)),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Đã hiểu'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveColor = iconColor ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return IconButton(
      icon: Icon(Icons.help_outline_rounded, size: iconSize, color: effectiveColor),
      tooltip: 'Xem chi tiết: $title',
      padding: const EdgeInsets.all(8),
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      visualDensity: VisualDensity.compact,
      onPressed: () => showHelpDialog(
        context,
        title: title,
        description: description,
        tips: tips,
      ),
    );
  }
}
