import 'package:cloudtube/cloudtube/storyboard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const spec = r'https://i.ytimg.com/sb/ID/storyboard3_L$L/$N.jpg?sqp=x'
      r'|48#27#100#10#10#0#default#rs$A'
      r'|80#45#108#10#10#2000#M$M#rs$B'
      r'|160#90#108#5#5#2000#M$M#rs$C';

  test(r'раскадровка: берётся самый крупный уровень с листами M$M, адрес и подпись верные', () {
    final sb = ctParseStoryboardSpec(spec, 212000)!;
    expect(sb.width, 160);
    expect(sb.height, 90);
    expect(sb.cols, 5);
    expect(sb.template, r'https://i.ytimg.com/sb/ID/storyboard3_L2/M$M.jpg?sqp=x&sigh=rs$C');
    // 0 с — лист 0, кадр (0,0); 2 с — кадр (1,0); 52 с — 26-й кадр: лист 1, (0,0)
    expect(sb.frameAt(Duration.zero), (r'https://i.ytimg.com/sb/ID/storyboard3_L2/M0.jpg?sqp=x&sigh=rs$C', 0, 0));
    expect(sb.frameAt(const Duration(seconds: 2)).$2, 1);
    final f = sb.frameAt(const Duration(seconds: 52));
    expect(f.$1.contains('/M1.jpg'), isTrue);
    expect((f.$2, f.$3), (1, 0));
    // за концом ролика — последний кадр
    expect(sb.frameAt(const Duration(hours: 5)).$1.contains('/M4.jpg'), isTrue);
  });

  test('раскадровка: интервал 0 — равномерно по длительности; мусор — null', () {
    final sb = ctParseStoryboardSpec(r'https://x/$L/$N.jpg?a=1|160#90#100#10#10#0#M$M#s', 100000)!;
    expect(sb.intervalMs, 1000);
    expect(ctParseStoryboardSpec('abc', 1000), isNull);
    expect(ctParseStoryboardSpec(r'https://x|48#27#100#10#10#0#default#s', 1000), isNull);
  });

  test('раскадровка Invidious', () {
    final sb = ctParseInvidiousStoryboards([
      {'templateUrl': r'https://i.ytimg.com/sb/ID/storyboard3_L1/M$M.jpg?sigh=a', 'width': 80, 'height': 45, 'count': 100, 'interval': 2000, 'storyboardWidth': 10, 'storyboardHeight': 10},
      {'templateUrl': r'https://i.ytimg.com/sb/ID/storyboard3_L2/M$M.jpg?sigh=b', 'width': 160, 'height': 90, 'count': 100, 'interval': 2000, 'storyboardWidth': 5, 'storyboardHeight': 5},
    ])!;
    expect(sb.width, 160);
    expect(sb.cols, 5);
    expect(ctParseInvidiousStoryboards(null), isNull);
  });
}
