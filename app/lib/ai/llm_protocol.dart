import '../l10n/app_loc.dart';
/// 大模型接口协议。
///
/// 只支持两族：
/// - [LlmProtocol.openai]：`POST {base}/chat/completions`，`Authorization: Bearer`。
///   OpenAI / Gemini（官方兼容端点）/ Grok 以及用户自定义的兼容服务都走这条。
/// - [LlmProtocol.anthropic]：`POST {base}/messages`，`x-api-key` + `anthropic-version`。
///   Claude 的 body 结构与 OpenAI 不同（system 在顶层、必须给 max_tokens、
///   content 是分块数组），所以不能靠改 URL 蒙混过去，必须单独一条分支。
enum LlmProtocol {
  openai,
  anthropic;

  static LlmProtocol fromString(String? s) => switch (s?.trim().toLowerCase()) {
        'anthropic' || 'claude' => anthropic,
        _ => openai,
      };

  String get label => switch (this) {
        LlmProtocol.openai => appLoc.s_2ad3b6ba,
        LlmProtocol.anthropic => 'Anthropic Claude',
      };

  /// 该协议下的对话端点相对路径
  String get chatPath => switch (this) {
        LlmProtocol.openai => 'chat/completions',
        LlmProtocol.anthropic => 'messages',
      };

  String get hint => switch (this) {
        LlmProtocol.openai => appLoc.s_e2213e87,
        LlmProtocol.anthropic => appLoc.s_17a4ba0f,
      };
}

/// 服务商预设：只填 Base URL 与一个「起点模型」。
///
/// 刻意不写死「唯一正确模型」——各家的模型名变化很快，写死必然过期。
/// 正确的用法是：选预设 → 填 Key → 点「拉取模型」拿到该 Key 真实可用的列表。
class LlmPreset {
  final String name;
  final LlmProtocol protocol;
  final String baseUrl;
  final String model;
  final String keyHint;

  const LlmPreset({
    required this.name,
    required this.protocol,
    required this.baseUrl,
    required this.model,
    this.keyHint = 'sk-xxxxxxxx',
  });
}

/// 预设清单：只放国际主流四家，顺序即界面展示顺序。
///
/// 其他服务商（DeepSeek / 通义 / Ollama 等）不再预置——Base URL 输入框
/// 本来就可编辑，用户填任意 OpenAI 兼容地址即可，预设只是省得手打。
/// 默认不预选任何一家：Base URL 与模型初始为空，选了预设才填。
List<LlmPreset> get llmPresets => [
  LlmPreset(
    name: 'OpenAI GPT',
    protocol: LlmProtocol.openai,
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-5-mini',
  ),
  LlmPreset(
    name: 'Anthropic Claude',
    protocol: LlmProtocol.anthropic,
    baseUrl: 'https://api.anthropic.com',
    model: 'claude-sonnet-5',
    keyHint: 'sk-ant-xxxxxxxx',
  ),
  LlmPreset(
    name: 'Google Gemini',
    protocol: LlmProtocol.openai,
    // 官方 OpenAI 兼容端点（beta）；normalizeBaseUrl 会剥掉尾部斜杠，
    // 这里直接写无斜杠形式，与其他预设保持一致。
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    model: 'gemini-3.8-flash',
    keyHint: 'AIza-xxxxxxxx',
  ),
  LlmPreset(
    name: 'xAI Grok',
    protocol: LlmProtocol.openai,
    baseUrl: 'https://api.x.ai/v1',
    model: 'grok-4.7',
    keyHint: 'xai-xxxxxxxx',
  ),
];

/// 按名字取预设（找不到返回 null）
LlmPreset? presetOf(String name) {
  for (final p in llmPresets) {
    if (p.name == name) return p;
  }
  return null;
}

/// 把用户填的 Base URL 规范化成「可拼接端点」的前缀。
///
/// 用户经常直接把完整的对话地址粘进来（`.../v1/chat/completions`），
/// 也有人只填域名。这里统一剥掉尾部斜杠和已知的端点后缀，
/// 避免拼出 `/v1/chat/completions/chat/completions` 这种地址。
String normalizeBaseUrl(String raw, LlmProtocol protocol) {
  var s = raw.trim();
  if (s.isEmpty) return s;
  s = s.replaceAll(RegExp(r'/+$'), '');
  for (final suffix in [
    '/chat/completions',
    '/completions',
    '/messages',
    '/responses',
  ]) {
    if (s.toLowerCase().endsWith(suffix)) {
      s = s.substring(0, s.length - suffix.length);
      s = s.replaceAll(RegExp(r'/+$'), '');
    }
  }
  return s;
}
