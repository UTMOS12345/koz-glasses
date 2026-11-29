import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai/ai_engine.dart';
import 'ai/ai_prompts.dart';
import 'ai/cloud_ai.dart';
import 'image_prep.dart';
import 'ocr_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Glasses OCR',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF2563EB),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF2563EB),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const OcrPage(),
    );
  }
}

class OcrPage extends StatefulWidget {
  const OcrPage({super.key});

  @override
  State<OcrPage> createState() => _OcrPageState();
}

class _OcrPageState extends State<OcrPage> {
  final _picker = ImagePicker();
  final _tts = FlutterTts();

  File? _image;
  String _text = '';
  String _status = 'Сфотографируйте текст — всё распознаётся прямо на телефоне, без интернета.';
  bool _busy = false;
  bool _speaking = false;

  OcrLanguage _lang = ocrLanguages.first;
  OcrMode _mode = OcrMode.document;
  PrepMode _prep = PrepMode.gray;
  OcrView _view = OcrView.pretty;
  double _minConf = 40;
  bool _autoSpeak = false;
  OcrResult? _result;
  String _timing = '';

  // ИИ
  String _aiText = '';
  String _aiStatus = '';
  bool _aiBusy = false;
  String _aiTitle = '';
  int _polishSeq = 0;
  String? _pendingRaw; // сырой текст Tesseract, который не показываем до ответа ИИ
  final Map<String, String> _polishCache = {}; // одинаковый текст второй раз не отправляем

  /// Фильтр «стоит ли звать ИИ»: шум и очень короткий текст не тратят токены.
  /// Возвращает причину пропуска или null, если текст нормальный.
  String? _noiseCheck(String text) {
    final compact = text.replaceAll(RegExp(r'\s+'), '');
    final letters = RegExp(r'\p{L}', unicode: true).allMatches(text).length;
    final vowel = RegExp(r'[аеёиоуыэюяaeiouyў]', unicode: true, caseSensitive: false);
    final realWords = RegExp(r'\p{L}{3,}', unicode: true)
        .allMatches(text)
        .where((m) => vowel.hasMatch(m[0]!))
        .length;
    final conf = _result?.meanConfidence ?? 100;
    if (letters < 25) return 'мало букв: $letters';
    if (realWords < 4) return 'почти нет слов: $realWords';
    if (compact.isNotEmpty && letters / compact.length < 0.55) return 'много мусорных символов';
    if (conf < 40) return 'низкая уверенность OCR: ${conf.round()}%';
    return null;
  }
  bool _useCloud = true; // облако (Nemotron) или модель на телефоне
  CloudSettings _cloud = CloudSettings(cloudProviders.first.id, '', '');

  @override
  void initState() {
    super.initState();
    CloudSettings.load().then((c) {
      if (mounted) setState(() => _cloud = c);
    });
    SharedPreferences.getInstance().then((p) async {
      await AiEngine.instance.select(p.getString('local.model') ?? localModels.first.id);
      if (p.getBool('ai.cloud') != null) _useCloud = p.getBool('ai.cloud')!;
      if (mounted) setState(() {});
    });
    _tts.setSpeechRate(0.5);
    _tts.setCompletionHandler(() {
      if (mounted) setState(() => _speaking = false);
    });
    _tts.setCancelHandler(() {
      if (mounted) setState(() => _speaking = false);
    });
    _tts.setErrorHandler((_) {
      if (mounted) setState(() => _speaking = false);
    });
  }

  @override
  void dispose() {
    _tts.stop();
    super.dispose();
  }

