import 'dart:math' as math;

import 'package:flutter_tesseract_ocr/flutter_tesseract_ocr.dart';

class OcrLanguage {
  final String code; // код Tesseract, можно через "+"
  final String label;
  final String ttsLocale; // язык озвучки
  const OcrLanguage(this.code, this.label, this.ttsLocale);
}

const ocrLanguages = <OcrLanguage>[
  OcrLanguage('rus+eng', 'Русский + English', 'ru-RU'),
  OcrLanguage('rus', 'Русский', 'ru-RU'),
  OcrLanguage('eng', 'English', 'en-US'),
  OcrLanguage('uzb+uzb_cyrl', "O'zbekcha (lotin + кирилл)", 'uz-UZ'),
];

enum OcrMode {
  document('Документ', '3'),
  block('Один блок', '6'),
  column('Чек / столбец', '4'),
  sparse('Вывески', '11');

  final String label;
  final String psm;
  const OcrMode(this.label, this.psm);
}

enum OcrView {
  pretty('Аккуратно'),
  lines('Строки'),
  raw('Сырой');

  final String label;
  const OcrView(this.label);
}

class OcrWord {
  final int block, par, line;
  final double conf;
  final String text;
  final int x0, y0, x1, y1;
  const OcrWord(this.block, this.par, this.line, this.conf, this.text,
      this.x0, this.y0, this.x1, this.y1);
}

class OcrResult {
  final List<OcrWord> words;
  final String raw;
  const OcrResult(this.words, this.raw);

  double get meanConfidence => words.isEmpty
      ? 0
      : words.map((w) => w.conf).reduce((a, b) => a + b) / words.length;

  String render(OcrView view, double minConf) {
    if (view == OcrView.raw || words.isEmpty) return OcrLayout.cleanRaw(raw);
    final r = OcrLayout.build(words, minConf);
    final t = view == OcrView.pretty ? r.pretty : r.lines;
    return t.isEmpty ? OcrLayout.cleanRaw(raw) : t;
  }
}

class OcrService {
  /// Распознаёт текст полностью на устройстве, без интернета.
  /// Берём hOCR (слова + координаты + уверенность), чтобы потом
  /// восстановить абзацы и выкинуть мусор.
  static Future<OcrResult> recognize(
    String imagePath, {
    required String language,
    required OcrMode mode,
  }) async {
    final args = {
      'psm': mode.psm,
      'preserve_interword_spaces': '1',
      'user_defined_dpi': '300',
    };
    final hocr = await FlutterTesseractOcr.extractHocr(
      imagePath,
      language: language,
      args: args,
    );
    final words = OcrLayout.parseHocr(hocr);
    final raw = words.isEmpty
        ? await FlutterTesseractOcr.extractText(imagePath,
            language: language, args: args)
        : OcrLayout.hocrToPlain(hocr);
    return OcrResult(words, raw);
  }
}

class LayoutResult {
  final String pretty;
  final String lines;
  final int dropped;
  const LayoutResult(this.pretty, this.lines, this.dropped);
}

class _Line {
  final int block, par;
  final List<OcrWord> words = [];
  int x0 = 1 << 30, x1 = 0;
  String text = '';
  double conf = 0;
  _Line(this.block, this.par);
  int get width => x1 - x0;
}

/// Тот же алгоритм, что в browser/layout.js
class OcrLayout {
  static final _alnum = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _list = RegExp(r'^([-–—•*·▪●]|\d{1,3}[.)]|[a-zа-яё][.)])\s',
      unicode: true, caseSensitive: false);
  static final _end = RegExp(r'[.!?:;…»")]$', unicode: true);
  static final _upperStart = RegExp(r'^\p{Lu}', unicode: true);
  static final _lowerStart = RegExp(r'^\p{Ll}', unicode: true);
  static final _hyphenEnd = RegExp(r'\p{L}[-‐­]$', unicode: true);

  static final _tag = RegExp(
    r'''<(?:div|p|span)\s+class=['"](ocr_carea|ocr_par|ocr_line|ocr_header|ocr_textfloat|ocr_caption)['"][^>]*>|<span\s+class=['"]ocrx_word['"][^>]*?title=['"]([^'"]*)['"][^>]*>(.*?)</span>''',
    dotAll: true,
  );
  static final _bbox = RegExp(r'bbox (\d+) (\d+) (\d+) (\d+)');
  static final _wconf = RegExp(r'x_wconf (\d+)');

