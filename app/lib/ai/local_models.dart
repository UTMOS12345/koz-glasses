/// Модели для ИИ прямо на телефоне (LiteRT-LM, без интернета после загрузки)
class LocalModel {
  final String id;
  final String label;
  final String size;
  final String url;
  final bool qwen3; // Qwen3 любит "думать" — отключаем через /no_think
  const LocalModel(this.id, this.label, this.size, this.url, {this.qwen3 = false});
}

const localModels = <LocalModel>[
  LocalModel(
    'qwen3-0.6b',
    'Qwen3 0.6B — самая лёгкая',
    '≈350 МБ',
    'https://huggingface.co/litert-community/Qwen3-0.6B/resolve/main/'
        'Qwen3-0.6B_dynamic_wi4b32_afp32.litertlm',
    qwen3: true,
  ),
  LocalModel(
    'qwen2.5-1.5b',
    'Qwen2.5 1.5B — умнее, тяжелее',
    '≈1.6 ГБ',
    'https://huggingface.co/litert-community/Qwen2.5-1.5B-Instruct/resolve/main/'
        'Qwen2.5-1.5B-Instruct_multi-prefill-seq_q8_ekv4096.litertlm',
  ),
];

LocalModel localModelById(String id) =>
    localModels.firstWhere((m) => m.id == id, orElse: () => localModels.first);
