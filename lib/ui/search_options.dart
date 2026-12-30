import 'package:material_ui/material_ui.dart';

import '../repo_controller.dart';
import 'theme.dart';

/// Tune button inside the search box: which fields to search, regex/case,
/// and an author-date range (like TortoiseGit's log filter menu and From/To dates).
class SearchOptionsButton extends StatelessWidget {
  final RepoController c;
  const SearchOptionsButton({super.key, required this.c});

  String _d(DateTime? d) => d == null ? 'any' : absoluteTime(d).substring(0, 10);

  Future<DateTime?> _pick(BuildContext context, DateTime? initial) => showDatePicker(
    context: context,
    initialDate: initial ?? DateTime.now(),
    firstDate: DateTime(1990),
    lastDate: DateTime.now().add(const Duration(days: 1)),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget check(String label, bool value, void Function(bool) set) =>
        CheckboxMenuButton(value: value, closeOnActivate: false, onChanged: (v) => c.updateSearch(() => set(v ?? false)), child: Text(label));

    return MenuAnchor(
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Text(
            'SEARCH IN',
            style: TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
          ),
        ),
        for (final f in SearchField.values)
          check(f.label, c.searchFields.contains(f), (v) {
            if (v) {
              c.searchFields.add(f);
            } else if (c.searchFields.length > 1) {
              c.searchFields.remove(f);
            }
          }),
        const Divider(),
        check('Regular expression', c.searchRegex, (v) => c.searchRegex = v),
        check('Match case', c.searchCase, (v) => c.searchCase = v),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
          child: Text(
            'AUTHOR DATE',
            style: TextStyle(fontSize: 11, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: scheme.outline),
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.event, size: 18),
          onPressed: () async {
            final d = await _pick(context, c.dateFrom);
            if (d != null) c.updateSearch(() => c.dateFrom = d);
          },
          child: Text('From: ${_d(c.dateFrom)}'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.event, size: 18),
          onPressed: () async {
            final d = await _pick(context, c.dateTo);
            if (d != null) c.updateSearch(() => c.dateTo = d);
          },
          child: Text('To: ${_d(c.dateTo)}'),
        ),
        for (final (label, days) in [('Last 7 days', 7), ('Last 30 days', 30), ('Last year', 365)])
          MenuItemButton(
            leadingIcon: const Icon(Icons.schedule, size: 18),
            onPressed: () => c.updateSearch(() {
              final now = DateTime.now();
              c.dateFrom = DateTime(now.year, now.month, now.day).subtract(Duration(days: days));
              c.dateTo = null;
            }),
            child: Text(label),
          ),
        const Divider(),
        MenuItemButton(
          leadingIcon: const Icon(Icons.restart_alt, size: 18),
          onPressed: c.searchOptionsChanged
              ? () => c.updateSearch(() {
                  c.searchFields = {...SearchField.values};
                  c.searchRegex = c.searchCase = false;
                  c.dateFrom = c.dateTo = null;
                })
              : null,
          child: const Text('Reset search options'),
        ),
      ],
      builder: (context, menu, _) => IconButton(
        tooltip: c.searchOptionsChanged
            ? 'Search options (active${c.dateFrom != null || c.dateTo != null ? ': ${_d(c.dateFrom)} → ${_d(c.dateTo)}' : ''})'
            : 'Search options',
        isSelected: c.searchOptionsChanged,
        icon: Badge(isLabelVisible: c.searchOptionsChanged, smallSize: 7, child: const Icon(Icons.tune, size: 17)),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}
