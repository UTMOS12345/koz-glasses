// KO'Z glasses web app: one screen for the breadboard ESP32-CAM (firmware v12).
//   /status  -> {"cm":N}  live distance, polled ~4x a second
//   /capture -> JPEG      photo for "Read text" (Tesseract -> Groq) or "What's around" (Gemini)
// Groq / Gemini go through the local proxy in scripts/serve.py. Keys live in config.js.
'use strict';

const CFG = window.GLASSES_CONFIG || {};
const $ = (id) => document.getElementById(id);
const ui = {
  lang: $('lang'), form: $('connect-form'), ip: $('ip'), conn: $('conn'),
  dist: document.querySelector('.distance'), cm: $('cm'), cmLabel: $('cm-label'),
  read: $('read'), around: $('around'), state: $('state'), result: $('result'),
  photo: $('photo'), photoEmpty: $('photo-empty'),
};

// ---------- language ----------
const L = {
  eng: {
    ocr: 'eng', tts: 'en-US',
    connected: 'Glasses connected', lost: 'Glasses not responding', back: 'Glasses back online',
    connectFirst: 'Connect the glasses first', camera: 'Camera not responding',
    noText: 'No text found', ocrErr: 'Text reading failed', aiErr: 'AI not available, try again',
    engineErr: 'Text engine not loaded',
    photo: 'Taking photo…', reading: 'Reading text…', cleaning: 'Cleaning up text…', looking: 'Looking around…',
    ready: 'Ready', notConnected: 'Not connected', connecting: 'Connecting…', noEcho: 'no echo', cmText: 'cm',
    liveBtn: 'Live view', mirrorBtn: '↔ Mirror', flipBtn: '↕ Flip', liveWait: 'Starting video…', liveErr: 'No video, retrying…',
    modeTag: '● glasses button', modeRead: 'Mode: read text', modeAround: "Mode: what's around",
    readBtn: 'Read text', aroundBtn: "What's around", connectBtn: 'Connect', ipHint: 'Camera IP, e.g. 192.168.43.57', noPhoto: 'No photo yet',
  },
  rus: {
    ocr: 'rus+eng', tts: 'ru-RU',
    connected: 'Очки подключены', lost: 'Очки не отвечают', back: 'Очки снова на связи',
    connectFirst: 'Сначала подключите очки', camera: 'Камера не отвечает',
    noText: 'Текст не найден', ocrErr: 'Ошибка распознавания', aiErr: 'ИИ недоступен, попробуйте ещё раз',
    engineErr: 'Движок текста не загружен',
    photo: 'Снимаю…', reading: 'Читаю текст…', cleaning: 'Исправляю текст…', looking: 'Смотрю вокруг…',
    ready: 'Готово', notConnected: 'Не подключено', connecting: 'Подключаю…', noEcho: 'нет эха', cmText: 'см',
    liveBtn: 'Видео', mirrorBtn: '↔ Отразить', flipBtn: '↕ Перевернуть', liveWait: 'Запускаю видео…', liveErr: 'Нет видео, повторяю…',
    modeTag: '● кнопка очков', modeRead: 'Режим: читать текст', modeAround: 'Режим: что вокруг',
    readBtn: 'Читать текст', aroundBtn: 'Что вокруг', connectBtn: 'Подключить', ipHint: 'IP камеры, напр. 192.168.43.57', noPhoto: 'Фото ещё нет',
  },
};
const t = (k) => L[ui.lang.value][k];

// ---------- speech ----------
function speak(text) {
  speechSynthesis.cancel();
  const u = new SpeechSynthesisUtterance(text);
  u.lang = t('tts');
  const voice = speechSynthesis.getVoices().find((v) => v.lang.startsWith(u.lang.slice(0, 2)));
  if (voice) u.voice = voice;
  u.rate = 0.95;
  speechSynthesis.speak(u);
}
speechSynthesis.onvoiceschanged = () => speechSynthesis.getVoices();

let audio = null;
function blip() {   // short "shutter" sound, so the user knows the press was taken
  if (!audio) return;
  const o = audio.createOscillator(), g = audio.createGain();
  o.frequency.value = 880; g.gain.value = 0.15;
  o.connect(g).connect(audio.destination);
  o.start(); o.stop(audio.currentTime + 0.1);
}

