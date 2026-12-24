import 'dart:convert';

/// Shared, defensive parsing for OpenAI-compatible chat responses
/// (NVIDIA / OpenAI / Ollama all speak this shape).
///
/// WHY THIS EXISTS (2026-12-24 audit): each provider used to cast
/// the decoded body field-by-field (`as Map<String, dynamic>`,
/// `choices.first as Map...`). A malformed or hostile 200 body —
/// a list where a map belongs, a string choice, a numeric
/// content — threw a raw TypeError instead of the StateError the
/// InferenceRouter's fallback logic is written around, and the
/// three copies could drift. One parser, one error shape:
/// every malformed body is a [StateError] naming the provider,
/// with a bounded excerpt (never the whole body: provider errors
/// can be huge and can echo request data back into logs/UI).
String parseOpenAiChatContent(String body, {required String provider}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw StateError('$provider returned a non-JSON body: ${_excerpt(body)}');
  }
  if (decoded is! Map<String, dynamic>) {
    throw StateError('$provider returned a non-object body: ${_excerpt(body)}');
  }
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty) {
    throw StateError('$provider returned no choices: ${_excerpt(body)}');
  }
  final first = choices.first;
  if (first is! Map<String, dynamic>) {
    throw StateError(
        '$provider returned a malformed choice: ${_excerpt(body)}');
  }
  final message = first['message'];
  if (message is! Map<String, dynamic>) {
    throw StateError(
        '$provider returned a choice with no message: ${_excerpt(body)}');
  }
  final content = message['content'];
  if (content == null) return '';
  if (content is! String) {
    throw StateError('$provider returned non-text content: ${_excerpt(body)}');
  }
  return content;
}

/// Bounded, single-line excerpt of a provider body for error
/// messages. 200 chars is enough to diagnose; the rest stays out
/// of logs and the UI.
String providerBodyExcerpt(String body) => _excerpt(body);

String _excerpt(String body) {
  final flat = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= 200 ? flat : '${flat.substring(0, 200)}…';
}

/// Parse an HTTP Retry-After header value (delta-seconds form)
/// into a bounded cooldown. A server must not be able to park
/// the router for years (`Retry-After: 999999999`) or in the
/// past (negative): the result is clamped to 0..15 minutes, the
/// same ceiling the router's own back-off schedule uses. The
/// HTTP-date form and garbage return null (caller falls back to
/// its own schedule).
Duration? parseRetryAfter(String? header) {
  if (header == null) return null;
  final secs = int.tryParse(header.trim());
  if (secs == null) return null;
  return Duration(seconds: secs.clamp(0, 900));
}
