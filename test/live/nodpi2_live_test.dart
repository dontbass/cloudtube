// Временная живая проверка стратегий на настоящем YouTube (только ветка live-*, в main не попадает).
import 'dart:io';

import 'package:cloudtube/cloudtube/direct.dart';
import 'package:cloudtube/cloudtube/nodpi.dart';
import 'package:cloudtube/cloudtube/yt_fast.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CtNoDpi.testCiadpi = Platform.environment['CT_CIADPI'];
  CtNoDpi.testDoh = true; // запасной: на раннере DNS работает, адреса — от него
  ctDirectActive = true;
  CtYtFast.wantAdaptive = true;
  late String url;
  setUpAll(() async {
    final j = await CtYtFast.video('dQw4w9WgXcQ');
    url = ((j!['adaptiveFormats'] as List).cast<Map>().firstWhere((f) => '${f['type']}'.contains('avc1')))['url'];
  });
  test('DoH', () async {
    for (final h in ['www.youtube.com', 'redirector.googlevideo.com', 'i.ytimg.com']) {
      final a = await CtDoh.resolve(h);
      stdout.writeln('  DoH $h → ${a.map((e) => e.address).join(', ')}');
      expect(a, isNotEmpty);
    }
  });
  for (final st in ctDpiStrategies.skip(1)) {
    test('стратегия ${st.id} «${st.title}»', () async {
      final p = CtDpiProxy(fixed: st.id, allTargets: true);
      await p.start();
      final c = HttpClient()..findProxy = ((_) => 'PROXY 127.0.0.1:${p.port}');
      final sw = Stopwatch()..start();
      String res;
      try {
        final r1 = await (await c.getUrl(Uri.parse('https://www.youtube.com/generate_204'))).close().timeout(const Duration(seconds: 12));
        await r1.drain<void>();
        final rq = await c.getUrl(Uri.parse(url));
        rq.headers.set('range', 'bytes=0-3145727');
        ctDirectStreamHeaders(url).forEach(rq.headers.set);
        final rs = await rq.close().timeout(const Duration(seconds: 12));
        var n = 0;
        await rs.forEach((d) => n += d.length).timeout(const Duration(seconds: 15));
        res = '204=${r1.statusCode}, видео ${rs.statusCode} ${n ~/ 1024} КБ за ${sw.elapsedMilliseconds} мс';
      } catch (e) {
        res = 'ОШИБКА $e ${p.byeDpi.tail.take(3).join(' / ')}';
      }
      c.close(force: true);
      await p.stop();
      stdout.writeln('  [${st.id}] ${st.title}: $res');
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
