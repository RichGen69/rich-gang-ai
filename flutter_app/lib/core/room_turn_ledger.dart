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
/// somebody actually posted — Richard's own line, a character
/// line he entered, or a line the Roundtable generated through
/// real inference (P0: generated turns are recorded with their
/// real route label, e.g. the InferenceTask name). The [modelTier]
/// on each turn is a LABEL recorded as data only: the default
/// [recordedTier] means "recorded locally, no model call was made
/// for this turn". A caller that DID generate a turn through
/// inference passes the real route label instead. The
/// gemini-4-neon / hydrogen / carbon tier names from the pasted
/// spec do not exist in this codebase and are never used here.
///
/// RULES, enforced on every insert (a rejection throws, and the
/// view shows the message — nothing is silently dropped):
/// - content is 1..[maxTurnChars] characters for [addTurn];
///   [addChunkedTurn] records longer content as sequential
///   chained turns instead, so nothing is ever dropped or
///   truncated on length;
/// - speakerName is 1..[maxSpeakerNameChars] characters;
/// - speakerRole is USER, CHARACTER, or SWAT;
/// - roundIndex is 1.. with no cap — one continuous chain;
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
    // Stored records must satisfy the same invariants addTurn
    // enforces — a hand-edited/corrupt record with id<=0, a
    // bogus role, or oversize content is malformed, not a turn.
    if (id < 1 ||
        roundIndex < 1 ||
        (replyToTurnId is int && replyToTurnId < 1) ||
        roomId.trim().isEmpty ||
        roomId.length > RoomTurnLedger.maxRoomIdChars ||
        speakerName.trim().isEmpty ||
        speakerName.length > RoomTurnLedger.maxSpeakerNameChars ||
        !RoomTurnLedger.allowedRoles.contains(speakerRole) ||
        content.isEmpty ||
        content.length > RoomTurnLedger.maxTurnChars ||
        (targetSpeaker is String &&
            targetSpeaker.length > RoomTurnLedger.maxSpeakerNameChars)) {
      return null;
    }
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
  RoomTurnLedger({this.maxTurnsPerRoom = 250}) {
    if (maxTurnsPerRoom < 1) {
      throw ArgumentError('maxTurnsPerRoom must be at least 1');
    }
  }

  static const storageKey = 'room_turns_v1';

  /// Default tier label: the turn was recorded locally; no model
  /// call was made for it. See the class doc — this is a label,
  /// not a routing claim.
  static const recordedTier = 'recorded';

  static const maxTurnChars = 4000;
  static const maxSpeakerNameChars = 64;
  static const maxRoomIdChars = 64;
  static const allowedRoles = {'USER', 'CHARACTER', 'SWAT'};

  final int maxTurnsPerRoom;

  final List<RoomTurn> _turns = [];

  /// Next id to assign. Persisted alongside the turns so ids are
  /// never reused — including after clearAll/clearRoom empties
  /// the list (the old max-id+1 derivation reused id 1 then,
  /// breaking the documented never-reused invariant and any
  /// replyToTurnId still held by a caller).
  int _nextId = 1;

  /// Serializes saves: concurrent addTurn calls must not let an
  /// older snapshot's platform write land after a newer one.
  Future<void> _saveChain = Future<void>.value();

  /// Last persistence failure, or null when the last load/save
  /// succeeded. Persistence degrades to in-memory only on
  /// failure, but never silently: callers surface this so a
  /// storage failure is announced, not swallowed (2026-12-12).
  String? lastPersistenceError;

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
      if (raw == null) {
        _turns.clear();
        _nextId = 1;
        lastPersistenceError = null;
        return;
      }
      final decoded = jsonDecode(raw);
      // Current shape: {"nextId": N, "turns": [...]}. Legacy
      // shape (pre-2026-12-24 audit): a bare list of turns.
      final List<dynamic> items;
      var storedNextId = 1;
      if (decoded is List) {
        items = decoded;
      } else if (decoded is Map<String, dynamic> && decoded['turns'] is List) {
        items = decoded['turns'] as List<dynamic>;
        final n = decoded['nextId'];
        if (n is int && n >= 1) storedNextId = n;
      } else {
        _turns.clear();
        _nextId = 1;
        lastPersistenceError = 'stored ledger is malformed; starting empty';
        return;
      }
      final restored = <RoomTurn>[];
      final seenIds = <int>{};
      for (final item in items) {
        final turn = RoomTurn.fromJson(item);
        if (turn == null || !seenIds.add(turn.id)) {
          // Malformed (or duplicate ids): empty, never partial —
          // and actually cleared, so a reload over corrupt
          // storage cannot keep serving the previous turns.
          _turns.clear();
          _nextId = 1;
          lastPersistenceError = 'stored ledger is malformed; starting empty';
          return;
        }
        restored.add(turn);
      }
      _turns
        ..clear()
        ..addAll(restored);
      final maxId = restored.fold<int>(0, (m, t) => t.id > m ? t.id : m);
      _nextId = storedNextId > maxId ? storedNextId : maxId + 1;
      // A stored ledger over the per-room cap (cap lowered, or
      // hand-edited) rolls off oldest-first on load too.
      for (final room in restored.map((t) => t.roomId).toSet()) {
        _enforceCaps(room);
      }
      lastPersistenceError = null;
    } catch (e) {
      _turns.clear();
      lastPersistenceError = 'ledger load failed: $e';
    }
  }

  Future<void> _save() {
    // Chain onto the previous save so platform writes land in
    // call order; the snapshot is encoded when this save runs,
    // so it always carries the newest state.
    final run = _saveChain.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final ok = await prefs.setString(
          storageKey,
          jsonEncode({
            'nextId': _nextId,
            'turns': [for (final t in _turns) t.toJson()],
          }),
        );
        lastPersistenceError = ok ? null : 'ledger save was refused by storage';
      } catch (e) {
        // Persistence failure degrades to in-memory only — and is
        // recorded in lastPersistenceError for the UI to surface.
        lastPersistenceError = 'ledger save failed: $e';
      }
    });
    _saveChain = run;
    return run;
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
  /// Content is trimmed before storing; a turn longer than
  /// [maxTurnChars] belongs in [addChunkedTurn] instead.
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
    return _insert(
      room: room,
      speaker: speaker,
      role: role,
      target: cleanTarget,
      text: text,
      replyToTurnId: replyToTurnId,
      roundIndex: roundIndex,
      modelTier: modelTier,
    );
  }

  /// Records content of any length as sequential chained turns —
  /// the same speaker, role, target and tier label, each piece at
  /// most [maxTurnChars], chained as replies in order. Nothing is
  /// dropped or truncated: the pieces concatenate to the trimmed
  /// input exactly. An empty or whitespace-only input records
  /// nothing and returns an empty list. The first piece replies
  /// to [replyToTurnId] (or starts a chain at [roundIndex]);
  /// every later piece replies to the piece before it.
  Future<List<RoomTurn>> addChunkedTurn({
    required String roomId,
    required String speakerName,
    required String speakerRole,
    String? targetSpeaker,
    String? content,
    int? replyToTurnId,
    int roundIndex = 1,
    String modelTier = recordedTier,
  }) async {
    final text = content?.trim() ?? '';
    if (text.isEmpty) return [];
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
    final target = targetSpeaker?.trim();
    final cleanTarget = (target == null || target.isEmpty) ? null : target;
    if (cleanTarget != null && cleanTarget.length > maxSpeakerNameChars) {
      throw ArgumentError(
          'targetSpeaker must be at most $maxSpeakerNameChars characters');
    }
    final pieces = _chunkText(text);
    final written = <RoomTurn>[];
    var parentId = replyToTurnId;
    var round = roundIndex;
    for (final piece in pieces) {
      // Cap enforcement is deferred to the end of the chain:
      // enforcing per-piece could evict the parent piece in a
      // small-cap room and fail the next piece mid-write,
      // leaving a partial chain. Roll-off still applies to the
      // finished chain as a whole.
      final turn = await _insert(
        room: room,
        speaker: speaker,
        role: role,
        target: cleanTarget,
        text: piece,
        replyToTurnId: parentId,
        roundIndex: round,
        modelTier: modelTier,
        enforceCap: false,
      );
      written.add(turn);
      parentId = turn.id;
      round = turn.roundIndex + 1;
    }
    _enforceCaps(room);
    await _save();
    return written;
  }

  /// Splits [text] into pieces of at most [maxTurnChars] that
  /// concatenate back to [text] exactly. Splits prefer the last
  /// whitespace inside the window so words stay whole; with no
  /// whitespace in the window the split is a hard cut. The split
  /// point keeps the whitespace on the earlier piece, so no
  /// character is ever lost at a boundary.
  static List<String> _chunkText(String text) {
    final pieces = <String>[];
    var rest = text;
    while (rest.length > maxTurnChars) {
      var split = -1;
      for (var i = maxTurnChars - 1; i >= 0; i--) {
        final c = rest.codeUnitAt(i);
        if (c == 0x20 || c == 0x0A || c == 0x09) {
          split = i;
          break;
        }
      }
      if (split <= 0) {
        // No whitespace to split on (or only at position 0, which
        // would make an empty first piece): hard cut at the cap,
        // backed off one code unit if the cut would split a
        // surrogate pair (lone surrogates corrupt JSON storage).
        var cut = maxTurnChars;
        final unit = rest.codeUnitAt(cut - 1);
        if (unit >= 0xD800 && unit <= 0xDBFF) cut--;
        pieces.add(rest.substring(0, cut));
        rest = rest.substring(cut);
      } else {
        pieces.add(rest.substring(0, split + 1));
        rest = rest.substring(split + 1);
      }
    }
    pieces.add(rest);
    return pieces;
  }

  /// Inserts one already-scrubbed turn. Validates the reply chain
  /// and round: a reply must reference a turn in the same room and
  /// advance exactly one round; a chain start must be round 1.
  /// Rounds are unbounded — one continuous chain, no restart.
  Future<RoomTurn> _insert({
    required String room,
    required String speaker,
    required String role,
    required String? target,
    required String text,
    required int? replyToTurnId,
    required int roundIndex,
    required String modelTier,
    bool enforceCap = true,
  }) async {
    if (text.isEmpty || text.length > maxTurnChars) {
      throw ArgumentError('content must be 1..$maxTurnChars characters');
    }
    if (roundIndex < 1) {
      throw ArgumentError('roundIndex must be at least 1');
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
        throw StateError('Reply roundIndex must equal parent roundIndex + 1');
      }
    } else if (roundIndex != 1) {
      throw StateError(
          'A turn without replyToTurnId must start at roundIndex 1');
    }

    final turn = RoomTurn(
      id: _nextId++,
      roomId: room,
      speakerName: speaker,
      speakerRole: role,
      targetSpeaker: target,
      replyToTurnId: replyToTurnId,
      roundIndex: roundIndex,
      modelTier: modelTier,
      content: text,
      createdAt: DateTime.now(),
    );
    _turns.add(turn);
    if (enforceCap) _enforceCaps(room);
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