  Future<void> _pick(ImageSource source) async {
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 2600,
        maxHeight: 2600,
        imageQuality: 95,
      );
      if (picked == null) return;
      setState(() => _image = File(picked.path));
      await _recognize();
    } catch (e) {
      _showError('Не удалось получить фото: $e');
    }
  }

  Future<void> _recognize() async {
    final image = _image;
    if (image == null || _busy) return;
    await _tts.stop();

    setState(() {
      _busy = true;
      _speaking = false;
      _status = 'Распознаю…';
    });

    final sw = Stopwatch()..start();
    try {
      final tmp = await getTemporaryDirectory();
      final out = '${tmp.path}/ocr_${DateTime.now().millisecondsSinceEpoch}.png';
      final path = await prepareForOcr(image.path, out, _prep);

      final result = await OcrService.recognize(
        path,
        language: _lang.code,
        mode: _mode,
      );
      sw.stop();
      _result = result;
      _timing = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
      _rerender();
      // текст Tesseract сразу прогоняем через Groq
      await _polishWithGroq();

      if (_autoSpeak && _text.isNotEmpty) await _speak();
    } catch (e) {
      _showError('Ошибка распознавания: $e');
      setState(() => _status = 'Ошибка. Попробуйте ещё раз.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Пересобирает текст из уже распознанных слов (без повторного OCR)
  void _rerender() {
    final r = _result;
    if (r == null) return;
    final text = r.render(_view, _minConf);
    setState(() {
      _text = text;
      _status = text.isEmpty
          ? 'Текст не найден. Попробуйте «Жёсткое ч/б», режим «Вывески» или фото ближе и ровнее.'
          : 'Готово за $_timing с · '
              '${text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length} слов · '
              'уверенность ${r.meanConfidence.round()}%';
    });
  }

  Future<void> _speak([String? override]) async {
    final textToSay = override ?? _text;
    if (textToSay.isEmpty) return;
    if (_speaking) {
      await _tts.stop();
      setState(() => _speaking = false);
      return;
    }
    try {
      final ok = await _tts.isLanguageAvailable(_lang.ttsLocale);
      await _tts.setLanguage(ok == true ? _lang.ttsLocale : 'ru-RU');
    } catch (_) {
      // если язык недоступен — говорим голосом по умолчанию
    }
    setState(() => _speaking = true);
    await _tts.speak(textToSay);
  }

  /// Groq автоматически чистит и оформляет текст после Tesseract
  Future<void> _polishWithGroq() async {
    // сырой текст Tesseract на экран не выводим: либо ответ ИИ, либо ничего
    final raw = (_pendingRaw ?? _text).trim();
    _pendingRaw = null;
    final seq = ++_polishSeq;
    final base = _status;
    setState(() => _text = '');
    if (raw.isEmpty) return;
    final skip = _noiseCheck(raw);
    if (skip != null) {
      setState(() => _status = 'Текст не найден — $skip');
      return;
    }
    final cached = _polishCache[raw];
    if (cached != null) {
      setState(() {
        _text = cached;
        _status = '$base · ✓ Groq (из кэша, без токенов)';
      });
      return;
    }
    setState(() => _status = '$base · Groq исправляет текст…');
    try {
      final s = CloudSettings('groq', await CloudSettings.keyFor('groq'), '');
      final buf = StringBuffer();
      await for (final t in CloudAi.generate(s, AiAction.fix.buildPrompt(raw))) {
        buf.write(t);
      }
      if (!mounted || seq != _polishSeq) return;
      final answer = buf.toString().trim();
      if (answer.isEmpty) throw Exception('пустой ответ');
      _polishCache[raw] = answer;
      setState(() {
        _text = answer;
        _status = '$base · ✓ Groq';
      });
    } catch (e) {
      if (!mounted || seq != _polishSeq) return;
      // ИИ недоступен — показываем текст Tesseract, чтобы не потерять результат
      setState(() {
        _text = raw;
        _status = '$base · Groq недоступен, текст без ИИ';
      });
    }
  }

  /// Gemini описывает фото
  Future<void> _describePhoto() async {
    if (_image == null || _aiBusy) return;
    await _tts.stop();
    setState(() {
      _aiBusy = true;
      _aiTitle = '✨ Что на фото';
      _aiText = '';
      _aiStatus = 'Сжимаю фото…';
    });
    try {
      final b64 = await toJpegBase64(_image!.path);
      if (mounted) setState(() => _aiStatus = 'Gemini смотрит на фото…');
      final s = CloudSettings('gemini', await CloudSettings.keyFor('gemini'), '');
      final sw = Stopwatch()..start();
      await for (final t in CloudAi.generate(s, describePrompt, imageBase64Jpeg: b64)) {
        if (!mounted) return;
        setState(() => _aiText += t);
      }
      setState(() {
        _aiText = _aiText.trim();
        _aiStatus = '✓ Gemini · ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} с';
      });
      if (_autoSpeak && _aiText.isNotEmpty) await _speak(_aiText);
    } catch (e) {
      if (mounted) {
        setState(() => _aiStatus = 'Ошибка Gemini: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  // ignore: unused_element
  Future<void> _runAi(AiAction? action, {bool vision = false}) async {
    if (_aiBusy) return;
    if (vision && _image == null) return;
    if (!vision && _text.isEmpty) return;
    final title = vision ? '📷 ИИ читает фото' : '${action!.emoji} ${action.label}';

    if (vision && !_useCloud) {
      _showError('Чтение фото работает только с облачным ИИ (Настройки → ИИ).');
      return;
    }
    if (_useCloud && !_cloud.hasKey) {
      _showError('Вставьте API-ключ: Настройки → ИИ');
      _openSettings();
      return;
    }

    final local = AiEngine.instance;
    if (!_useCloud) {
      if (!local.compiledIn) {
        _showError('Локальный ИИ отключён в этой сборке — включите «Облако» в настройках.');
        return;
      }
      if (!local.ready) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Загрузить ИИ-модель?'),
            content: Text(
                'Модель ${local.modelName} (${local.modelSize}) скачивается один раз — лучше по Wi-Fi. '
                'После этого ИИ работает полностью офлайн, прямо на телефоне.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Скачать')),
            ],
          ),
        );
        if (ok != true) return;
      }
    }

    await _tts.stop();
    setState(() {
      _aiBusy = true;
      _aiTitle = title;
      _aiText = '';
      _aiStatus = _useCloud ? 'Отправляю в ${_cloud.provider.label}…' : 'Готовлю модель…';
    });
    try {
      final sw = Stopwatch()..start();
      Stream<String> stream;
      if (_useCloud) {
        String? b64;
        if (vision) {
          setState(() => _aiStatus = 'Сжимаю фото…');
          b64 = await toJpegBase64(_image!.path);
        }
        final prompt = vision ? visionPrompt : action!.buildPrompt(_text);
        if (mounted) setState(() => _aiStatus = 'ИИ думает…');
        stream = CloudAi.generate(_cloud, prompt, imageBase64Jpeg: b64);
      } else {
        await local.prepare(onProgress: (p) {
          if (mounted) setState(() => _aiStatus = 'Скачиваю модель… ${p.round()}%');
        });
        if (mounted) setState(() => _aiStatus = 'ИИ думает…');
        stream = local.generate(action!.buildPrompt(_text));
      }
      await for (final token in stream) {
        if (!mounted) return;
        setState(() => _aiText += token);
      }
      final where = _useCloud ? CloudAi.lastUsed : '${local.modelName} · офлайн';
      setState(() {
        _aiText = _aiText.trim();
        _aiStatus = '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} с · $where';
      });
      if (_autoSpeak && _aiText.isNotEmpty) await _speak(_aiText);
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() => _aiStatus = 'Ошибка ИИ: $msg');
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  // ignore: unused_element
  void _openAiSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                dense: true,
                title: Text(_useCloud ? 'ИИ: ${_cloud.provider.label}' : 'ИИ: на телефоне (офлайн)',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              ListTile(
                enabled: _useCloud && _image != null,
                leading: const Text('📷', style: TextStyle(fontSize: 22)),
                title: const Text('ИИ читает фото'),
                subtitle: const Text('Самое точное распознавание (Gemini)'),
                onTap: () {
                  Navigator.pop(ctx);
                  _runAi(null, vision: true);
                },
              ),
              for (final a in AiAction.values)
                ListTile(
                  enabled: _text.isNotEmpty,
                  leading: Text(a.emoji, style: const TextStyle(fontSize: 22)),
                  title: Text(a.label),
                  onTap: () {
                    Navigator.pop(ctx);
                    _runAi(a);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copy([String? override]) async {
    final textToCopy = override ?? _text;
    if (textToCopy.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: textToCopy));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Текст скопирован')),
    );
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Glasses OCR'),
        actions: [
          IconButton(
            tooltip: 'Настройки',
            icon: const Icon(Icons.tune),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
          children: [
            _SettingsSummary(
              lang: _lang,
              mode: _mode,
              prep: _prep,
              onTap: _openSettings,
            ),
            const SizedBox(height: 12),
            if (_image != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  color: cs.surfaceContainerHighest,
                  height: 220,
                  child: Image.file(_image!, fit: BoxFit.contain),
                ),
              ),
            if (_image != null) const SizedBox(height: 12),
            Row(
              children: [
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    ),
                  ),
                Expanded(
                  child: Text(_status,
                      style: TextStyle(color: cs.onSurfaceVariant)),
                ),
              ],
            ),
            if (_image != null && _text.isEmpty && !_busy) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _aiBusy ? null : _describePhoto,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('ИИ: что на фото'),
              ),
            ],
            if (_text.isNotEmpty) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(
                    _text,
                    style: const TextStyle(fontSize: 17, height: 1.4),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _aiBusy ? null : _describePhoto,
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('ИИ: что на фото'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _speak(),
                    icon: Icon(_speaking ? Icons.stop : Icons.volume_up),
                    label: Text(_speaking ? 'Стоп' : 'Озвучить'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _copy(),
                    icon: const Icon(Icons.copy),
                    label: const Text('Копировать'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _recognize,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Ещё раз'),
                  ),
                ],
              ),
            ],
            if (_aiStatus.isNotEmpty) ...[
              const SizedBox(height: 16),
              Card(
                color: cs.secondaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.auto_awesome, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _aiTitle.isEmpty ? 'ИИ' : _aiTitle,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (_aiBusy)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(_aiStatus, style: TextStyle(color: cs.onSecondaryContainer, fontSize: 13)),
                      if (_aiText.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        SelectableText(_aiText, style: const TextStyle(fontSize: 17, height: 1.4)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              onPressed: () => _speak(_aiText),
                              icon: const Icon(Icons.volume_up),
                              label: const Text('Озвучить'),
                            ),
                            TextButton.icon(
                              onPressed: () => _copy(_aiText),
                              icon: const Icon(Icons.copy),
                              label: const Text('Копировать'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 64,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _pick(ImageSource.camera),
                    icon: const Icon(Icons.photo_camera, size: 28),
                    label: const Text('Камера', style: TextStyle(fontSize: 18)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 64,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _pick(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library, size: 28),
                    label: const Text('Галерея', style: TextStyle(fontSize: 18)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void update(VoidCallback fn) {
            setState(fn);
            setSheet(() {});
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Язык текста',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                DropdownButtonFormField<OcrLanguage>(
                  value: _lang,
                  items: [
                    for (final l in ocrLanguages)
                      DropdownMenuItem(value: l, child: Text(l.label)),
                  ],
                  onChanged: (v) => update(() => _lang = v ?? _lang),
                ),
                const SizedBox(height: 16),
                const Text('Тип текста',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                DropdownButtonFormField<OcrMode>(
                  value: _mode,
                  items: [
                    for (final m in OcrMode.values)
                      DropdownMenuItem(value: m, child: Text(m.label)),
                  ],
                  onChanged: (v) => update(() => _mode = v ?? _mode),
                ),
                const SizedBox(height: 16),
                const Text('Обработка фото',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                DropdownButtonFormField<PrepMode>(
                  value: _prep,
                  items: [
                    for (final m in PrepMode.values)
                      DropdownMenuItem(value: m, child: Text(m.label)),
                  ],
                  onChanged: (v) => update(() => _prep = v ?? _prep),
                ),
                const SizedBox(height: 16),
                Text('Порог уверенности: ${_minConf.round()}%',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Slider(
                  value: _minConf,
                  min: 0,
                  max: 90,
                  divisions: 18,
                  label: '${_minConf.round()}%',
                  onChanged: (v) {
                    update(() => _minConf = v);
                    _rerender();
                    // сырой текст не показываем — ждём ИИ после отпускания ползунка
                    _pendingRaw = _text;
                    setState(() => _text = '');
                  },
                  onChangeEnd: (_) => _polishWithGroq(),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Сразу озвучивать результат'),
                  value: _autoSpeak,
                  onChanged: (v) => update(() => _autoSpeak = v),
                ),
                if (_image != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _recognize();
                      },
                      child: const Text('Применить к текущему фото'),
                    ),
                  ),
              ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SettingsSummary extends StatelessWidget {
  final OcrLanguage lang;
  final OcrMode mode;
  final PrepMode prep;
  final VoidCallback onTap;

  const _SettingsSummary({
    required this.lang,
    required this.mode,
    required this.prep,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ActionChip(
          avatar: const Icon(Icons.translate, size: 18),
          label: Text(lang.label),
          onPressed: onTap,
        ),
        ActionChip(
          avatar: const Icon(Icons.text_fields, size: 18),
          label: Text(mode.label),
          onPressed: onTap,
        ),
        ActionChip(
          avatar: const Icon(Icons.wifi_off, size: 18),
          label: Text('Офлайн · ${prep.label}'),
          onPressed: onTap,
        ),
      ],
    );
  }
}