function setState(text, cls = '') { ui.state.textContent = text; ui.state.className = `state ${cls}`; }
function fail(key, detail) {
  console.warn(key, detail || '');
  setState(t(key) + (detail ? ` (${String(detail).slice(0, 140)})` : ''), 'bad');
  speak(t(key));
}

// ---------- AI (OpenAI-compatible chat via local proxy) ----------
const GROQ = {
  name: 'Groq', base: '/proxy/groq/openai/v1', key: CFG.groqKey || '',
  models: ['openai/gpt-oss-120b', 'qwen/qwen3.8-27b', 'openai/gpt-oss-20b'], maxTokens: 2048,
  system: 'You help people with poor eyesight. Do not think out loud; output only the result.',
};
const GEMINI = {
  name: 'Gemini', base: '/proxy/gemini/v1beta/openai', key: CFG.geminiKey || '',
  models: ['gemini-flash-lite-latest'], maxTokens: 600,
  system: 'You are a navigation voice assistant for a blind person. Be brief and factual.',
};
const POLISH_PROMPT = 'Below is text recognised by OCR from a photo. It has recognition errors, junk characters and broken lines. Fix obvious OCR errors, remove junk, restore normal paragraphs and lists. Add nothing, do not change meaning, numbers, names, dates or addresses. Keep the original language. Reply with the corrected text only.';
const DESCRIBE_PROMPT = {
  eng: 'This is a frame from smart glasses worn by a blind person; the camera looks where they look. Tell them briefly what is around so they can orient themselves. Only facts actually visible, nothing invented, no flowery language, no intro. Short phrases; give rough distance in steps or metres if possible. Safety first.\nAnswer exactly in this format, one per line:\nDanger: <stairs, hole, car, obstacle, open door…; or "none">\nAhead: <...>\nLeft: <...>\nRight: <...>\nBelow: <floor, steps, kerb, objects>\nText: <signs, labels; or "none">\nIf nothing is visible in a direction, write "nothing". Answer in English.',
  rus: 'Это кадр с камеры умных очков, которые носит незрячий человек; камера смотрит туда же, куда он. Коротко скажи, что вокруг, чтобы он мог сориентироваться. Только реально видимые факты, ничего не выдумывай, без художественных описаний и вступлений. Короткие фразы; указывай примерное расстояние в шагах или метрах. Сначала безопасность.\nОтветь строго в формате, каждая строка с новой строки:\nОпасность: <ступеньки, яма, машина, препятствие, открытая дверь…; или «нет»>\nВпереди: <...>\nСлева: <...>\nСправа: <...>\nСнизу: <пол, ступени, бордюр, предметы>\nТекст: <вывески, таблички; или «нет»>\nЕсли в стороне ничего не видно — «ничего». Отвечай по-русски.',
};

class HttpError extends Error { constructor(code, text) { super(text); this.code = code; } }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const stripThink = (s) => s.replace(/<think>[\s\S]*?(<\/think>|$)/g, '').trim();

