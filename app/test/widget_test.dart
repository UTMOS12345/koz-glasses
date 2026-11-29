import 'package:flutter_test/flutter_test.dart';
import 'package:glasses_ocr/ocr_service.dart';

void main() {
  test('cleanRaw склеивает переносы и убирает лишние пробелы', () {
    const raw = 'Распоз-\nнавание   текста\n\n\n\nработает  ';
    expect(OcrLayout.cleanRaw(raw), 'Распознавание текста\n\nработает');
  });

  test('build собирает абзац и выкидывает мусор', () {
    const words = [
      OcrWord(1, 1, 1, 95, 'ИНСТРУКЦИЯ', 0, 0, 200, 20),
      OcrWord(2, 2, 2, 90, 'Перед', 0, 40, 80, 60),
      OcrWord(2, 2, 2, 90, 'началом', 100, 40, 940, 60),
      OcrWord(2, 2, 3, 85, 'распоз-', 0, 70, 940, 90),
      OcrWord(2, 2, 4, 90, 'навание.', 0, 100, 200, 120),
      OcrWord(3, 3, 5, 15, '|~', 0, 140, 40, 160),
    ];
    final r = OcrLayout.build(words, 40);
    expect(r.pretty, 'ИНСТРУКЦИЯ\n\nПеред началом распознавание.');
    expect(r.dropped, 1);
  });
}
