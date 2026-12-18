import 'package:cloudtube/cloudtube/sub_groups.dart';
import 'package:cloudtube/utils/models/paginated_list.dart';
import 'package:cloudtube/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pages extends PaginatedVideoList {
  final List<List<Video>> pages;
  int i = 0;
  _Pages(this.pages);

  @override
  Future<List<Video>> getItems() async => pages[i];
  @override
  Future<List<Video>> getMoreItems() async => i + 1 < pages.length ? pages[++i] : const [];
  @override
  Future<List<Video>> refresh() async => pages[i = 0];
  @override
  bool getHasMore() => i + 1 < pages.length;
  @override
  bool hasRefresh() => true;
}

Video _v(String id, String author) => Video(videoId: id, title: id, authorId: author);

void main() {
  test('группы: разбор, пустые и дубли имён отбрасываются', () {
    final g = CtSubGroups.decode(
        '[{"n":"Музыка","ids":["A","B",""]},{"n":"музыка","ids":["C"]},{"n":" ","ids":["D"]},{"n":"Новости","ids":[]}]');
    expect(g.map((e) => '${e.name}:${e.ids.join(',')}'), ['Музыка:A,B', 'Новости:']);
    expect(CtSubGroups.decode('{}'), isEmpty);
    expect(CtSubGroups.decode(CtSubGroups.encode(g)).map((e) => e.name), ['Музыка', 'Новости']);
  });

  test('лента группы: только свои каналы, пустые страницы догружаются', () async {
    final feed = CtGroupFeed(
        _Pages([
          [_v('1', 'X'), _v('2', 'A')],
          [_v('3', 'Y')],
          [_v('4', 'B'), _v('5', 'Z')],
        ]),
        {'A', 'B'});
    final first = await feed.getItems();
    expect(first.map((v) => v.videoId), ['2', '4']);
    expect(feed.getHasMore(), false);
  });
}
