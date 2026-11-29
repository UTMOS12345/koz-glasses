import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

import 'local_models.dart';

export 'local_models.dart';

/// Локальная LLM на телефоне (LiteRT-LM). Модель скачивается один раз,
/// потом всё работает без интернета.
class AiEngine {
  static final AiEngine instance = AiEngine._();
  AiEngine._();

  bool _initialized = false;
  dynamic _model;
  String _loadedId = '';
  LocalModel selected = localModels.first;

  bool get compiledIn => true;
  bool get ready => _model != null && _loadedId == selected.id;
  String get modelName => selected.label;
  String get modelSize => selected.size;

  /// Сменить модель (следующий запрос скачает/загрузит её)
  Future<void> select(String id) async {
    selected = localModelById(id);
    if (_model != null && _loadedId != selected.id) {
      try {
        await _model.close();
      } catch (_) {}
      _model = null;
    }
  }

  /// Скачивает модель (если её ещё нет) и загружает в память.
  /// Повторная установка из того же источника ничего не качает.
  Future<void> prepare({void Function(double percent)? onProgress}) async {
    if (ready) return;
    if (!_initialized) {
      await FlutterEdgeAi.initialize(inferenceEngines: const [LiteRtLmEngine()]);
      _initialized = true;
    }
    await FlutterEdgeAi.installModel(
      modelType: selected.qwen3 ? ModelType.qwen3 : ModelType.qwen,
      fileType: ModelFileType.litertlm,
    )
        .fromNetwork(selected.url)
        .withProgress((p) => onProgress?.call((p as num).toDouble()))
        .install();
    _model = await FlutterEdgeAi.getActiveModel(maxTokens: 4096);
    _loadedId = selected.id;
  }

  /// Потоковая генерация ответа (по токенам)
  Stream<String> generate(String prompt) async* {
    if (!ready) await prepare();
    dynamic chat;
    try {
      chat = await _model.openChat(); // 2.6+
    } on NoSuchMethodError {
      chat = await _model.createChat(); // старые версии
    }
    final text = selected.qwen3 ? '$prompt /no_think' : prompt;
    await chat.addQueryChunk(Message.text(text: text, isUser: true));
    var inThink = false;
    await for (final r in (chat.generateChatResponseAsync() as Stream)) {
      if (r is! TextResponse) continue;
      var token = r.token;
      // Qwen3 может всё равно выдать пустой/короткий блок <think>…</think>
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
}
