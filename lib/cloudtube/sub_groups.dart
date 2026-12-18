import 'dart:convert';

import 'package:flutter/material.dart';

import '../utils/models/paginated_list.dart';
import '../videos/models/video.dart';
import 'prefs.dart';

/// Группа подписок («Музыка», «Новости»…): своя лента только из этих каналов.
class CtSubGroup {
  final String name;
  final Set<String> ids;

  const CtSubGroup(this.name, this.ids);

  Map<String, Object> toJson() => {'n': name, 'ids': ids.toList()};

  static CtSubGroup? fromJson(Object? j) {
    if (j is! Map) return null;
    final n = j['n'], ids = j['ids'];
    if (n is! String || n.trim().isEmpty || ids is! List) return null;
    return CtSubGroup(n.trim(), {for (final i in ids) if (i is String && i.isNotEmpty) i});
  }
}

/// Группы хранятся в настройках — значит, попадают в резервную копию.
abstract final class CtSubGroups {
  static const maxGroups = 20;

  static final ValueNotifier<List<CtSubGroup>> list = ValueNotifier(decode(CtPrefs.subGroups.value));

  static List<CtSubGroup> decode(String raw) {
    if (raw.isEmpty) return const [];
    try {
      final seen = <String>{};
      return [
        for (final e in jsonDecode(raw) as List)
          if (CtSubGroup.fromJson(e) case final g? when seen.add(g.name.toLowerCase())) g
      ].take(maxGroups).toList();
    } catch (_) {
      return const [];
    }
  }

  static String encode(List<CtSubGroup> groups) => jsonEncode([for (final g in groups) g.toJson()]);

  /// Сохранить группу (новую или вместо [old] — при переименовании, на том же месте).
  static Future<void> save(CtSubGroup g, {String? old}) async {
    final o = (old ?? g.name).toLowerCase(), n = g.name.toLowerCase();
    final cur = list.value;
    final at = cur.indexWhere((x) => x.name.toLowerCase() == o);
    final next = cur.where((x) => x.name.toLowerCase() != o && x.name.toLowerCase() != n).toList();
    next.insert(at >= 0 ? at.clamp(0, next.length) : next.length, g);
    await _store(next.take(maxGroups).toList());
  }

  static Future<void> remove(String name) =>
      _store(list.value.where((g) => g.name.toLowerCase() != name.toLowerCase()).toList());

  static Future<void> _store(List<CtSubGroup> next) async {
    list.value = next;
    await CtPrefs.subGroups.set(encode(next));
  }
}

/// Лента, из которой оставлены только ролики каналов группы. Если на странице ленты
/// из группы ничего не нашлось — подгружает следующие (не больше [_maxPull] за раз).
class CtGroupFeed extends PaginatedVideoList {
  final PaginatedVideoList inner;
  final Set<String> ids;

  static const _maxPull = 3;

  CtGroupFeed(this.inner, this.ids);

  List<Video> _keep(List<Video> v) => v.where((e) => ids.contains(e.authorId)).toList();

  Future<List<Video>> _fill(List<Video> first) async {
    var out = _keep(first);
    for (var i = 0; i < _maxPull && out.length < 8 && inner.getHasMore(); i++) {
      out = [...out, ..._keep(await inner.getMoreItems())];
    }
    return out;
  }

  @override
  Future<List<Video>> getItems() async => _fill(await inner.getItems());

  @override
  Future<List<Video>> getMoreItems() async => _fill(await inner.getMoreItems());

  @override
  Future<List<Video>> refresh() async => _fill(await inner.refresh());

  @override
  bool getHasMore() => inner.getHasMore();

  @override
  bool hasRefresh() => inner.hasRefresh();
}

/// Ряд групп над плитками каналов: «Все», группы, «+ Группа».
/// Долгое нажатие на группу — изменить или удалить.
class CtSubGroupBar extends StatelessWidget {
  final String? selected;
  final ValueChanged<String?> onSelect;
  final List<(String, String)> subs;

  const CtSubGroupBar({super.key, required this.selected, required this.onSelect, required this.subs});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<CtSubGroup>>(
      valueListenable: CtSubGroups.list,
      builder: (context, groups, _) => SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          children: [
            _chip(context, 'Все', selected == null, () => onSelect(null)),
            for (final g in groups)
              _chip(context, g.name, selected == g.name, () => onSelect(g.name),
                  onLong: () => ctEditSubGroup(context, subs, group: g, onDeleted: () {
                        if (selected == g.name) onSelect(null);
                      })),
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: const Text('Группа'),
                onPressed: subs.isEmpty ? null : () => ctEditSubGroup(context, subs),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, String label, bool on, VoidCallback onTap, {VoidCallback? onLong}) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onLongPress: onLong,
        child: ChoiceChip(label: Text(label), selected: on, onSelected: (_) => onTap()),
      ),
    );
  }
}

/// Окно создания или изменения группы: название и галочки по каналам.
Future<void> ctEditSubGroup(BuildContext context, List<(String, String)> subs,
    {CtSubGroup? group, VoidCallback? onDeleted}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _GroupSheet(subs: subs, group: group, onDeleted: onDeleted),
  );
}

class _GroupSheet extends StatefulWidget {
  final List<(String, String)> subs;
  final CtSubGroup? group;
  final VoidCallback? onDeleted;

  const _GroupSheet({required this.subs, this.group, this.onDeleted});

  @override
  State<_GroupSheet> createState() => _GroupSheetState();
}

class _GroupSheetState extends State<_GroupSheet> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late final Set<String> _ids = {...?widget.group?.ids};

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subs = [...widget.subs]..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
    final canSave = _name.text.trim().isNotEmpty && _ids.isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _name,
              autofocus: widget.group == null,
              maxLength: 30,
              decoration: const InputDecoration(labelText: 'Название группы', counterText: ''),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('Каналы: выбрано ${_ids.length}', style: Theme.of(context).textTheme.labelLarge),
          ),
          Expanded(
            child: ListView(children: [
              for (final (id, name) in subs)
                CheckboxListTile(
                  dense: true,
                  value: _ids.contains(id),
                  title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onChanged: (v) => setState(() => v == true ? _ids.add(id) : _ids.remove(id)),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Row(children: [
              if (widget.group != null)
                TextButton.icon(
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Удалить'),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    await CtSubGroups.remove(widget.group!.name);
                    widget.onDeleted?.call();
                    nav.pop();
                  },
                ),
              const Spacer(),
              FilledButton(
                onPressed: !canSave
                    ? null
                    : () async {
                        final nav = Navigator.of(context);
                        await CtSubGroups.save(CtSubGroup(_name.text.trim(), {..._ids}), old: widget.group?.name);
                        nav.pop();
                      },
                child: const Text('Сохранить'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
