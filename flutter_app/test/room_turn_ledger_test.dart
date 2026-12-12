import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rich_gang_ai/core/room_turn_ledger.dart';

/// Room turn ledger locks (2026-11-29, chain uncapped 2026-12-12):
/// turns are recorded in order with directed/open-floor targets
/// and reply chaining; rounds keep incrementing with no cap, a
/// reply must advance exactly one round from a parent in the same
/// room, a chain start must be round 1, content is 1..4000 chars
/// per turn (longer content goes through addChunkedTurn, which
/// splits it into chained turns without dropping anything), and
/// the ledger records turns only — it generates nothing and its
/// default tier label says so ('recorded').
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<RoomTurnLedger> freshLedger() async {
    final ledger = RoomTurnLedger();
    await ledger.load();
    return ledger;
  }

  test('root turn then chained replies advance one round each', () async {
    final ledger = await freshLedger();
    final root = await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'What does everyone think of the deal?',
    );
    expect(root.id, 1);
    expect(root.roundIndex, 1);
    expect(root.targetSpeaker, isNull);
    expect(root.replyToTurnId, isNull);
    expect(root.modelTier, RoomTurnLedger.recordedTier);

    final reply = await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Lucifer',
      speakerRole: 'CHARACTER',
      targetSpeaker: 'Richard',
      replyToTurnId: root.id,
      roundIndex: 2,
      content: 'A fair question, my friend. What are you offering?',
    );
    expect(reply.replyToTurnId, root.id);
    expect(reply.roundIndex, 2);

    // The chain keeps going past the old 6-round cap: rounds
    // 3..10, one continuous chain, no restart seam.
    var parent = reply;
    for (var round = 3; round <= 10; round++) {
      parent = await ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Mammon',
        speakerRole: 'CHARACTER',
        targetSpeaker: 'Lucifer',
        replyToTurnId: parent.id,
        roundIndex: round,
        content: 'Round $round.',
      );
      expect(parent.roundIndex, round);
    }
    final turns = ledger.turnsFor('the-room');
    expect(turns, hasLength(10));
    expect(turns.map((t) => t.roundIndex).toList(),
        [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    for (var i = 1; i < turns.length; i++) {
      expect(turns[i].replyToTurnId, turns[i - 1].id);
    }
  });

  test('a turn without a reply must start at round 1', () async {
    final ledger = await freshLedger();
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Richard',
        speakerRole: 'USER',
        roundIndex: 2,
        content: 'Skipping ahead.',
      ),
      throwsStateError,
    );
    expect(ledger.turnsFor('the-room'), isEmpty);
  });

  test('a reply must reference a parent in the same room', () async {
    final ledger = await freshLedger();
    final other = await ledger.addTurn(
      roomId: 'other-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'A turn elsewhere.',
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Lucifer',
        speakerRole: 'CHARACTER',
        replyToTurnId: other.id,
        roundIndex: 2,
        content: 'Replying across rooms.',
      ),
      throwsStateError,
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Lucifer',
        speakerRole: 'CHARACTER',
        replyToTurnId: 999,
        roundIndex: 2,
        content: 'Replying to nothing.',
      ),
      throwsStateError,
    );
  });

  test('a reply must advance exactly one round', () async {
    final ledger = await freshLedger();
    final root = await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'Go.',
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Lucifer',
        speakerRole: 'CHARACTER',
        replyToTurnId: root.id,
        roundIndex: 3,
        content: 'Skipped round 2.',
      ),
      throwsStateError,
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Lucifer',
        speakerRole: 'CHARACTER',
        replyToTurnId: root.id,
        roundIndex: 1,
        content: 'Replayed round 1.',
      ),
      throwsStateError,
    );
  });

  test('content, speaker, and role are validated', () async {
    final ledger = await freshLedger();
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Richard',
        speakerRole: 'USER',
        content: '   ',
      ),
      throwsArgumentError,
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Richard',
        speakerRole: 'USER',
        content: 'x' * 4001,
      ),
      throwsArgumentError,
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Richard',
        speakerRole: 'NARRATOR',
        content: 'No such role.',
      ),
      throwsArgumentError,
    );
    await expectLater(
      ledger.addTurn(
        roomId: 'the-room',
        speakerName: '',
        speakerRole: 'USER',
        content: 'No speaker.',
      ),
      throwsArgumentError,
    );
    expect(ledger.turnsFor('the-room'), isEmpty);

    // Exactly 4000 chars is accepted.
    final maxed = await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'x' * 4000,
    );
    expect(maxed.content, hasLength(4000));
  });

  test('addChunkedTurn records long content complete across chained turns',
      () async {
    final ledger = await freshLedger();
    // 5000 chars with spaces: splits prefer word boundaries.
    final longText = '${'ab ' * 1666}ab';
    expect(longText, hasLength(5000));
    final written = await ledger.addChunkedTurn(
      roomId: 'the-room',
      speakerName: 'Lucifer',
      speakerRole: 'CHARACTER',
      content: longText,
      modelTier: 'personaDialogue',
    );
    expect(written, hasLength(2));
    expect(written[0].content.length, lessThanOrEqualTo(4000));
    expect(written[1].content.length, lessThanOrEqualTo(4000));
    // Nothing dropped: the pieces concatenate to the input exactly.
    expect(written.map((t) => t.content).join(), longText);
    // Same label, chained, rounds advance.
    expect(written.map((t) => t.modelTier).toList(),
        ['personaDialogue', 'personaDialogue']);
    expect(written[1].replyToTurnId, written[0].id);
    expect(written.map((t) => t.roundIndex).toList(), [1, 2]);

    // Hard cut: no whitespace anywhere still lands complete.
    final solid = await ledger.addChunkedTurn(
      roomId: 'the-room',
      speakerName: 'Mammon',
      speakerRole: 'CHARACTER',
      content: 'x' * 5000,
      replyToTurnId: written[1].id,
      roundIndex: 3,
    );
    expect(solid, hasLength(2));
    expect(solid.map((t) => t.content).join(), 'x' * 5000);
    expect(solid[0].content, hasLength(4000));
    expect(solid[1].content, hasLength(1000));
    expect(solid.map((t) => t.roundIndex).toList(), [3, 4]);

    // Short content is a single turn, unchanged behaviour.
    final short = await ledger.addChunkedTurn(
      roomId: 'the-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'Short.',
      replyToTurnId: solid[1].id,
      roundIndex: 5,
    );
    expect(short, hasLength(1));
    expect(short[0].content, 'Short.');
  });

  test('addChunkedTurn with empty content records nothing', () async {
    final ledger = await freshLedger();
    expect(
        await ledger.addChunkedTurn(
          roomId: 'the-room',
          speakerName: 'Richard',
          speakerRole: 'USER',
          content: '   ',
        ),
        isEmpty);
    expect(ledger.turnsFor('the-room'), isEmpty);
  });

  test('a caller-supplied tier label is recorded as data', () async {
    final ledger = await freshLedger();
    final turn = await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Lucifer',
      speakerRole: 'CHARACTER',
      content: 'Generated elsewhere, recorded here.',
      modelTier: 'personaDialogue',
    );
    expect(turn.modelTier, 'personaDialogue');
  });

  test('turns round-trip through storage in order', () async {
    final ledger = await freshLedger();
    await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Richard',
      speakerRole: 'USER',
      content: 'First.',
    );
    await ledger.addTurn(
      roomId: 'the-room',
      speakerName: 'Bosworth',
      speakerRole: 'CHARACTER',
      replyToTurnId: 1,
      roundIndex: 2,
      content: 'Hm.',
    );
    final reloaded = RoomTurnLedger();
    await reloaded.load();
    final turns = reloaded.turnsFor('the-room');
    expect(turns.map((t) => t.content).toList(), ['First.', 'Hm.']);
    expect(turns.map((t) => t.id).toList(), [1, 2]);
    expect(turns[1].replyToTurnId, 1);
  });

  test('malformed stored turns load as an empty ledger', () async {
    SharedPreferences.setMockInitialValues({
      RoomTurnLedger.storageKey: '[{"id": "not-an-int"}]',
    });
    final ledger = RoomTurnLedger();
    await ledger.load();
    expect(ledger.all, isEmpty);
  });

  test('oldest turns roll off past the per-room cap', () async {
    final ledger = RoomTurnLedger(maxTurnsPerRoom: 3);
    await ledger.load();
    for (var i = 0; i < 5; i++) {
      await ledger.addTurn(
        roomId: 'the-room',
        speakerName: 'Richard',
        speakerRole: 'USER',
        content: 'Turn $i.',
      );
    }
    final turns = ledger.turnsFor('the-room');
    expect(turns, hasLength(3));
    expect(turns.map((t) => t.content).toList(),
        ['Turn 2.', 'Turn 3.', 'Turn 4.']);
    // Ids keep increasing — never reused after a roll-off.
    expect(turns.map((t) => t.id).toList(), [3, 4, 5]);
  });
}
