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
  _ScriptedRoomRouter({this.throwOnCall = 0});

  /// Throw on this 1-based call (0 = never throw).
  final int throwOnCall;
  int calls = 0;

  @override
  Future<String> run(InferenceTask task, String prompt,
      {String? grammar}) async {
    calls++;
    if (throwOnCall > 0 && calls == throwOnCall) {
      throw StateError('scripted inference failure');
    }
    return 'Table line $calls: the room talks.';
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

  test('chains advance one round each and restart at the 6-round cap',
      () async {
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

    await driveToTurns(session, 7);

    final recorded = ledger.turnsFor('test-room-chain');
    expect(recorded, hasLength(7));
    expect(recorded.map((t) => t.roundIndex).toList(),
        [1, 2, 3, 4, 5, 6, 1]);
    for (var i = 1; i < 6; i++) {
      expect(recorded[i].replyToTurnId, recorded[i - 1].id);
    }
    // Turn 7 starts a fresh chain — the ledger's 6-round rule,
    // not a workaround.
    expect(recorded[6].replyToTurnId, isNull);
    expect(recorded[6].roundIndex, 1);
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
}
