import 'dart:convert';
import 'package:http/http.dart' as http;
import 'provider_response.dart';
import 'secure_keys.dart';
import 'settings.dart';

/// Google Gemini inference. VERIFIED against Google's API reference:
/// POST https://generativelanguage.googleapis.com/v1beta/models/
/// {model}:generateContent with the key in the `x-goog-api-key`
/// header (NOT a ?key= query parameter — keys do not belong in URLs),
/// body {"contents":[{"parts":[{"text": ...}]}]}, answer text in
/// candidates[0].content.parts[].text. Response parts flagged
/// `"thought": true` are the model's reasoning traces, not its
/// answer, and are skipped.
class GeminiProvider {
  static const base = 'https://generativelanguage.googleapis.com/v1beta';

  Future<bool> probe() async {
    final key = await SecureKeys.geminiKey;
    if (key == null || key.isEmpty) return false;
    try {
      final r = await http.get(
        Uri.parse('$base/models'),
        headers: {'x-goog-api-key': key},
      ).timeout(const Duration(seconds: 6));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<String> chat(String prompt, {String? grammar}) async {
    final key = await SecureKeys.geminiKey;
    if (key == null || key.isEmpty) {
      throw StateError('no Gemini API key configured');
    }
    if (grammar != null) {
      throw UnsupportedError(
          'GBNF grammar via the Gemini API is not supported - '
          'grammars run on the local engine path only');
    }
    final model = AppSettings.instance.geminiModel.trim();
    if (model.isEmpty) {
      throw StateError('no Gemini model configured');
    }
    final r = await http
        .post(
          // Encode as ONE path segment: a model string containing
          // '/' or '..' must not walk to a different API route
          // with the key header attached.
          Uri.parse(
              '$base/models/${Uri.encodeComponent(model)}:generateContent'),
          headers: {
            'x-goog-api-key': key,
            'Content-Type': 'application/json',
          },
          body: jsonEncode(<String, dynamic>{
            'contents': [
              {
                'parts': [
                  {'text': prompt}
                ]
              }
            ],
          }),
        )
        .timeout(const Duration(seconds: 60));
    if (r.statusCode != 200) {
      throw StateError(
          'Gemini HTTP ${r.statusCode}: ${providerBodyExcerpt(r.body)}');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(r.body);
    } on FormatException {
      throw StateError(
          'Gemini returned a non-JSON body: ${providerBodyExcerpt(r.body)}');
    }
    final candidates =
        decoded is Map<String, dynamic> ? decoded['candidates'] : null;
    if (candidates is! List || candidates.isEmpty) {
      throw StateError(
          'Gemini returned no candidates: ${providerBodyExcerpt(r.body)}');
    }
    final first = candidates.first;
    final content = first is Map<String, dynamic> ? first['content'] : null;
    final parts = content is Map<String, dynamic> ? content['parts'] : null;
    if (parts is! List) {
      throw StateError(
          'Gemini candidate had no parts: ${providerBodyExcerpt(r.body)}');
    }
    final texts = <String>[
      for (final p in parts)
        if (p is Map<String, dynamic> &&
            p['thought'] != true &&
            p['text'] is String)
          p['text'] as String,
    ];
    if (texts.isEmpty) {
      throw StateError(
          'Gemini returned no answer text: ${providerBodyExcerpt(r.body)}');
    }
    return texts.join();
  }
}
