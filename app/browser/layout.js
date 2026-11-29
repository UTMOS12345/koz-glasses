// Восстановление нормального текста из "сырого" вывода Tesseract.
// Вход: слова с координатами и уверенностью (из TSV).
// Выход: аккуратные абзацы без мусора, переносов и рваных строк.
'use strict';

const OcrLayout = (() => {
  const LIST_RE = /^([-–—•*·▪●]|\d{1,3}[.)]|[a-zа-яё][.)])\s/iu;
  const END_RE = /[.!?:;…»")]$/u;

  /** Разбор TSV-вывода Tesseract (level 5 = слово). */
  function parseTsv(tsv) {
    const words = [];
    for (const row of (tsv || '').split('\n')) {
      const c = row.split('\t');
      if (c.length < 12 || c[0] !== '5') continue;
      const conf = parseFloat(c[10]);
      const text = c.slice(11).join('\t').trim();
      if (!text || !(conf >= 0)) continue;
      const x = +c[6], y = +c[7], w = +c[8], h = +c[9];
      words.push({ block: +c[2], par: +c[3], line: +c[4], conf, text, x0: x, y0: y, x1: x + w, y1: y + h });
    }
    return words;
  }

  function wordOk(w, minConf) {
    const t = w.text;
    if (!/[\p{L}\p{N}]/u.test(t)) return w.conf >= 60 && t.length <= 3; // одиночная пунктуация
    return w.conf >= minConf;
  }

  function lineOk(ln) {
    const t = ln.text.replace(/\s/g, '');
    if (!t) return false;
    const alnum = (t.match(/[\p{L}\p{N}]/gu) || []).length;
    if (alnum / t.length < 0.5) return false;        // строка из палок и точек
    if (t.length <= 2 && ln.conf < 70) return false; // случайные 1–2 символа
    return ln.conf >= 35;
  }

  function paragraphText(lines) {
    const maxW = Math.max(...lines.map((l) => l.x1 - l.x0));
    let out = '';
    lines.forEach((ln, i) => {
      const t = ln.text;
      if (i === 0) { out = t; return; }
      const prev = lines[i - 1];
      const prevShort = (prev.x1 - prev.x0) < maxW * 0.65;
      // перенос слова: "распоз-" + "навание"
      if (/\p{L}[-‐­]$/u.test(out) && /^\p{Ll}/u.test(t)) { out = out.slice(0, -1) + t; return; }
      // пункт списка или короткая строка (заголовок, адрес, конец абзаца)
      if (LIST_RE.test(t) || (prevShort && (END_RE.test(prev.text) || /^\p{Lu}/u.test(t)))) {
        out += '\n' + t; return;
      }
      out += ' ' + t; // та же фраза продолжается на следующей строке
    });
    return out.replace(/\s+([,.!?:;])/g, '$1');
  }

  /**
   * @returns {{pretty:string, lines:string, kept:Array, dropped:number}}
   */
  function build(words, minConf = 40) {
    const lines = [];
    const byKey = new Map();
    let dropped = 0;
    for (const w of words) {
      if (!wordOk(w, minConf)) { dropped++; continue; }
      const key = `${w.block}.${w.par}.${w.line}`;
      let ln = byKey.get(key);
      if (!ln) {
        ln = { block: w.block, par: w.par, words: [], x0: Infinity, y0: Infinity, x1: 0, y1: 0 };
        byKey.set(key, ln);
        lines.push(ln);
      }
      ln.words.push(w);
      ln.x0 = Math.min(ln.x0, w.x0); ln.y0 = Math.min(ln.y0, w.y0);
      ln.x1 = Math.max(ln.x1, w.x1); ln.y1 = Math.max(ln.y1, w.y1);
    }
    for (const ln of lines) {
      ln.words.sort((a, b) => a.x0 - b.x0);
      ln.text = ln.words.map((w) => w.text).join(' ');
      ln.conf = ln.words.reduce((s, w) => s + w.conf, 0) / ln.words.length;
    }
    const kept = lines.filter(lineOk);

    const paras = [];
    let cur = null;
    for (const ln of kept) {
      const k = `${ln.block}.${ln.par}`;
      if (!cur || cur.key !== k) { cur = { key: k, lines: [] }; paras.push(cur); }
      cur.lines.push(ln);
    }

    return {
      pretty: paras.map((p) => paragraphText(p.lines)).join('\n\n').trim(),
      lines: paras.map((p) => p.lines.map((l) => l.text).join('\n')).join('\n\n').trim(),
      kept,
      dropped,
    };
  }

  function cleanRaw(raw) {
    return (raw || '')
      .replace(/\r/g, '')
      .replace(/(\p{L})-\n(\p{L})/gu, '$1$2')
      .split('\n').map((l) => l.replace(/[ \t]+/g, ' ').trim()).join('\n')
      .replace(/\n{3,}/g, '\n\n')
      .trim();
  }

  return { parseTsv, build, cleanRaw };
})();

if (typeof module !== 'undefined') module.exports = OcrLayout;
