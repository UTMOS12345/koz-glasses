import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'secrets.dart';

/// Облачный ИИ через OpenAI-совместимый API (OpenRouter / NVIDIA build).
/// Ключ хранится только на телефоне (SharedPreferences).
class CloudProvider {
  final String id;
  final String label;
  final String baseUrl;
  final String defaultModel; // умеет и текст, и фото
  final List<String> fallbacks; // только OpenRouter
  final List<String> models; // перебор моделей (Groq: лимиты на каждую модель отдельно)
  final int maxChars; // обрезка длинного текста под бесплатный лимит в минуту
  final bool vision;
  final String? visionModel; // отдельная модель для фото (Groq)
  final bool noThinking; // Z.ai: отключить режим размышлений
  final int maxTokens;
  final String keyHint;
  final String keyUrl;
  const CloudProvider({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.defaultModel,
    this.fallbacks = const [],
    this.models = const [],
    this.maxChars = 0,
    this.vision = true,
    this.visionModel,
    this.noThinking = false,
    this.maxTokens = 4096,
    required this.keyHint,
    required this.keyUrl,
  });
}

const cloudProviders = <CloudProvider>[
  CloudProvider(
    id: 'auto',
    label: '⚡ Авто: текст → Groq, фото → Gemini',
    baseUrl: '',
    defaultModel: '',
    keyHint: '',
    keyUrl: 'ключи берутся из lib/ai/secrets.dart или из полей ниже',
  ),
  CloudProvider(
    id: 'gemini',
    label: 'Google Gemini (текст + фото)',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-flash-lite-latest',
    keyHint: 'ключ из secrets.dart ✓',
    keyUrl: 'встроен в приложение (secrets.dart)',
  ),
  CloudProvider(
    id: 'groq',
    label: 'Groq (текст, 3 модели по очереди, без карты)',
    baseUrl: 'https://api.groq.com/openai/v1',
    defaultModel: 'openai/gpt-oss-120b',
    models: ['openai/gpt-oss-120b', 'qwen/qwen3.8-27b', 'openai/gpt-oss-20b'],
    vision: false,
    maxTokens: 2048,
    maxChars: 6000,
    keyHint: 'gsk_…',
    keyUrl: 'console.groq.com/keys (вход по почте/GitHub)',
  ),
];

/// «Авто»: текст сначала в Groq (3 модели), фото — только Gemini
const autoTextOrder = ['groq', 'gemini'];
const autoVisionOrder = ['gemini'];

/// Ключи, встроенные в приложение (lib/ai/secrets.dart)
String builtInKey(String id) => switch (id) {
      'gemini' => geminiKey,
      'groq' => groqKey,
      _ => '',
    };

CloudProvider providerById(String id) =>
    cloudProviders.firstWhere((p) => p.id == id, orElse: () => cloudProviders.first);

class CloudSettings {
  String providerId;
  String apiKey;
  String model;
  CloudSettings(this.providerId, this.apiKey, this.model);

  CloudProvider get provider => providerById(providerId);
  String get effectiveModel => model.trim().isEmpty ? provider.defaultModel : model.trim();
  bool get isAuto => providerId == 'auto';
  bool get hasKey => isAuto || apiKey.trim().isNotEmpty || builtInKey(providerId).isNotEmpty;

  static Future<CloudSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return CloudSettings(
      p.getString('cloud.provider') ?? cloudProviders.first.id,
      await keyFor(p.getString('cloud.provider') ?? cloudProviders.first.id),
      p.getString('cloud.model.${p.getString('cloud.provider') ?? cloudProviders.first.id}') ?? '',
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('cloud.provider', providerId);
    await p.setString('cloud.key.$providerId', apiKey.trim());
    await p.setString('cloud.model.$providerId', model.trim());
  }

  static Future<String> keyFor(String providerId) async {
    final p = await SharedPreferences.getInstance();
    final saved = (p.getString('cloud.key.$providerId') ?? '').trim();
    return saved.isNotEmpty ? saved : builtInKey(providerId);
  }

  static Future<String> modelFor(String providerId) async {
    final p = await SharedPreferences.getInstance();
    return p.getString('cloud.model.$providerId') ?? '';
  }
}

class CloudAi {
  static const _system =
      'Ты помощник для обработки текста после OCR. Отвечай по-русски, если не попросили иначе. '
      'Не рассуждай вслух, сразу выдавай результат.';

  /// Какой провайдер реально ответил (для статуса)
  static String lastUsed = '';

