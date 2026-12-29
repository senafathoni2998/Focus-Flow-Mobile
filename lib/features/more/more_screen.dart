import 'package:flutter/material.dart';

import '../../core/l10n.dart';
import '../../core/theme.dart';
import '../search/search_screen.dart';
import '../shell/shell_page.dart';

/// What is not used all day long.
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(tr('More')), actions: [SearchScreen.button(context)]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          Material(
            color: scheme.surfaceContainerLowest,
            shape: AppTheme.card(scheme),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final MorePage page in MorePage.values) ...[
                  if (page != MorePage.values.first) const Divider(height: 1),
                  ListTile(
                    minTileHeight: 56,
                    leading: Icon(page.icon),
                    title: Text(tr(page.label)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => ShellPage.open(context, page),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
