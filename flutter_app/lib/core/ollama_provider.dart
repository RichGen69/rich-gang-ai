import 'dart:convert';
import 'package:http/http.dart' as http;
import 'provider_response.dart';
import 'settings.dart';

/// Ollama, OpenAI-compatible endpoint. VERIFIED: GET /v1/models and
/// POST /v1/chat/completions exist (docs.ollama.com/api/openai-compatibility).
/// Default base http://127.0.0.1:11434/v1 is the PHONE itself on Android,
/// not the dev machine - set the laptop IP or run Ollama in Termux.
class OllamaProvider {
  /// The user-configured base URL, validated. The prompt is POSTed
  /// to whatever this names, so it must be a plain http(s) origin
  /// (+ optional path): no embedded credentials (they would leak
  /// into logs/errors), no query/fragment (path-injection into
  /// the appended /models and /chat/completions). Cleartext http
  /// stays allowed for loopback/LAN Ollama — that is the point of
  /// a local provider — and Android's network security config
  /// already restricts cleartext to loopback/emulator hosts.
  static String validatedBase(String raw) {
    var b = raw.trim();
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    final uri = Uri.tryParse(b);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw StateError('Ollama base URL is not a valid http(s) URL: $raw');
    }
    return b;
  }

  String get base => validatedBase(AppSettings.instance.ollamaBaseUrl);

  Future<bool> probe() async {
    try {
      final r = await http
          .get(Uri.parse('$base/models'))
          .timeout(const Duration(seconds: 3));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<String> chat(String prompt, {String? grammar}) async {
    if (grammar != null) {
      // Milestone 9 gate (docs/VERIFY.md): GBNF grammar support via
      // Ollama's OpenAI-compatible endpoint is UNVERIFIED, and the earlier
      // draft silently forwarded a `grammar` field that endpoint is not
      // documented to accept. Fail loudly instead of guessing an API.
      throw UnsupportedError(
          'GBNF grammar via Ollama /v1 is unverified - see docs/VERIFY.md');
    }
    final body = <String, dynamic>{
      'model': AppSettings.instance.ollamaModel,
      'messages': [
        {'role': 'user', 'content': prompt}
      ],
      'stream': false,
    };

    final r = await http
        .post(
          Uri.parse('$base/chat/completions'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 120));
    if (r.statusCode != 200) {
      throw StateError(
          'Ollama HTTP ${r.statusCode}: ${providerBodyExcerpt(r.body)}');
    }
    return parseOpenAiChatContent(r.body, provider: 'Ollama');
  }
}
