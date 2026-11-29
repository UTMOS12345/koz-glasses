import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

enum PrepMode {
  gray('Ч/б + контраст'),
  binary('Жёсткое ч/б (тени)'),
  none('Без обработки');

  final String label;
  const PrepMode(this.label);
}

/// Готовит фото для Tesseract в отдельном isolate (интерфейс не подвисает).
/// Возвращает путь к обработанному PNG (или исходный путь, если не удалось).
Future<String> prepareForOcr(String inputPath, String outputPath, PrepMode mode) {
  if (mode == PrepMode.none) return Future.value(inputPath);
  final binary = mode == PrepMode.binary;
  return Isolate.run(() {
    try {
      var image = img.decodeImage(File(inputPath).readAsBytesSync());
      if (image == null) return inputPath;
      image = img.bakeOrientation(image);

      // Tesseract лучше всего читает текст высотой ~30 px
      final longSide = image.width > image.height ? image.width : image.height;
      const maxSide = 2400, minSide = 1400;
      if (longSide > maxSide || longSide < minSide) {
        final target = longSide > maxSide ? maxSide : minSide;
        image = image.width >= image.height
            ? img.copyResize(image, width: target, interpolation: img.Interpolation.cubic)
            : img.copyResize(image, height: target, interpolation: img.Interpolation.cubic);
      }

      final w = image.width, h = image.height;
      final gray = Uint8List(w * h);
      var i = 0;
      for (final p in image) {
        gray[i++] = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(0, 255).toInt();
      }

      final out = binary ? _bradley(gray, w, h) : _stretch(gray);
      final result = img.Image(width: w, height: h);
      i = 0;
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final v = out[i++];
          result.setPixelRgb(x, y, v, v, v);
        }
      }
      File(outputPath).writeAsBytesSync(img.encodePng(result));
      return outputPath;
    } catch (_) {
      return inputPath;
    }
  });
}

/// Растяжка гистограммы 1%–99% + лёгкий контраст
Uint8List _stretch(Uint8List g) {
  final hist = List<int>.filled(256, 0);
  for (final v in g) {
    hist[v]++;
  }
  final n = g.length;
  var lo = 0, hi = 255, acc = 0;
  while (lo < 255 && (acc += hist[lo]) < n * 0.01) {
    lo++;
  }
  acc = 0;
  while (hi > 0 && (acc += hist[hi]) < n * 0.01) {
    hi--;
  }
  final range = (hi - lo) < 1 ? 1 : hi - lo;
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final v = (g[i] - lo) / range * 255;
    out[i] = ((v - 128) * 1.2 + 128).round().clamp(0, 255).toInt();
  }
  return out;
}

/// Адаптивная бинаризация Брэдли: убирает тени и неровный свет
Uint8List _bradley(Uint8List g, int w, int h, [double t = 0.15]) {
  var s = (w > h ? w : h) ~/ 16;
  if (s < 15) s = 15;
  final half = s ~/ 2;
  final stride = w + 1;
  final integ = Float64List(stride * (h + 1));
  for (var y = 0; y < h; y++) {
    var row = 0.0;
    for (var x = 0; x < w; x++) {
      row += g[y * w + x];
      integ[(y + 1) * stride + x + 1] = integ[y * stride + x + 1] + row;
    }
  }
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final y0 = y - half < 0 ? 0 : y - half;
    final y1 = y + half >= h ? h - 1 : y + half;
    for (var x = 0; x < w; x++) {
      final x0 = x - half < 0 ? 0 : x - half;
      final x1 = x + half >= w ? w - 1 : x + half;
      final count = (x1 - x0 + 1) * (y1 - y0 + 1);
      final sum = integ[(y1 + 1) * stride + x1 + 1] -
          integ[y0 * stride + x1 + 1] -
          integ[(y1 + 1) * stride + x0] +
          integ[y0 * stride + x0];
      out[y * w + x] = g[y * w + x] * count <= sum * (1 - t) ? 0 : 255;
    }
  }
  return out;
}

/// JPEG base64 для отправки фото vision-модели (длинная сторона ≤ [maxSide])
Future<String> toJpegBase64(String path, {int maxSide = 1600}) {
  return Isolate.run(() {
    var image = img.decodeImage(File(path).readAsBytesSync());
    if (image == null) throw StateError('Не удалось открыть фото');
    image = img.bakeOrientation(image);
    final long = image.width > image.height ? image.width : image.height;
    if (long > maxSide) {
      image = image.width >= image.height
          ? img.copyResize(image, width: maxSide)
          : img.copyResize(image, height: maxSide);
    }
    return base64Encode(img.encodeJpg(image, quality: 88));
  });
}
