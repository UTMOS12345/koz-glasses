import 'local_models.dart';

export 'local_models.dart';

/// Заглушка: ИИ на телефоне выключен (см. scripts/disable_ai.bat)
class AiEngine {
  static final AiEngine instance = AiEngine._();
  AiEngine._();

  LocalModel selected = localModels.first;
  bool get compiledIn => false;
  bool get ready => false;
  String get modelName => 'выключено';
  String get modelSize => '';

  Future<void> select(String id) async => selected = localModelById(id);

  Future<void> prepare({void Function(double percent)? onProgress}) async {
    throw UnsupportedError('ИИ отключён в этой сборке');
  }

  Stream<String> generate(String prompt) => const Stream.empty();
}
