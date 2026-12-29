import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../providers/language_provider.dart';

/// The language of the app. The names of the two are each in their own, so that
/// whoever cannot read the one that is shown finds theirs.
class LanguageSection extends ConsumerWidget {
  const LanguageSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: DropdownButtonFormField<LanguageChoice>(
        initialValue: ref.watch(languageProvider),
        isExpanded: true,
        decoration: InputDecoration(labelText: tr('Language')),
        items: [
          DropdownMenuItem(value: LanguageChoice.phone, child: Text(tr('Like this phone'))),
          const DropdownMenuItem(value: LanguageChoice.en, child: Text('English')),
          const DropdownMenuItem(value: LanguageChoice.id, child: Text('Bahasa Indonesia')),
        ],
        onChanged: (LanguageChoice? choice) {
          if (choice != null) ref.read(languageProvider.notifier).choose(choice);
        },
      ),
    );
  }
}