  static List<OcrWord> parseHocr(String hocr) {
    final words = <OcrWord>[];
    var block = 0, par = 0, line = 0;
    for (final m in _tag.allMatches(hocr)) {
      final cls = m.group(1);
      if (cls == 'ocr_carea') {
        block++;
      } else if (cls == 'ocr_par') {
        par++;
      } else if (cls != null) {
        line++;
      } else {
        final title = m.group(2) ?? '';
        final text = _decode((m.group(3) ?? '').replaceAll(RegExp(r'<[^>]+>'), '')).trim();
        if (text.isEmpty) continue;
        final b = _bbox.firstMatch(title);
        final c = _wconf.firstMatch(title);
        if (b == null) continue;
        words.add(OcrWord(
          block, par, line,
          double.tryParse(c?.group(1) ?? '') ?? 0,
          text,
          int.parse(b.group(1)!), int.parse(b.group(2)!),
          int.parse(b.group(3)!), int.parse(b.group(4)!),
        ));
      }
    }
    return words;
  }

  static String hocrToPlain(String hocr) {
    final words = parseHocr(hocr);
    final sb = StringBuffer();
    int? lastLine, lastPar;
    for (final w in words) {
      if (lastLine != null && w.line != lastLine) sb.write(w.par != lastPar ? '\n\n' : '\n');
      else if (lastLine != null) sb.write(' ');
      sb.write(w.text);
      lastLine = w.line;
      lastPar = w.par;
    }
    return sb.toString();
  }

  static String _decode(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');

  static bool _wordOk(OcrWord w, double minConf) {
    if (!_alnum.hasMatch(w.text)) return w.conf >= 60 && w.text.length <= 3;
    return w.conf >= minConf;
  }

  static bool _lineOk(_Line ln) {
    final t = ln.text.replaceAll(RegExp(r'\s'), '');
    if (t.isEmpty) return false;
    final alnum = _alnum.allMatches(t).length;
    if (alnum / t.length < 0.5) return false;
    if (t.length <= 2 && ln.conf < 70) return false;
    return ln.conf >= 35;
  }

  static String _paragraph(List<_Line> lines) {
    final maxW = lines.map((l) => l.width).reduce(math.max);
    var out = '';
    for (var i = 0; i < lines.length; i++) {
      final t = lines[i].text;
      if (i == 0) {
        out = t;
        continue;
      }
      final prev = lines[i - 1];
      final prevShort = prev.width < maxW * 0.65;
      if (_hyphenEnd.hasMatch(out) && _lowerStart.hasMatch(t)) {
        out = out.substring(0, out.length - 1) + t;
      } else if (_list.hasMatch(t) ||
          (prevShort && (_end.hasMatch(prev.text) || _upperStart.hasMatch(t)))) {
        out += '\n$t';
      } else {
        out += ' $t';
      }
    }
    return out.replaceAllMapped(RegExp(r'\s+([,.!?:;])'), (m) => m[1]!);
  }

  static LayoutResult build(List<OcrWord> words, double minConf) {
    final lines = <_Line>[];
    final byKey = <String, _Line>{};
    var dropped = 0;
    for (final w in words) {
      if (!_wordOk(w, minConf)) {
        dropped++;
        continue;
      }
      final key = '${w.block}.${w.par}.${w.line}';
      final ln = byKey.putIfAbsent(key, () {
        final l = _Line(w.block, w.par);
        lines.add(l);
        return l;
      });
      ln.words.add(w);
      ln.x0 = math.min(ln.x0, w.x0);
      ln.x1 = math.max(ln.x1, w.x1);
    }
    for (final ln in lines) {
      ln.words.sort((a, b) => a.x0.compareTo(b.x0));
      ln.text = ln.words.map((w) => w.text).join(' ');
      ln.conf = ln.words.map((w) => w.conf).reduce((a, b) => a + b) / ln.words.length;
    }
    final kept = lines.where(_lineOk).toList();

    final paras = <List<_Line>>[];
    String? curKey;
    for (final ln in kept) {
      final k = '${ln.block}.${ln.par}';
      if (k != curKey) {
        paras.add([]);
        curKey = k;
      }
      paras.last.add(ln);
    }
    return LayoutResult(
      paras.map(_paragraph).join('\n\n').trim(),
      paras.map((p) => p.map((l) => l.text).join('\n')).join('\n\n').trim(),
      dropped,
    );
  }

  static String cleanRaw(String raw) {
    var t = raw.replaceAll('\r', '');
    t = t.replaceAllMapped(
      RegExp(r'(\p{L})-\n(\p{L})', unicode: true),
      (m) => '${m[1]}${m[2]}',
    );
    t = t
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .join('\n');
    return t.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }
}
