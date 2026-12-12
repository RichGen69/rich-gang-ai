import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// ROOM TURN LEDGER (2026-11-29) — an on-device, ordered record of
/// turns in a Room conversation: user turns, character turns, and
/// character-to-character replies.
///
/// WHAT IT IS: the multi-character turn engine from Richard's
/// 2026-11-29 expansion, adapted to THIS codebase. The pasted spec
/// was written against a Node backend that does not exist here
/// (no server.mjs / room_turns.mjs anywhere in the workspace), so
/// there is no server: turns live in SharedPreferences under
/// [storageKey], in the same pattern as [CallHistory], and the
/// ledger complements the existing [RoundtableSession] rather than
/// duplicating it — the roundtable generates live agent turns
/// through real inference; this ledger RECORDS turns (directed or
/// open-floor, chained by reply) so a conversation stays coherent
/// across screens and reconnects.
///
/// WHAT IT DOES NOT DO: it generates no replies, calls no model,
/// and claims no live model call. A turn recorded here is a turn
/// somebody (Richard, or a character line he entered) actually
/// posted — never a generated line. The [modelTier] on each turn is
/// a LABEL recorded as data only: the default [recordedTier] means
/// "recorded locally, no model call was made for this turn". A
/// caller that DID generate a turn through inference may pass the
/// real route label instead (e.g. the InferenceTask name). The
/// gemini-4-neon / hydrogen / carbon tier names from the pasted
/// spec do not exist in this codebase and are never used here.
///
/// RULES, enforced on every insert (a rejection throws, and the
/// view shows the message — nothing is silently dropped):
/// - content is 1..[maxTurnChars] characters;
/// - speakerName is 1..[maxSpeakerNameChars] characters;
/// - speakerRole is USER, CHARACTER, or SWAT;
/// - roundIndex is 1..[maxRounds] (6) — a chain cannot loop forever;
/// - a turn WITH a replyToTurnId must reply to a turn that exists
///   in the SAME room, and its roundIndex must be exactly the
///   parent's roundIndex + 1 (no skipping ahead, no replaying);
/// - a turn WITHOUT a replyToTurnId must start a chain at round 1.
///
/// LIMITS: the most recent [maxTurnsPerRoom] turns per room are
/// kept; older turns roll off and are gone. A malformed stored
/// record loads as an empty ledger, never a partial one — the
/// MindStore / CallHistory pattern. A data reset wipes it.
class RoomTurn {
  const RoomTurn({
    required this.id,
    required this.roomId,
    required this.speakerName,
    required this.speakerRole,
    required this.targetSpeaker,
    required this.replyToTurnId,
    required this.roundIndex,
    required this.modelTier,
    required this.content,
    required this.createdAt,
  });

  /// Auto-incremented within the ledger, starting at 1. Stable
  /// across save/load; ids are never reused after a roll-off.
  final int id;
  final String roomId;
  final String speakerName;

  /// 'USER' | 'CHARACTER' | 'SWAT'.
  final String speakerRole;

  /// Null for open floor, or the specific persona / 'USER' this
  /// turn is directed at.
  final String? targetSpeaker;

  /// The turn this one replies to, or null for a chain start.
  final int? replyToTurnId;
  final int roundIndex;

  /// Routing label recorded as data only — see the class doc.
  final String modelTier;
  final String content;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'roomId': roomId,
        'speakerName': speakerName,
        'speakerRole': speakerRole,
        'targetSpeaker': targetSpeaker,
        'replyToTurnId': replyToTurnId,
        'roundIndex': roundIndex,
        'modelTier': modelTier,
        'content': content,
        'createdAt': createdAt.toIso8601String(),
      };

  static RoomTurn? fromJson(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = raw['id'];
    final roomId = raw['roomId'];
    final speakerName = raw['speakerName'];
    final speakerRole = raw['speakerRole'];
    final roundIndex = raw['roundIndex'];
    final modelTier = raw['modelTier'];
    final content = raw['content'];
    final createdAt = raw['createdAt'];
    if (id is! int ||
        roomId is! String ||
        speakerName is! String ||
        speakerRole is! String ||
        roundIndex is! int ||
        modelTier is! String ||
        content is! String ||
        createdAt is! String) {
      return null;
    }
    final targetSpeaker = raw['targetSpeaker'];
    if (targetSpeaker != null && targetSpeaker is! String) return null;
    final replyToTurnId = raw['replyToTurnId'];
    if (replyToTurnId != null && replyToTurnId is! int) return null;
    final at = DateTime.tryParse(createdAt);
    if (at == null) return null;
    return RoomTurn(
      id: id,
      roomId: roomId,
      speakerName: speakerName,
      speakerRole: speakerRole,
      targetSpeaker: targetSpeaker as String?,
      replyToTurnId: replyToTurnId as int?,
      roundIndex: roundIndex,
      modelTier: modelTier,
      content: content,
      createdAt: at,
    );
  }
}

