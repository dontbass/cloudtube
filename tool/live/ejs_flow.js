// Проверка схемы решателя из lib/cloudtube/yt_js.dart на настоящем плеере (Node, как в WebView).
const fs = require('fs');
const UA_PAGE = 'Mozilla/5.0 (Linux armeabi-v7a; Android 7.1.2; Fire OS 6.0) Cobalt/22.lts.3.306369-gold (unlike Gecko) v8/8.8.278.8-jit gles Starboard/13, Amazon_ATV_mediatek8695_2019/NS6294 (Amazon, AFTMM, Wireless) com.amazon.firetv.youtube/22.3.r2.v66.0';
const UA = 'Mozilla/5.0 (DirectFB; Linux x86_64) Cobalt/4.13031-qa (unlike Gecko) Starboard/1';
(async () => {
  const lib = fs.readFileSync('assets/ejs/yt.solver.lib.min.js', 'utf8');
  const core = fs.readFileSync('assets/ejs/yt.solver.core.min.js', 'utf8');
  const load = new Function('lib', 'core', `try { (0, eval)(lib + "\\n;Object.assign(globalThis, lib);\\n" + core + "\\n;globalThis.jsc = (typeof jsc !== 'undefined') ? jsc : globalThis.jsc;"); globalThis.__ctPP = {}; return typeof globalThis.jsc; } catch (e) { return "ERR " + (e && e.stack || e); }`);
  console.log('load:', load(lib, core));
  const tv = await (await fetch('https://www.youtube.com/tv', {headers: {'User-Agent': UA_PAGE}})).text();
  let pu = /"player_url":"(.*?)"/.exec(tv)[1].replace(/\\\//g, '/'); if (pu.startsWith('/')) pu = 'https://www.youtube.com' + pu;
  const visitor = (/"visitorData":"(.*?)"/.exec(tv) || [])[1];
  const player = await (await fetch(pu)).text();
  const sts = +/signatureTimestamp:(\d+)/.exec(player)[1];
  const prep = new Function('player', 'url', `try { const out = jsc({type: 'player', player: player, requests: [{type: 'n', challenges: ['AAAAAAAAAAAAAAAA']}], output_preprocessed: true}); if (!out || !out.preprocessed_player) return "ERR нет: " + JSON.stringify(out).slice(0, 200); globalThis.__ctPP[url] = out.preprocessed_player; return "ok"; } catch (e) { return "ERR " + (e && e.stack || e); }`);
  let t = Date.now(); console.log('prepare:', prep(player, pu), (Date.now() - t) + ' ms', 'pp size', (globalThis.__ctPP[pu] || '').length);
  const r = await (await fetch('https://www.youtube.com/youtubei/v1/player', {method: 'POST', headers: {'Content-Type': 'application/json', 'User-Agent': UA, 'X-Youtube-Client-Name': '7', 'X-Youtube-Client-Version': '5.20260901', 'X-Goog-Visitor-Id': visitor},
    body: JSON.stringify({context: {client: {clientName: 'TVHTML5', clientVersion: '5.20260901', clientScreen: 'WATCH', userAgent: UA, acceptLanguage: 'ru', acceptRegion: 'RU', utcOffsetMinutes: '180', visitorData: visitor}, user: {enableSafetyMode: false, lockedSafetyMode: false}}, playbackContext: {contentPlaybackContext: {html5Preference: 'HTML5_PREF_WANTS', lactMilliseconds: 60000, isInlinePlaybackNoAd: true, signatureTimestamp: sts}, devicePlaybackCapabilities: {supportsVp9Encoding: true, supportXhr: false}}, racyCheckOk: true, contentCheckOk: true, videoId: 'dQw4w9WgXcQ'})})).json();
  console.log('player:', r.playabilityStatus && r.playabilityStatus.status, r.playabilityStatus && r.playabilityStatus.reason || '');
  console.log('videoDetails:', JSON.stringify(Object.fromEntries(Object.entries(r.videoDetails || {}).map(([k, v]) => [k, typeof v === 'string' ? v.slice(0, 40) : (Array.isArray(v) ? 'array' : typeof v)]))));
  console.log('microformat:', Object.keys(r.microformat || {}).join(','), JSON.stringify(r.microformat || {}).slice(0, 300));
  const fmts = r.streamingData.adaptiveFormats;
  const q = new URLSearchParams(fmts[0].signatureCipher);
  const s = q.get('s'), url = new URL(q.get('url')), n = url.searchParams.get('n');
  const solve = new Function('url', 'reqs', `try { const pp = globalThis.__ctPP[url]; if (!pp) return "ERR плеер не разобран"; const r = jsc({type: 'preprocessed', preprocessed_player: pp, requests: reqs}); return JSON.stringify(r); } catch (e) { return "ERR " + (e && e.stack || e); }`);
  for (const round of [1, 2, 3]) {
    t = Date.now();
    const out = solve(pu, [{type: 'sig', challenges: [s]}, {type: 'n', challenges: [n]}]);
    console.log('solve#' + round + ':', (Date.now() - t) + ' ms', out.slice(0, 160));
    if (round === 1) {
      const d = JSON.parse(out); const map = {}; for (const x of d.responses) Object.assign(map, x.data);
      url.searchParams.set(q.get('sp') || 'signature', map[s]); url.searchParams.set('n', map[n]); url.searchParams.set('range', '0-9999');
      const g = await fetch(url, {headers: {'User-Agent': UA}}); console.log('stream:', g.status, (await g.arrayBuffer()).byteLength, 'bytes');
    }
  }
})().catch(e => { console.log('FAIL', e); process.exit(1); });