  /// Потоковый ответ. [imageBase64Jpeg] — для «ИИ читает фото».
  /// В режиме «Авто» перебирает провайдеры с ключами, пока кто-то не ответит.
  static Stream<String> generate(
    CloudSettings s,
    String prompt, {
    String? imageBase64Jpeg,
  }) async* {
    final vision = imageBase64Jpeg != null;
    final List<CloudProvider> order;
    if (s.isAuto) {
      order = [];
      for (final id in vision ? autoVisionOrder : autoTextOrder) {
        if ((await CloudSettings.keyFor(id)).trim().isNotEmpty) order.add(providerById(id));
      }
      if (order.isEmpty) {
        throw Exception(vision
            ? 'Для фото нужен ключ Gemini'
            : 'Авто: сначала введите ключ хотя бы одного провайдера');
      }
    } else {
      if (vision && !s.provider.vision) {
        throw Exception('${s.provider.label} не читает фото — выберите Gemini или «Авто»');
      }
      order = [s.provider];
    }

    final errors = <String>[];
    for (final p in order) {
      final key = s.isAuto || s.apiKey.trim().isEmpty ? await CloudSettings.keyFor(p.id) : s.apiKey;
      final savedModel = s.isAuto ? await CloudSettings.modelFor(p.id) : s.model;
      final models = savedModel.trim().isNotEmpty
          ? [savedModel.trim()]
          : (vision && p.visionModel != null
              ? [p.visionModel!]
              : (p.models.isNotEmpty ? p.models : [p.defaultModel]));
      var text = prompt;
      if (p.maxChars > 0 && text.length > p.maxChars + 600) {
        text = '${text.substring(0, p.maxChars + 600)}\n"""';
      }
      http.StreamedResponse? res;
      http.Client? client;
      var model = models.first;
      for (final m in models) {
        model = m;
        // 429/5xx часто = лимит «в минуту» или перегрузка: ждём и повторяем
        for (var attempt = 0; attempt < 3; attempt++) {
          final c = http.Client();
          try {
            final r = await _send(c, p, key, m, savedModel.trim().isEmpty, text, imageBase64Jpeg);
            if (r.statusCode == 200) {
              res = r;
              client = c;
              break;
            }
            final err = await r.stream.bytesToString();
            c.close();
            final daily = RegExp(r'per day|daily|TPD|RPD', caseSensitive: false).hasMatch(err);
            if ([429, 500, 502, 503].contains(r.statusCode) && attempt < 2 && !daily) {
              await Future.delayed(Duration(seconds: (attempt + 1) * 4));
              continue;
            }
            errors.add('${p.id} $m: ${_explainError(r.statusCode, err)}');
            break;
          } catch (e) {
            c.close();
            errors.add('${p.id} $m: $e');
            break;
          }
        }
        if (res != null) break; // иначе — следующая модель
      }
      if (res == null) continue; // следующий провайдер
      lastUsed = '${p.id} · $model';
      try {
        yield* _readSse(res);
      } finally {
        client?.close();
      }
      return;
    }
    throw Exception(errors.join('\n'));
  }

  static Future<http.StreamedResponse> _send(http.Client client, CloudProvider p, String key,
      String model, bool useFallbacks, String prompt, String? imageBase64Jpeg) {
    final content = imageBase64Jpeg == null
        ? prompt
        : [
            {'type': 'text', 'text': prompt},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64Jpeg'},
            },
          ];
    final body = <String, dynamic>{
      'model': model,
      'messages': [
        {'role': 'system', 'content': _system},
        {'role': 'user', 'content': content},
      ],
      'temperature': 0.1,
      'max_tokens': p.maxTokens,
      'stream': true,
    };
    if (p.id == 'openrouter') {
      if (useFallbacks && p.fallbacks.isNotEmpty) body['models'] = [p.defaultModel, ...p.fallbacks];
      body['reasoning'] = {'exclude': true};
    }
    if (model.contains('gpt-oss')) body['reasoning_effort'] = 'low';
    if (p.noThinking) body['thinking'] = {'type': 'disabled'};

    final req = http.Request('POST', Uri.parse('${p.baseUrl}/chat/completions'))
      ..headers.addAll({
        'Authorization': 'Bearer ${key.trim()}',
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
        if (p.id == 'openrouter') 'X-Title': 'Glasses OCR',
      })
      ..body = jsonEncode(body);
    return client.send(req).timeout(const Duration(seconds: 60));
  }

  static Stream<String> _readSse(http.StreamedResponse res) async* {
    var inThink = false;
    await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data == '[DONE]') break;
      if (data.isEmpty) continue;
      final json = jsonDecode(data) as Map<String, dynamic>;
      if (json['error'] != null) throw Exception(json['error'].toString());
      final choices = json['choices'] as List?;
      if (choices == null || choices.isEmpty) continue;
      var token = (choices.first['delta']?['content'] as String?) ?? '';
      // некоторые модели пишут рассуждения в <think>…</think> — прячем
      if (token.contains('<think>')) inThink = true;
      if (inThink) {
        final end = token.indexOf('</think>');
        if (end < 0) continue;
        inThink = false;
        token = token.substring(end + 8);
      }
      if (token.isNotEmpty) yield token;
    }
  }

  static String _short(String body) {
    try {
      final j = jsonDecode(body);
      final e = j is Map ? (j['error'] ?? j) : j;
      final m = e is Map ? (e['message'] ?? e['msg'] ?? e.toString()) : e.toString();
      final t = m.toString();
      return t.length > 200 ? t.substring(0, 200) : t;
    } catch (_) {
      return body.length > 200 ? body.substring(0, 200) : body;
    }
  }

  static String _explainError(int code, String body) {
    if (code == 401 || code == 403) return 'Неверный API-ключ ($code)';
    if (code == 402) return 'нужна подписка/бесплатный план не активирован (402)';
    if (code == 429) return 'лимит (429): ${_short(body)}';
    if (code == 413) return 'слишком длинный текст для бесплатного лимита (413)';
    if (code == 404) return 'Модель не найдена — проверьте ID модели (404)';
    final short = body.length > 300 ? body.substring(0, 300) : body;
    return 'Ошибка $code: $short';
  }
}
