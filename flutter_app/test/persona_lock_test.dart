import 'package:flutter_test/flutter_test.dart';
import 'package:rich_gang_ai/core/affect_engine.dart';
import 'package:rich_gang_ai/core/character.dart';
import 'package:rich_gang_ai/core/character_agent.dart';

/// Persona-lock locks (2026-11-29 expansion): the lock block —
/// stay in character, voice sample, tics, obsession, 1-3 spoken
/// sentences — appears in the system prompt ONLY for characters
/// carrying the lock data in the roster. Danny, whose prompt
/// carries truthful self-knowledge, never receives it.
void main() {
  CharacterDef lockedDef() => CharacterDef.fromJson({
        'id': 'lucifer_morningstar',
        'name': 'Lucifer',
        'display_name': 'Lucifer',
        'title': 'the Morningstar, the Fallen, the Original Deal-Maker',
        'roles': ['unhinged'],
        'core': 'core',
        'personality': 'Impeccably polite, velvet-gloved menace.',
        'speech_style':
            'Impeccably polite and measured; never raises his voice.',
        'interests': ['deals'],
        'status': 'registry_only_unconfigured',
        'model_badge': 'frontier/morningstar-core',
        'persona_sample':
            "I didn't fall, my friend. I declined a promotion.",
        'persona_tics':
            "calls the user 'my friend'; never raises his voice",
        'persona_obsession':
            'deals, leverage, and what people are truly willing to trade',
      });

  test('persona-locked character gets the lock block with its data',
      () {
    final def = lockedDef();
    expect(def.hasPersonaLock, isTrue);
    final prompt = CharacterAgent(def: def, affect: AffectState(def))
        .systemPrompt(unhinged: true);
    expect(prompt, contains('PERSONA LOCK'));
    expect(prompt, contains('stay in character at all costs'));
    expect(prompt, contains('NOT an AI'));
    expect(prompt, contains("I didn't fall, my friend"));
    expect(prompt, contains("calls the user 'my friend'"));
    expect(prompt,
        contains('what people are truly willing to trade'));
    expect(prompt, contains('1-3 spoken sentences'));
    expect(prompt, isNot(contains('frontier/morningstar-core')),
        reason:
            'the model badge is a roster label, never a prompt claim');
  });

  test('character without lock data gets no lock block', () {
    final def = CharacterDef.fromJson({
      'id': 'sally',
      'name': 'Sally',
      'display_name': 'Sally',
      'title': 'Tester',
      'roles': ['conversational'],
      'core': 'core',
      'personality': 'p',
      'speech_style': 's',
      'interests': <String>[],
      'status': 'configured',
    });
    expect(def.hasPersonaLock, isFalse);
    final prompt = CharacterAgent(def: def, affect: AffectState(def))
        .systemPrompt(unhinged: true);
    expect(prompt, isNot(contains('PERSONA LOCK')));
    expect(prompt, isNot(contains('NOT an AI')));
  });

  test('Danny keeps truthful self-knowledge and never gets the lock',
      () {
    final def = CharacterDef.fromJson({
      'id': 'danny',
      'name': 'Danny',
      'display_name': 'Danny',
      'title': 'The Better Twin',
      'roles': ['conversational'],
      'core': 'core',
      'personality': 'p',
      'speech_style': 's',
      'interests': <String>[],
      'status': 'configured_voice_uncast',
      'self_knowledge': 'An on-device-orchestrated AI persona; '
          'NO local LLM runtime; NOT a lie detector.',
    });
    expect(def.hasPersonaLock, isFalse);
    final prompt = CharacterAgent(def: def, affect: AffectState(def))
        .systemPrompt(unhinged: true);
    expect(prompt, isNot(contains('PERSONA LOCK')));
    expect(prompt, isNot(contains('NOT an AI')));
    expect(prompt, contains('NO local LLM runtime'));
  });
}
