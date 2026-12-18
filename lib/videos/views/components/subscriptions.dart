import 'package:cloudtube/cloudtube/theme.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:cloudtube/main.dart';
import 'package:cloudtube/utils/views/tv/components/tv_horizontal_item_list.dart';

import '../../../cloudtube/sub_channels.dart';
import '../../../cloudtube/sub_groups.dart';
import '../../../cloudtube/compact.dart';
import '../../../cloudtube/tv_channels.dart';
import '../../../utils/models/paginated_list.dart';
import 'video_list.dart';

class Subscriptions extends StatelessWidget {
  final void Function(Video video, int index, bool focus)? onItemFocus;

  const Subscriptions({super.key, this.onItemFocus});

  @override
  Widget build(BuildContext context) {
    var colorScheme = Theme.of(context).colorScheme;
    return Container(
      color: ctBg(colorScheme),
      child: isTv
          ? TvHorizontalVideoList(
              paginatedVideoList: SubscriptionVideoList(),
              onItemFocus: onItemFocus,
            )
          : const _SubscriptionsWithChannels(),
    );
  }
}

/// Телефон и ПК: сверху плитки каналов («Все» + подписки), ниже — общая лента
/// или последние ролики выбранного канала.
class _SubscriptionsWithChannels extends StatefulWidget {
  const _SubscriptionsWithChannels();

  @override
  State<_SubscriptionsWithChannels> createState() => _SubscriptionsWithChannelsState();
}

class _SubscriptionsWithChannelsState extends State<_SubscriptionsWithChannels> {
  final _feed = ValueNotifier<List<Video>>(const []);
  final _order = CtStableOrder();
  List<(String, String)> _subs = const [];
  String? _selected;

  /// Выбранная группа подписок (null — все) и её каналы на момент выбора.
  String? _group;
  Set<String>? _groupIds;
  bool _stripHidden = false;
  late PaginatedVideoList _list = CtFeedTap(SubscriptionVideoList(), _feed, onReload: _loadSubs);

  // список каналов обновляется вместе с лентой (первая загрузка, «потянуть вниз», возврат к «Все»)
  void _loadSubs() {
    ctSubscribedChannels().then((v) {
      if (mounted) {
        setState(() {
          _subs = v;
          _order.reset();
        });
      }
    });
  }

  @override
  void dispose() {
    CtSubGroups.list.removeListener(_groupsChanged);
    _feed.dispose();
    super.dispose();
  }

  PaginatedVideoList _feedList() {
    final ids = _groupIds;
    return CtFeedTap(ids == null ? SubscriptionVideoList() : CtGroupFeed(SubscriptionVideoList(), ids), _feed,
        onReload: _loadSubs);
  }

  void _select(String? id) {
    if (id == _selected) return;
    setState(() {
      _selected = id;
      // «Все» — заново с первой страницы; канал — его последние ролики
      _list = id == null ? _feedList() : ctChannelLatest(id);
    });
  }

  void _selectGroup(String? name) {
    final g = name == null ? null : CtSubGroups.list.value.where((g) => g.name == name).firstOrNull;
    setState(() {
      _group = g?.name;
      _groupIds = g == null ? null : {...g.ids};
      _selected = null;
      _feed.value = const [];
      _order.reset();
      _list = _feedList();
    });
  }

  /// Группу изменили или удалили — лента собирается заново.
  void _groupsChanged() {
    if (_group == null || !mounted) return;
    final g = CtSubGroups.list.value.where((g) => g.name == _group).firstOrNull;
    if (g == null) {
      _selectGroup(null);
    } else if (g.ids.length != _groupIds?.length || !g.ids.containsAll(_groupIds!)) {
      _selectGroup(g.name);
    }
  }

  @override
  void initState() {
    super.initState();
    CtSubGroups.list.addListener(_groupsChanged);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<Video>>(
      valueListenable: _feed,
      builder: (context, feed, _) {
        final gIds = _groupIds;
        final channels = _order.apply(
            ctRankSubChannels(gIds == null ? _subs : [for (final s in _subs) if (gIds.contains(s.$1)) s], feed)
                .where((c) => gIds == null || gIds.contains(c.id))
                .toList(),
            hasFeed: feed.isNotEmpty);
        final sel = _selected == null ? null : channels.where((c) => c.id == _selected).firstOrNull;
        final compact = ctIsCompact(context);
        final list = VideoList(
          key: ValueKey('${_group ?? ''}/${_selected ?? '*all'}'),
          animateDownload: true,
          paginatedVideoList: _list,
        );
        return Column(children: [
          // группы подписок: «Все», свои группы, «+ Группа»
          if (_subs.isNotEmpty)
            ClipRect(
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                heightFactor: compact && _stripHidden ? 0 : 1,
                child: CtSubGroupBar(selected: _group, onSelect: _selectGroup, subs: _subs),
              ),
            ),
          if (channels.isNotEmpty)
            // компактный вид: при прокрутке вниз ряд каналов уезжает, вверх — возвращается
            ClipRect(
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                heightFactor: compact && _stripHidden ? 0 : 1,
                child: CtSubStrip(channels: channels, selected: _selected, onSelect: _select, compact: compact),
              ),
            ),
          if (sel != null) CtSubChannelHeader(channel: sel),
          Expanded(
            child: compact
                ? NotificationListener<UserScrollNotification>(
                    onNotification: (n) {
                      if (n.metrics.axis != Axis.vertical) return false;
                      final hide = n.direction == ScrollDirection.reverse && n.metrics.pixels > 24;
                      final show = n.direction == ScrollDirection.forward || n.metrics.pixels <= 0;
                      if (hide && !_stripHidden) setState(() => _stripHidden = true);
                      if (show && _stripHidden) setState(() => _stripHidden = false);
                      return false;
                    },
                    child: list)
                : list,
          ),
        ]);
      },
    );
  }
}