class RoomTurnLedger {
  RoomTurnLedger({this.maxTurnsPerRoom = 250});

  static const storageKey = 'room_turns_v1';

  /// Default tier label: the turn was recorded locally; no model
  /// call was made for it. See the class doc — this is a label,
  /// not a routing claim.
  static const recordedTier = 'recorded';

  static const maxTurnChars = 4000;
  static const maxRounds = 6;
  static const maxSpeakerNameChars = 64;
  static const maxRoomIdChars = 64;
  static const allowedRoles = {'USER', 'CHARACTER', 'SWAT'};

  final int maxTurnsPerRoom;

  final List<RoomTurn> _turns = [];

  List<RoomTurn> get all => List.unmodifiable(_turns);

  /// Turns for one room, in insertion order (oldest first).
  List<RoomTurn> turnsFor(String roomId) =>
      _turns.where((t) => t.roomId == roomId).toList();

  RoomTurn? byId(int id) {
    for (final t in _turns) {
      if (t.id == id) return t;
    }
    return null;
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final restored = <RoomTurn>[];
      for (final item in decoded) {
        final turn = RoomTurn.fromJson(item);
        if (turn == null) return; // Malformed: empty, never partial.
        restored.add(turn);
      }
      _turns
        ..clear()
        ..addAll(restored);
    } catch (_) {
      _turns.clear();
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        storageKey,
        jsonEncode([for (final t in _turns) t.toJson()]),
      );
    } catch (_) {
      // Persistence failure degrades to in-memory only.
    }
  }

  void _enforceCaps(String roomId) {
    final inRoom = _turns.where((t) => t.roomId == roomId).toList();
    while (inRoom.length > maxTurnsPerRoom) {
      final oldest = inRoom.removeAt(0);
      _turns.remove(oldest);
    }
  }

  /// Records one turn. Throws [ArgumentError] for malformed input
  /// (bad role, empty/oversize content or names, out-of-range
  /// round) and [StateError] when a reply references a turn that
  /// does not exist in this room or breaks the round chain.
  Future<RoomTurn> addTurn({
    required String roomId,
    required String speakerName,
    required String speakerRole,
    String? targetSpeaker,
    String? content,
    int? replyToTurnId,
    int roundIndex = 1,
    String modelTier = recordedTier,
  }) async {
    final room = roomId.trim();
    if (room.isEmpty || room.length > maxRoomIdChars) {
      throw ArgumentError('roomId must be 1..$maxRoomIdChars characters');
    }
    final speaker = speakerName.trim();
    if (speaker.isEmpty || speaker.length > maxSpeakerNameChars) {
      throw ArgumentError(
          'speakerName must be 1..$maxSpeakerNameChars characters');
    }
    final role = speakerRole.trim().toUpperCase();
    if (!allowedRoles.contains(role)) {
      throw ArgumentError('speakerRole must be USER, CHARACTER, or SWAT');
    }
    final text = content?.trim() ?? '';
    if (text.isEmpty || text.length > maxTurnChars) {
      throw ArgumentError('content must be 1..$maxTurnChars characters');
    }
    final target = targetSpeaker?.trim();
    final cleanTarget = (target == null || target.isEmpty) ? null : target;
    if (cleanTarget != null && cleanTarget.length > maxSpeakerNameChars) {
      throw ArgumentError(
          'targetSpeaker must be at most $maxSpeakerNameChars characters');
    }
    if (roundIndex < 1 || roundIndex > maxRounds) {
      throw ArgumentError('roundIndex must be 1..$maxRounds');
    }

    RoomTurn? parent;
    if (replyToTurnId != null) {
      if (replyToTurnId <= 0) {
        throw ArgumentError('replyToTurnId must be a positive integer');
      }
      parent = byId(replyToTurnId);
      if (parent == null || parent.roomId != room) {
        throw StateError('Parent turn not found in room');
      }
      if (roundIndex != parent.roundIndex + 1) {
        throw StateError(
            'Reply roundIndex must equal parent roundIndex + 1');
      }
    } else if (roundIndex != 1) {
      throw StateError(
          'A turn without replyToTurnId must start at roundIndex 1');
    }

    final nextId = _turns.isEmpty
        ? 1
        : _turns.map((t) => t.id).reduce((a, b) => a > b ? a : b) + 1;
    final turn = RoomTurn(
      id: nextId,
      roomId: room,
      speakerName: speaker,
      speakerRole: role,
      targetSpeaker: cleanTarget,
      replyToTurnId: replyToTurnId,
      roundIndex: roundIndex,
      modelTier: modelTier,
      content: text,
      createdAt: DateTime.now(),
    );
    _turns.add(turn);
    _enforceCaps(room);
    await _save();
    return turn;
  }

  Future<void> clearRoom(String roomId) async {
    _turns.removeWhere((t) => t.roomId == roomId);
    await _save();
  }

  Future<void> clearAll() async {
    _turns.clear();
    await _save();
  }
}
