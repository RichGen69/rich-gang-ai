import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rich_gang_ai/core/affect_engine.dart';
import 'package:rich_gang_ai/core/character.dart';
import 'package:rich_gang_ai/core/inference_router.dart';
import 'package:rich_gang_ai/core/persistent_mind.dart';
import 'package:rich_gang_ai/core/room_turn_ledger.dart';
import 'package:rich_gang_ai/core/roundtable.dart';

/// P0 — one ordered record of the Room (2026-12-12): every turn
/// RoundtableSession generates is written to RoomTurnLedger with
/// its real route label, exactly once, in order — and a failed
/// turn writes nothing. The ledger is the transcript's durable
/// backing, so the test also proves the turns survive a reload.
///
/// The session paces itself (2 s between turns), so the tests
/// drive the auto-loop and poll, the same pattern as
/// danny_roundtable_test.dart. thinkSteps is off: with it on, the
/// thinker would make extra personaDialogue calls and the call
/// count would no longer equal the turn count. The topic and the
/// canned lines contain no web-search cue words, so no search
/// runs either.
class _ScriptedRoomRouter extends InferenceRouter {
  _ScriptedRoomRouter(
      {this.throwOnCall = 0, this.emptyOnCall = 0, this.longOnCall = 0});

  /// Throw on this 1-based call (0 = never throw).
  final int throwOnCall;

  /// Return an empty line on this 1-based call (0 = never).
  final int emptyOnCall;

  /// Return a 5000-char line on this 1-based call (0 = never).
  final int longOnCall;
  int calls = 0;

  @override
  Future<String> run(InferenceTask task, String prompt,
      {String? grammar}) async {
    calls++;
    if (throwOnCall > 0 && calls == throwOnCall) {
      throw StateError('scripted inference failure');
    }
    if (emptyOnCall > 0 && calls == emptyOnCall) return '';
    if (longOnCall > 0 && calls == longOnCall) {
      return '${'ab ' * 1666}ab';
    }
    return 'Table line $calls: the room talks.';
  }
}

class _FailingLedger extends RoomTurnLedger {
  bool failWrites = true;

  @override
  Future<List<RoomTurn>> addChunkedTurn({
    required String roomId,
    required String speakerName,
    required String speakerRole,
    String? targetSpeaker,
    String? content,
    int? replyToTurnId,
    int roundIndex = 1,
    String modelTier = RoomTurnLedger.recordedTier,
  }) async {
    if (failWrites) throw StateError('scripted ledger write failure');
    return super.addChunkedTurn(
      roomId: roomId,
      speakerName: speakerName,
      speakerRole: speakerRole,
      targetSpeaker: targetSpeaker,
      content: content,
      replyToTurnId: replyToTurnId,
      roundIndex: roundIndex,
      modelTier: modelTier,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    MindStore.instance = null;
  });

  CharacterRegistry loadRegistry() => CharacterRegistry.parse(
      File('assets/characters.json').readAsStringSync());

  RoundtableSession buildSession({
    required CharacterRegistry registry,
    required RoomTurnLedger ledger,
    required String roomId,
    InferenceRouter? router,
  }) {
    final session = RoundtableSession(
      affects: AffectEngine(registry),
      router: router ?? _ScriptedRoomRouter(),
      ledger: ledger,
      roomId: roomId,
    );
    session.thinkSteps = false;
    return session;
  }