async function chatOnce(p, model, content, signal) {
  const body = {
    model, temperature: 0.1, max_tokens: p.maxTokens, stream: false,
    messages: [{ role: 'system', content: p.system }, { role: 'user', content }],
  };
  if (/gpt-oss/.test(model)) body.reasoning_effort = 'low';
  const res = await fetch(`${p.base}/chat/completions`, {
    method: 'POST', signal,
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${p.key}` },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new HttpError(res.status, text.slice(0, 200));
  const answer = stripThink(JSON.parse(text).choices?.[0]?.message?.content || '');
  if (!answer) throw new HttpError(0, 'empty answer');
  return answer;
}

// Try each model; retry briefly on rate limit / overload.
async function chat(p, content, timeoutMs) {
  if (!p.key) throw new Error(`no ${p.name} key in config.js`);
  const signal = AbortSignal.timeout(timeoutMs);
  const errors = [];
  for (const m of p.models) {
    for (let attempt = 0; attempt < 2; attempt++) {
      try { return await chatOnce(p, m, content, signal); } catch (e) {
        if (signal.aborted) throw new Error(`${p.name} timeout`);
        if ([429, 500, 502, 503].includes(e.code) && attempt === 0 && !/per day|daily|TPD|RPD/i.test(e.message)) {
          await sleep(3000); continue;
        }
        errors.push(`${m}: ${e.code || ''} ${e.message}`);
        break;
      }
    }
  }
  throw new Error(errors.join(' · '));
}

// ---------- OCR (Tesseract.js, local files in vendor/, CDN fallback) ----------
const CDN = {
  script: 'https://cdn.jsdelivr.net/npm/tesseract.js@5/dist/tesseract.min.js',
  worker: 'https://cdn.jsdelivr.net/npm/tesseract.js@5/dist/worker.min.js',
  core: 'https://cdn.jsdelivr.net/npm/tesseract.js-core@5',
  lang: 'https://tessdata.projectnaptha.com/4.0.0',
};
const LOCAL = { script: 'vendor/tesseract.min.js', worker: 'vendor/worker.min.js', core: 'vendor/core', lang: 'vendor/lang' };
let useLocal = false, worker = null, workerLang = null, engineReady = false;

const loadScript = (src) => new Promise((ok, bad) => {
  const s = document.createElement('script');
  s.src = src; s.onload = ok; s.onerror = bad;
  document.head.appendChild(s);
});
async function exists(url) {
  try { return (await fetch(url, { method: 'HEAD', cache: 'no-store' })).ok; } catch { return false; }
}

async function initEngine() {
  useLocal = (await exists(LOCAL.worker)) && (await exists(`${LOCAL.core}/tesseract-core-simd-lstm.wasm.js`));
  try { await loadScript(useLocal ? LOCAL.script : CDN.script); } catch { useLocal = false; await loadScript(CDN.script); }
  engineReady = true;
  await getWorker(t('ocr'));   // warm up so the first read is fast
}

// One worker at a time: calls are queued so warm-up, language change and a read can't race.
let workerQueue = Promise.resolve();
function getWorker(lang) {
  const p = workerQueue.then(() => makeWorker(lang));
  workerQueue = p.catch(() => {});
  return p;
}
async function makeWorker(lang) {
  if (worker && workerLang === lang) return worker;
  if (worker) { await worker.terminate(); worker = null; }
  const langs = lang.split('+');
  const local = (await Promise.all(langs.map((l) => exists(`${LOCAL.lang}/${l}.traineddata.gz`)))).every(Boolean);
  worker = await Tesseract.createWorker(langs, 1, {
    workerPath: useLocal ? LOCAL.worker : CDN.worker,
    corePath: useLocal ? LOCAL.core : CDN.core,
    langPath: local ? LOCAL.lang : CDN.lang,
  });
  await worker.setParameters({ tessedit_pageseg_mode: '3', preserve_interword_spaces: '1', user_defined_dpi: '300' });
  workerLang = lang;
  return worker;
}

// Grayscale + histogram stretch + a little contrast (the "gray" mode that worked best).
function prepare(img) {
  const long = Math.max(img.width, img.height);
  const scale = long > 2400 ? 2400 / long : long < 1400 ? 1400 / long : 1;
  const c = document.createElement('canvas');
  c.width = Math.round(img.width * scale); c.height = Math.round(img.height * scale);
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(img, 0, 0, c.width, c.height);
  const data = ctx.getImageData(0, 0, c.width, c.height);
  const d = data.data, n = d.length / 4;
  const gray = new Uint8ClampedArray(n), hist = new Uint32Array(256);
  for (let i = 0; i < n; i++) { gray[i] = 0.299 * d[i * 4] + 0.587 * d[i * 4 + 1] + 0.114 * d[i * 4 + 2]; hist[gray[i]]++; }
  let lo = 0, hi = 255, acc = 0;
  while (lo < 255 && (acc += hist[lo]) < n * 0.01) lo++;
  acc = 0;
  while (hi > 0 && (acc += hist[hi]) < n * 0.01) hi--;
  const range = Math.max(1, hi - lo);
  for (let i = 0; i < n; i++) {
    const v = (((gray[i] - lo) / range) * 255 - 128) * 1.2 + 128;
    d[i * 4] = d[i * 4 + 1] = d[i * 4 + 2] = v;
  }
  ctx.putImageData(data, 0, 0);
  return c;
}

// Is this worth sending to the AI, or is it just noise / a short sign?
function looksLikeText(text, conf) {
  const letters = (text.match(/\p{L}/gu) || []).length;
  const compact = text.replace(/\s+/g, '').length;
  const words = (text.match(/\p{L}{3,}/gu) || []).filter((w) => /[аеёиоуыэюяaeiouy]/iu.test(w)).length;
  return letters >= 25 && words >= 4 && letters / Math.max(1, compact) >= 0.55 && conf >= 40;
}
const hasRealWord = (text) => (text.match(/\p{L}{3,}/gu) || []).some((w) => /[аеёиоуыэюяaeiouy]/iu.test(w));

async function ocr(img) {
  const w = await getWorker(t('ocr'));
  const { data } = await w.recognize(prepare(img), {}, { text: true, tsv: true });
  const text = OcrLayout.build(OcrLayout.parseTsv(data.tsv), 40).pretty || OcrLayout.cleanRaw(data.text);
  return { text, conf: data.confidence };
}

// ---------- camera ----------
let base = '';   // http://<ip>
let busy = false;        // a Read / What's around is running
let capturing = false;   // /capture in flight: the camera serves one request at a time

async function takePhoto() {
  let blob;
  capturing = true;
  try {
    const r = await fetch(`${base}/capture?t=${Date.now()}`, { cache: 'no-store', signal: AbortSignal.timeout(10000) });
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    blob = await r.blob();
  } finally { capturing = false; }
  if (!blob.size) throw new Error('empty photo');
  if (ui.photo.src) URL.revokeObjectURL(ui.photo.src);
  ui.photo.src = URL.createObjectURL(blob);
  ui.photo.hidden = false; ui.photoEmpty.hidden = true;
  return createImageBitmap(blob);
}

async function run(kind) {
  if (busy) return;   // ignore presses while working
  if (!base) { fail('connectFirst'); return; }
  if (kind === 'read' && !engineReady) { fail('engineErr'); return; }
  busy = true; setButtons();
  speechSynthesis.cancel();
  blip();
  ui.result.textContent = '';
  try {
    setState(t('photo'), 'busy');
    let img;
    try { img = await takePhoto(); } catch (e) { fail('camera', e.message); return; }

    if (kind === 'around') {
      setState(t('looking'), 'busy');
      const scale = Math.min(1, 1600 / Math.max(img.width, img.height));
      const c = document.createElement('canvas');
      c.width = Math.round(img.width * scale); c.height = Math.round(img.height * scale);
      c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
      const url = c.toDataURL('image/jpeg', 0.88);
      let answer;
      try {
        answer = await chat(GEMINI, [
          { type: 'text', text: DESCRIBE_PROMPT[ui.lang.value] },
          { type: 'image_url', image_url: { url } },
        ], 30000);
      } catch (e) { fail('aiErr', e.message); return; }
      show(answer);
      return;
    }

    setState(t('reading'), 'busy');
    let raw, conf;
    try { ({ text: raw, conf } = await ocr(img)); } catch (e) { fail('ocrErr', e.message || e); return; }
    raw = raw.trim();
    if (!looksLikeText(raw, conf)) {   // short sign or noise: no AI, speak it if it has a real word
      if (raw && hasRealWord(raw)) show(raw); else fail('noText');
      return;
    }
    setState(t('cleaning'), 'busy');
    let text = raw;
    try {
      text = await chat(GROQ, `${POLISH_PROMPT}\n\nTEXT:\n"""\n${raw.slice(0, 6000)}\n"""`, 20000);
    } catch (e) {
      console.warn('Groq failed, speaking raw OCR:', e.message);   // fall back to raw text
    }
    show(text);
  } catch (e) {
    fail('aiErr', e.message || e);
  } finally {
    busy = false; setButtons();
  }
}

function show(text) {
  ui.result.textContent = text;
  setState(t('ready'));
  speak(text);
}

function setButtons() {
  ui.read.disabled = ui.around.disabled = !base || busy;
  $('live').disabled = $('mirror').disabled = $('flip').disabled = !base;
}

// ---------- live view + orientation (only while Live is on: the camera serves one viewer) ----------
let liveOn = false, liveRetry = null;
const liveImg = $('live-img'), liveMsg = $('live-msg');
const BLANK = 'data:image/gif;base64,R0lGODlhAQABAAAAACw=';

function startLive() {
  clearTimeout(liveRetry);
  if (!liveOn || !base) return;
  liveMsg.textContent = t('liveWait');
  liveImg.src = `http://${base.slice(7).replace(/:\d+$/, '')}:81/stream?t=${Date.now()}`;
}
function setLive(on) {
  liveOn = on && !!base;
  $('live').setAttribute('aria-pressed', String(liveOn));
  $('live-box').hidden = !liveOn;
  if (liveOn) startLive();
  else { clearTimeout(liveRetry); liveImg.src = BLANK; }   // closes the stream on the camera
}
liveImg.addEventListener('load', () => { if (liveOn && liveImg.src !== BLANK) liveMsg.textContent = ''; });
liveImg.addEventListener('error', () => {
  if (!liveOn) return;
  liveMsg.textContent = t('liveErr');
  liveRetry = setTimeout(startLive, 2000);
});

let orient = null;   // { vflip, hmirror } as the camera reports it
function showOrient() {
  $('mirror').setAttribute('aria-pressed', String(!!orient?.hmirror));
  $('flip').setAttribute('aria-pressed', String(!!orient?.vflip));
}
async function sendOrient(query = '') {
  try {
    const r = await fetch(`${base}/orient${query}`, { cache: 'no-store', signal: AbortSignal.timeout(3000) });
    orient = await r.json();
    showOrient();
  } catch {}
}
// Re-apply the user's last choice (saved in this browser), or just read the camera's current state.
function applySavedOrient() {
  let saved = null;
  try { saved = JSON.parse(localStorage.getItem('glassesOrient')); } catch {}
  return sendOrient(saved ? `?vflip=${saved.vflip}&hmirror=${saved.hmirror}` : '');
}
function toggleOrient(key) {
  if (!orient) return;
  const next = { vflip: orient.vflip, hmirror: orient.hmirror, [key]: orient[key] ? 0 : 1 };
  try { localStorage.setItem('glassesOrient', JSON.stringify(next)); } catch {}
  sendOrient(`?vflip=${next.vflip}&hmirror=${next.hmirror}`);
}

// ---------- connection + live distance ----------
let pollId = 0, online = false, wasOnline = false, misses = 0;

// ---------- glasses button: short press = run the current mode, hold = switch mode ----------
let mode = 'read';
try { if (localStorage.getItem('glassesMode') === 'around') mode = 'around'; } catch {}
let lastBtn = null, lastHold = null;   // counters from /status; null = not seen yet
function showMode() {
  ui.read.classList.toggle('mode', mode === 'read');
  ui.around.classList.toggle('mode', mode === 'around');
  ui.read.dataset.mode = ui.around.dataset.mode = t('modeTag');
}
function switchMode() {
  mode = mode === 'read' ? 'around' : 'read';
  try { localStorage.setItem('glassesMode', mode); } catch {}
  showMode();
  if (!busy) speak(t(mode === 'read' ? 'modeRead' : 'modeAround'));
}
function handleButton(j) {
  if (typeof j.btn !== 'number') return;   // older firmware: no button
  // First reading, or the camera rebooted (counters went back): just remember them.
  if (lastBtn === null || j.btn < lastBtn || j.hold < lastHold) { lastBtn = j.btn; lastHold = j.hold; return; }
  if (j.hold > lastHold) switchMode();
  if (j.btn > lastBtn) run(mode);          // ignored while busy, like the keys
  lastBtn = j.btn; lastHold = j.hold;
}

function setConn(text, cls) { ui.conn.textContent = text; ui.conn.className = `conn ${cls}`; }
function showDistance(cm) {
  const ok = typeof cm === 'number' && cm >= 0;
  ui.cm.textContent = ok ? cm : '—';
  ui.cmLabel.textContent = ok ? t('cmText') : t('noEcho');
  ui.dist.classList.toggle('near', ok && cm < 40);   // same as ALERT_CM in firmware
}

async function poll(id) {
  while (id === pollId) {
    if (!capturing) {   // don't compete with the photo download
      try {
        const j = await (await fetch(`${base}/status`, { cache: 'no-store', signal: AbortSignal.timeout(2000) })).json();
        if (id !== pollId) return;
        misses = 0;
        showDistance(j.cm);
        handleButton(j);
        if (!online) {
          online = true; setConn(`${t('connected')} · ${base.slice(7)}`, 'ok'); speak(t(wasOnline ? 'back' : 'connected')); wasOnline = true;
          applySavedOrient();          // camera may have rebooted: restore mirror / flip
          if (liveOn) startLive();
        }
      } catch {
        if (id !== pollId) return;
        if (++misses >= 3 && online) { online = false; setConn(`${t('lost')} · ${base.slice(7)}`, 'bad'); showDistance(null); speak(t('lost')); }
        if (misses === 3 && !wasOnline) { setConn(`${t('lost')} · ${base.slice(7)}`, 'bad'); speak(t('lost')); }
      }
    }
    await sleep(250);
  }
}

ui.form.addEventListener('submit', (e) => {
  e.preventDefault();
  const ip = ui.ip.value.trim().replace(/^https?:\/\//, '').replace(/\/.*$/, '');
  if (!ip) { ui.ip.focus(); return; }
  try { localStorage.setItem('glassesIp', ip); } catch {}
  if (!audio) { try { audio = new AudioContext(); } catch {} }
  setLive(false);
  base = `http://${ip}`;
  online = false; wasOnline = false; misses = 0; lastBtn = lastHold = null;
  setConn(`${t('connecting')} ${ip}`, '');
  showDistance(null);
  setButtons();
  document.activeElement.blur();   // so Space / Enter go to the app, not the form
  poll(++pollId);
});

ui.read.addEventListener('click', () => { ui.read.blur(); run('read'); });
$('live').addEventListener('click', () => { $('live').blur(); setLive(!liveOn); });
$('mirror').addEventListener('click', () => { $('mirror').blur(); toggleOrient('hmirror'); });
$('flip').addEventListener('click', () => { $('flip').blur(); toggleOrient('vflip'); });
ui.around.addEventListener('click', () => { ui.around.blur(); run('around'); });
function applyLang() {
  document.documentElement.lang = ui.lang.value === 'rus' ? 'ru' : 'en';
  $('read-label').textContent = t('readBtn');
  $('around-label').textContent = t('aroundBtn');
  $('connect').textContent = t('connectBtn');
  showMode();
  $('live').firstChild.textContent = t('liveBtn') + ' ';
  $('mirror').textContent = t('mirrorBtn');
  $('flip').textContent = t('flipBtn');
  ui.ip.placeholder = t('ipHint');
  ui.photoEmpty.textContent = t('noPhoto');
  if (!base) setConn(t('notConnected'), '');
  else if (online) setConn(`${t('connected')} · ${base.slice(7)}`, 'ok');
  showDistance(ui.cm.textContent === '—' ? null : +ui.cm.textContent);
  if (!busy && !ui.state.classList.contains('bad') && engineReady) setState(t('ready'));
}
ui.lang.addEventListener('change', () => {
  try { localStorage.setItem('glassesLang', ui.lang.value); } catch {}
  applyLang();
  ui.lang.blur();
  if (engineReady && !busy) getWorker(t('ocr')).catch(() => {});   // preload the new language
});

document.addEventListener('keydown', (e) => {
  if (e.ctrlKey || e.altKey || e.metaKey || e.repeat) return;
  if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName)) return;   // typing the IP
  if (e.key === ' ') { e.preventDefault(); run('read'); }
  else if (e.key === 'Enter') { e.preventDefault(); run('around'); }
  else if (e.key === 'l' || e.key === 'L' || e.key === 'д' || e.key === 'Д') { if (base) setLive(!liveOn); }
});

// ---------- start ----------
try {
  ui.ip.value = localStorage.getItem('glassesIp') || '';
  const lang = localStorage.getItem('glassesLang');
  if (lang && L[lang]) ui.lang.value = lang;
} catch {}
applyLang();
if (location.protocol === 'file:') setState('Open via: python3 scripts/serve.py', 'bad');
else initEngine().then(() => { if (!busy) setState(t('ready')); })
  .catch((e) => setState(`${t('engineErr')}: ${e.message || e}`, 'bad'));
