import 'dart:async';

import 'package:flutter/material.dart';

import 'clock.dart';
import 'prefs.dart';
import 'weather.dart';
import 'weather_icon.dart';

const _weekdays = ['понедельник', 'вторник', 'среда', 'четверг', 'пятница', 'суббота', 'воскресенье'];
const _months = [
  'января', 'февраля', 'марта', 'апреля', 'мая', 'июня',
  'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря',
];

/// «среда, 23 декабря».
String ctDateText(DateTime d) => '${_weekdays[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]}';

/// Заголовок дня прогноза: «Завтра, четверг 24 декабря» или «Пятница, 25 декабря».
String ctForecastTitle(DateTime d, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final days = DateTime(d.year, d.month, d.day).difference(today).inDays;
  final wd = _weekdays[d.weekday - 1];
  final date = '${d.day} ${_months[d.month - 1]}';
  if (days == 1) return 'Завтра, $wd $date';
  return '${wd[0].toUpperCase()}${wd.substring(1)}, $date';
}

/// Содержимое заставки на паузе: крупные часы и дата, под ними погода сейчас, которая
/// по очереди сменяется прогнозом на следующие дни и снова возвращается к текущей.
/// Вся заставка медленно перемещается по экрану, чтобы ничего не отпечаталось.
class CtPauseSaver extends StatefulWidget {
  final bool tv;

  const CtPauseSaver({super.key, this.tv = true});

  @override
  State<CtPauseSaver> createState() => _CtPauseSaverState();
}

class _CtPauseSaverState extends State<CtPauseSaver> {
  static const _spots = [
    Alignment(0, -0.1),
    Alignment(-0.55, -0.45),
    Alignment(0.5, -0.35),
    Alignment(0.45, 0.4),
    Alignment(-0.5, 0.35),
  ];
  static const _pageEvery = Duration(seconds: 8);

  Timer? _move, _page, _weather;
  int _spot = 0;
  int _pageIndex = 0;

  bool get _weatherOn => CtPrefs.hudWeather.value && CtWeather.city != null;

  @override
  void initState() {
    super.initState();
    _move = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _spot = (_spot + 1) % _spots.length);
    });
    _page = Timer.periodic(_pageEvery, (_) {
      if (mounted) setState(() => _pageIndex++);
    });
    if (_weatherOn) {
      unawaited(CtWeather.refresh());
      _weather = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(CtWeather.refresh()));
    }
  }

  @override
  void dispose() {
    _move?.cancel();
    _page?.cancel();
    _weather?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      // всё считается от высоты экрана: и на ТВ, и на телефоне в портрете, и в окне плеера
      final h = box.maxHeight.isFinite ? box.maxHeight : 540.0;
      final u = h / 100;
      return AnimatedAlign(
        alignment: _spots[_spot],
        duration: const Duration(seconds: 20),
        curve: Curves.easeInOut,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: EdgeInsets.all(u * 3),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              CtClock(
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: u * 20,
                  fontWeight: FontWeight.w200,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
              SizedBox(height: u * 1),
              _DateLine(size: u * 5),
              if (_weatherOn)
                ValueListenableBuilder<CtWeatherNow?>(
                  valueListenable: CtWeather.now,
                  builder: (context, w, _) => w == null ? const SizedBox.shrink() : _weatherPages(w, u),
                ),
              SizedBox(height: u * 3),
              Text(
                widget.tv ? 'Пауза — нажмите любую кнопку' : 'Пауза — коснитесь экрана',
                style: TextStyle(color: Colors.white38, fontSize: u * 3.2),
              ),
            ]),
          ),
        ),
      );
    });
  }

  Widget _weatherPages(CtWeatherNow w, double u) {
    final ahead = w.ahead.take(3).toList();
    final n = 1 + ahead.length;
    final i = _pageIndex % n;
    final Widget page = i == 0 ? _NowCard(w: w, u: u, city: CtWeather.city?.name ?? '') : _DayCard(d: ahead[i - 1], u: u);
    return Padding(
      padding: EdgeInsets.only(top: u * 4),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 700),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(begin: const Offset(0.15, 0), end: Offset.zero).animate(a),
              child: child,
            ),
          ),
          layoutBuilder: (current, previous) => Stack(alignment: Alignment.center, children: [...previous, if (current != null) current]),
          child: KeyedSubtree(key: ValueKey(i == 0 ? 'now' : ahead[i - 1].date.toIso8601String()), child: page),
        ),
        if (n > 1) ...[
          SizedBox(height: u * 2.4),
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (var k = 0; k < n; k++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                margin: EdgeInsets.symmetric(horizontal: u * 0.6),
                width: k == i ? u * 3.2 : u * 1.2,
                height: u * 1.2,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: k == i ? 0.85 : 0.3),
                  borderRadius: BorderRadius.circular(u),
                ),
              ),
          ]),
        ],
      ]),
    );
  }
}

/// Дата под часами; сама обновляется в полночь.
class _DateLine extends StatefulWidget {
  final double size;

  const _DateLine({required this.size});

  @override
  State<_DateLine> createState() => _DateLineState();
}

class _DateLineState extends State<_DateLine> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = ctDateText(DateTime.now());
    return Text('${d[0].toUpperCase()}${d.substring(1)}',
        style: TextStyle(color: Colors.white70, fontSize: widget.size, fontWeight: FontWeight.w400));
  }
}

class _NowCard extends StatelessWidget {
  final CtWeatherNow w;
  final double u;
  final String city;

  const _NowCard({required this.w, required this.u, required this.city});

  @override
  Widget build(BuildContext context) {
    final today = w.today;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      CtWeatherBadge(sky: w.sky, day: w.day, size: u * 18),
      SizedBox(width: u * 3),
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(city.isEmpty ? 'Сейчас' : 'Сейчас · $city',
            style: TextStyle(color: Colors.white60, fontSize: u * 3.6, letterSpacing: 0.5)),
        Text(w.tempText,
            style: TextStyle(color: Colors.white, fontSize: u * 11, fontWeight: FontWeight.w300, height: 1.1)),
        Text(ctSkyText(w.code), style: TextStyle(color: Colors.white70, fontSize: u * 4)),
        if (today != null)
          Text('днём ${ctTempText(today.max)} · ночью ${ctTempText(today.min)}',
              style: TextStyle(color: Colors.white54, fontSize: u * 3.4)),
      ]),
    ]);
  }
}

class _DayCard extends StatelessWidget {
  final CtDay d;
  final double u;

  const _DayCard({required this.d, required this.u});

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      CtWeatherBadge(sky: d.sky, day: true, size: u * 18),
      SizedBox(width: u * 3),
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(ctForecastTitle(d.date, DateTime.now()),
            style: TextStyle(color: Colors.white60, fontSize: u * 3.6, letterSpacing: 0.5)),
        Text.rich(
          TextSpan(children: [
            TextSpan(text: ctTempText(d.max)),
            TextSpan(text: ' / ${ctTempText(d.min)}', style: TextStyle(color: Colors.white54, fontSize: u * 7)),
          ]),
          style: TextStyle(color: Colors.white, fontSize: u * 11, fontWeight: FontWeight.w300, height: 1.1),
        ),
        Text(ctSkyText(d.code), style: TextStyle(color: Colors.white70, fontSize: u * 4)),
      ]),
    ]);
  }
}
