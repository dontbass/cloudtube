import 'dart:async';
import 'dart:io';

import 'package:cloudtube/cloudtube/nodpi_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late bool viaBypassOk;
  late bool directOk;
  late bool on;
  late int disabled;
  late List<String> messages;

  setUp(() {
    CtDpiGuard.reset();
    viaBypassOk = false;
    directOk = true;
    on = true;
    disabled = 0;
    messages = [];
    CtDpiGuard.active = () => on;
    CtDpiGuard.probe = ({required bool viaBypass}) async => viaBypass ? viaBypassOk : directOk;
    CtDpiGuard.disable = () async {
      disabled++;
      on = false;
    };
    CtDpiGuard.notify = messages.add;
  });

  test('через обход не отвечает, без обхода отвечает — обход выключается с сообщением', () async {
    expect(await CtDpiGuard.check(), isTrue);
    expect(disabled, 1);
    expect(messages, [CtDpiGuard.message]);
  });

  test('через обход отвечает — ничего не трогаем', () async {
    viaBypassOk = true;
    expect(await CtDpiGuard.check(), isFalse);
    expect(disabled, 0);
    expect(messages, isEmpty);
  });

  test('без обхода тоже не отвечает — дело не в обходе, не трогаем', () async {
    directOk = false;
    expect(await CtDpiGuard.check(), isFalse);
    expect(disabled, 0);
  });

  test('обход выключен — проверки нет', () async {
    on = false;
    expect(await CtDpiGuard.check(), isFalse);
    expect(disabled, 0);
  });

  test('выключает не чаще раза за запуск', () async {
    expect(await CtDpiGuard.check(), isTrue);
    on = true; // пользователь включил обход снова
    expect(await CtDpiGuard.check(), isFalse);
    expect(disabled, 1);
  });

  test('две сетевые ошибки подряд запускают проверку, одна — нет', () async {
    CtDpiGuard.fail(const SocketException('нет соединения'));
    await Future<void>.delayed(Duration.zero);
    expect(disabled, 0);
    CtDpiGuard.fail(TimeoutException('таймаут'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(disabled, 1);
  });

  test('ошибки YouTube (не сеть) не считаются', () async {
    CtDpiGuard.fail(Exception('видео недоступно'));
    CtDpiGuard.fail(Exception('видео недоступно'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(disabled, 0);
  });

  test('успешный запрос сбрасывает счёт ошибок', () async {
    CtDpiGuard.fail(const SocketException('нет соединения'));
    CtDpiGuard.ok();
    CtDpiGuard.fail(const SocketException('нет соединения'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(disabled, 0);
  });
}
