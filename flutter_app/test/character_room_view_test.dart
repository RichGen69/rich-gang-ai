import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rich_gang_ai/core/character.dart';
import 'package:rich_gang_ai/core/room_turn_ledger.dart';
import 'package:rich_gang_ai/views/character_room_view.dart';

/// Character Room smoke locks (2026-11-29): the view renders the
/// room with an empty ledger, records a user turn, and records a
/// character reply linked to it; an empty reply draft posts
/// nothing and invents no line.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  CharacterDef def(String id, String name) => CharacterDef.fromJson({
        'id': id,
        'name': name,
        'display_name': name,
        'title': 'Tester',
        'roles': ['conversational'],
        'core': 'core',
        'personality': 'p',
        'speech_style': 's',
        'interests': <String>[],
        'status': 'registry_only_unconfigured',
      });

  testWidgets('records a user turn and a linked character reply',
      (tester) async {
    final ledger = RoomTurnLedger();
    await ledger.load();
    final roster = [def('lucifer_morningstar', 'Lucifer'), def('mammon', 'Mammon')];

    await tester.pumpWidget(MaterialApp(
      home: CharacterRoomView(
        roomId: 'test-room',
        roster: roster,
        ledger: ledger,
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Character Room'), findsOneWidget);
    expect(find.text('No turns recorded in this room yet.'),
        findsOneWidget);

    // User turn.
    await tester.enterText(
        find.byType(TextField), 'What does everyone think of the deal?');
    await tester.tap(find.text('SEND USER TURN'));
    await tester.pumpAndSettle();
    expect(find.text('What does everyone think of the deal?'),
        findsOneWidget);
    expect(find.textContaining('Richard [USER]'), findsOneWidget);

    // Empty character reply posts nothing.
    await tester.tap(find.text('CHARACTER REPLY'));
    await tester.pump();
    expect(find.textContaining('Type the character'), findsOneWidget);
    expect(ledger.turnsFor('test-room'), hasLength(1));

    // Character reply links to the user turn at round 2.
    await tester.enterText(
        find.byType(TextField), 'A fair question, my friend.');
    await tester.tap(find.text('CHARACTER REPLY'));
    await tester.pumpAndSettle();
    expect(find.text('A fair question, my friend.'), findsOneWidget);
    final turns = ledger.turnsFor('test-room');
    expect(turns, hasLength(2));
    expect(turns[1].replyToTurnId, turns[0].id);
    expect(turns[1].roundIndex, 2);
    expect(turns[1].speakerRole, 'CHARACTER');
    expect(find.textContaining('(re #1)'), findsOneWidget);
  });
}