  Future<void> driveToTurns(
      RoundtableSession session, int turns) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (session.transcript.length < turns &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    session.pause();
    // Settle: a turn in flight finishes generation in ms, and the
    // 2 s pacing delay cannot produce a turn while paused.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(session.transcript.length, turns,
        reason: 'table did not produce $turns turns in 30 s');
  }

  test('every generated turn lands in the ledger exactly once, in order',
      () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-order',
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger wiring');

    await driveToTurns(session, 5);

    final recorded = ledger.turnsFor('test-room-order');
    expect(recorded, hasLength(5));
    final ids = recorded.map((t) => t.id).toList();
    expect(ids.toSet(), hasLength(5), reason: 'a turn appears twice');
    for (var i = 1; i < ids.length; i++) {
      expect(ids[i], greaterThan(ids[i - 1]),
          reason: 'ledger turns are out of order');
    }
    for (var i = 0; i < 5; i++) {
      expect(recorded[i].content, session.transcript[i].text);
      expect(recorded[i].speakerName, session.transcript[i].speakerName);
      expect(recorded[i].speakerRole, 'CHARACTER');
      expect(recorded[i].modelTier, 'personaDialogue',
          reason: 'generic turn must carry the real InferenceTask name');
    }

    // Durable backing: a fresh ledger reloaded from storage has
    // the same turns, in the same order.
    final reloaded = RoomTurnLedger();
    await reloaded.load();
    final again = reloaded.turnsFor('test-room-order');
    expect(
        again.map((t) => t.content).toList(),
        recorded.map((t) => t.content).toList());
    expect(again.map((t) => t.modelTier).toList(),
        recorded.map((t) => t.modelTier).toList());
  });

  test('chains keep incrementing past 6 — one unbroken chain', () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-chain',
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger chains');

    await driveToTurns(session, 10);

    final recorded = ledger.turnsFor('test-room-chain');
    expect(recorded, hasLength(10));
    expect(recorded.map((t) => t.roundIndex).toList(),
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    for (var i = 1; i < recorded.length; i++) {
      expect(recorded[i].replyToTurnId, recorded[i - 1].id);
    }
  });

  test('a 5000-char turn lands complete across chained ledger turns',
      () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-long',
      router: _ScriptedRoomRouter(longOnCall: 1),
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger long lines');

    await driveToTurns(session, 2);

    // The transcript holds the full 5000-char line as one turn.
    expect(session.transcript, hasLength(2));
    expect(session.transcript[0].text, hasLength(5000));
    // The ledger holds it as two chained turns, same label.
    final recorded = ledger.turnsFor('test-room-long');
    expect(recorded, hasLength(3));
    expect(recorded[0].content + recorded[1].content,
        session.transcript[0].text);
    expect(recorded[0].modelTier, 'personaDialogue');
    expect(recorded[1].modelTier, 'personaDialogue');
    expect(recorded[1].replyToTurnId, recorded[0].id);
    expect(recorded[2].replyToTurnId, recorded[1].id);
    expect(recorded.map((t) => t.roundIndex).toList(), [1, 2, 3]);
    expect(recorded[2].content, session.transcript[1].text);
  });

  test('an empty turn writes nothing and the session continues', () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-empty',
      router: _ScriptedRoomRouter(emptyOnCall: 2),
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger empty lines');

    await driveToTurns(session, 2);

    // Two real turns (calls 1 and 3); the empty call 2 recorded
    // nothing and added no transcript line. Call 3 only happened
    // because the loop carried on past the empty turn — that is
    // the proof the session continued. (driveToTurns pauses the
    // session at the end, so status is paused here, not running.)
    expect(session.transcript, hasLength(2));
    expect(session.transcript.map((t) => t.text).toList(),
        ['Table line 1: the room talks.', 'Table line 3: the room talks.']);
    final recorded = ledger.turnsFor('test-room-empty');
    expect(recorded, hasLength(2));
    expect(recorded.map((t) => t.content).toList(),
        session.transcript.map((t) => t.text).toList());
    expect(recorded.every((t) => t.content.isNotEmpty), isTrue);
  });

  test('an interjection lands as a USER turn in order between generated turns',
      () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-interject',
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger interjections');

    await driveToTurns(session, 1);

    // Interject while settled (no step in flight): the write is
    // awaited, so ledger order matches transcript order.
    await session.interject('Richard here — carry on.');

    await driveToTurns(session, 3);

    expect(session.transcript, hasLength(3));
    expect(session.transcript[1].isUser, isTrue);
    expect(session.transcript[1].text, 'Richard here — carry on.');
    final recorded = ledger.turnsFor('test-room-interject');
    expect(recorded, hasLength(3));
    expect(recorded.map((t) => t.speakerRole).toList(),
        ['CHARACTER', 'USER', 'CHARACTER']);
    expect(recorded[1].speakerName, 'Richard');
    expect(recorded[1].content, 'Richard here — carry on.');
    expect(recorded[1].modelTier, RoomTurnLedger.recordedTier);
    expect(recorded.map((t) => t.roundIndex).toList(), [1, 2, 3]);
    expect(recorded[1].replyToTurnId, recorded[0].id);
    expect(recorded[2].replyToTurnId, recorded[1].id);
  });

  test('a failed turn writes nothing to the ledger', () async {
    final registry = loadRegistry();
    final ledger = RoomTurnLedger();
    await ledger.load();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-fail',
      router: _ScriptedRoomRouter(throwOnCall: 3),
    );
    final dan = registry.all.firstWhere((c) => c.id == 'dan');
    final sally = registry.all.firstWhere((c) => c.id == 'sally');
    session.start(withCast: [dan, sally], topic: 'ledger failure');

    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (session.status != RoundtableStatus.failed &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(session.status, RoundtableStatus.failed,
        reason: 'session did not fail on the scripted inference error');
    expect(session.failure, contains('Inference unavailable'));

    // Exactly the two turns that generated before the failure —
    // no partial third turn, in transcript or ledger.
    expect(session.transcript, hasLength(2));
    final recorded = ledger.turnsFor('test-room-fail');
    expect(recorded, hasLength(2));
    for (var i = 0; i < 2; i++) {
      expect(recorded[i].content, session.transcript[i].text);
      expect(recorded[i].speakerName, session.transcript[i].speakerName);
    }

    // Settle, then confirm nothing more arrives after the failure.
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(session.transcript, hasLength(2));
    expect(ledger.turnsFor('test-room-fail'), hasLength(2));
  });

  test('a ledger write failure surfaces a warning, never silence',
      () async {
    final registry = loadRegistry();
    final ledger = _FailingLedger();
    final session = buildSession(
      registry: registry,
      ledger: ledger,
      roomId: 'test-room-ledger-warning',
    );
    session.cast = [
      registry.all.firstWhere((c) => c.id == 'dan'),
      registry.all.firstWhere((c) => c.id == 'sally'),
    ];

    await session.interject('This line must not vanish quietly.');
    // The line stays in the transcript, the session is not
    // failed, and the storage failure is announced.
    expect(session.transcript, hasLength(1));
    expect(session.status, isNot(RoundtableStatus.failed));
    expect(session.ledgerWarning, contains('Ledger write failed'));
    expect(ledger.turnsFor('test-room-ledger-warning'), isEmpty);

    // The next successful recorded turn clears the warning.
    ledger.failWrites = false;
    await session.interject('Storage is back.');
    expect(session.ledgerWarning, isNull);
    expect(ledger.turnsFor('test-room-ledger-warning'), hasLength(1));
  });
}
