/// The AI services Wren knows by name. All of them answer the OpenAI-style
/// chat calls the Rust core makes, so one client works for every one.
class AiProvider {
  const AiProvider({required this.id, required this.name, required this.baseUrl});

  /// Saved with the key, so it must never change.
  final String id;
  final String name;
  final String baseUrl;

  bool get isOther => id == otherAiProvider.id;
}

/// Any other service, by its web address. Always the last one in the list.
const otherAiProvider = AiProvider(id: 'other', name: 'Other (web address)', baseUrl: '');

const aiProviders = [
  AiProvider(id: 'openai', name: 'OpenAI', baseUrl: 'https://api.openai.com/v1'),
  AiProvider(id: 'anthropic', name: 'Anthropic (Claude)', baseUrl: 'https://api.anthropic.com/v1'),
  AiProvider(id: 'google', name: 'Google Gemini', baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai'),
  AiProvider(id: 'openrouter', name: 'OpenRouter', baseUrl: 'https://openrouter.ai/api/v1'),
  AiProvider(id: 'groq', name: 'Groq', baseUrl: 'https://api.groq.com/openai/v1'),
  AiProvider(id: 'mistral', name: 'Mistral', baseUrl: 'https://api.mistral.ai/v1'),
  AiProvider(id: 'deepseek', name: 'DeepSeek', baseUrl: 'https://api.deepseek.com/v1'),
  AiProvider(id: 'xai', name: 'xAI (Grok)', baseUrl: 'https://api.x.ai/v1'),
  AiProvider(id: 'together', name: 'Together AI', baseUrl: 'https://api.together.xyz/v1'),
  otherAiProvider,
];

/// "https://ai.example.com/v1/ " and "https://ai.example.com/v1" are the same.
String cleanBaseUrl(String url) => url.trim().replaceFirst(RegExp(r'/+$'), '');

/// True for an address that means "this computer". It cannot be shared: on a
/// teammate's computer it would be their own.
bool isThisComputer(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return host == 'localhost' || host == '::1' || host == '0.0.0.0' || RegExp(r'^127\.').hasMatch(host);
}

/// The known service at [url], or "Other". Keys saved by older versions have
/// only an address.
AiProvider providerForUrl(String url) {
  final clean = cleanBaseUrl(url);
  return aiProviders.where((p) => !p.isOther && p.baseUrl == clean).firstOrNull ?? otherAiProvider;
}

/// A short name for the service at [url]: "OpenAI", or its host.
String serviceNameFor(String url) {
  final known = providerForUrl(url);
  return known.isOther ? (Uri.tryParse(url)?.host ?? url) : known.name;
}

// Models that do something else than chat: pictures, sound, search numbers.
final _notChat = RegExp(
  r'(^|[-/_.:])(embed|embedding|embeddings|whisper|tts|transcribe|audio|realtime|dall-e|image|imagen|moderation|sora|veo|lyria|babbage|davinci|rerank|reranker|speech|ocr|aqa|orpheus|guard|safeguard)($|[-/_.:]|\d)|instruct-\d{4}$|gpt-3\.5-turbo-instruct',
  caseSensitive: false,
);

/// The chat models in the answer of a service's `/models`, newest first when
/// the service says how old they are.
///
/// Services list everything they have. What clearly is no chat model is left
/// out; when that would leave nothing, all of them are shown.
List<String> chatModelsFrom(Object? answer) {
  final list = switch (answer) {
    {'data': final List<dynamic> l} => l,
    {'models': final List<dynamic> l} => l,
    final List<dynamic> l => l,
    _ => const <dynamic>[],
  };
  final all = <({String id, num made, bool chat})>[];
  final seen = <String>{};
  for (final item in list) {
    final m = item is Map ? item : {'id': item};
    var id = (m['id'] ?? m['name'] ?? '').toString().trim();
    if (id.startsWith('models/')) id = id.substring(7); // Google
    if (id.isEmpty || !seen.add(id)) continue;
    final chat = !_notChat.hasMatch(id) &&
        !const {'embedding', 'image', 'audio', 'moderation', 'rerank', 'video', 'transcribe'}.contains(m['type']) &&
        switch (m['capabilities']) {
          {'completion_chat': false} => false, // Mistral
          _ => true,
        } &&
        switch (m['architecture']) {
          {'output_modalities': final List<dynamic> out} => out.contains('text'), // OpenRouter
          _ => true,
        };
    final made = switch (m['created'] ?? m['created_at']) {
      final num n => n,
      final String s => (DateTime.tryParse(s)?.millisecondsSinceEpoch ?? 0) / 1000,
      _ => 0,
    };
    all.add((id: id, made: made, chat: chat));
  }
  final chat = all.where((m) => m.chat).toList();
  final pick = chat.isEmpty ? all : chat;
  // Same age: keep the service's own order.
  final order = {for (final (i, m) in pick.indexed) m.id: i};
  pick.sort((a, b) => a.made != b.made ? b.made.compareTo(a.made) : order[a.id]!.compareTo(order[b.id]!));
  return [for (final m in pick) m.id];
}
