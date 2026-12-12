import 'dart:async';
import 'package:flutter/material.dart';
import '../core/character.dart';
import '../core/room_turn_ledger.dart';
import '../theme/obsidian.dart';

/// CHARACTER ROOM (2026-11-29) — directed and open-floor turns
/// between Richard and the cast, recorded in the on-device room
/// turn ledger.
///
/// The pasted spec for this screen was written against a Node
/// backend that does not exist in this app, so there is no backend
/// URI here: turns are recorded locally by [RoomTurnLedger] and
/// re-read on a 4-second poll (plain [Timer] with [mounted]
/// checks — this app has no lifecycle-guard mixin; the timer is
/// cancelled in [dispose]).
///
/// Honest scope, stated on the screen itself: this view RECORDS
/// turns. "CHARACTER REPLY" posts the line Richard typed as the
/// selected character's turn, linked to the last turn — it does
/// NOT generate a reply. Live generated character turns happen in
/// the Roundtable, which runs real inference; nothing here claims
/// a model call. An empty reply draft posts nothing (no canned
/// line is ever invented to fill it).
class CharacterRoomView extends StatefulWidget {
  const CharacterRoomView({
    super.key,
    this.roomId = 'the-room',
    this.roster,
    this.ledger,
  });

  final String roomId;

  /// Cast to offer. Null = load the shipped roster.
  final List<CharacterDef>? roster;

  /// Ledger to record into. Null = a fresh ledger for this view.
  final RoomTurnLedger? ledger;

  @override
  State<CharacterRoomView> createState() => _CharacterRoomViewState();
}

class _CharacterRoomViewState extends State<CharacterRoomView> {
  final TextEditingController _promptCtrl = TextEditingController();
  late final RoomTurnLedger _ledger;
  List<CharacterDef> _roster = const [];
  Set<String> _activeCast = {};
  String? _targetSpeaker;
  String _activeSpeaker = '';
  List<RoomTurn> _turns = const [];
  String _roomStatus = 'LOADING';
  String _notice = '';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _ledger = widget.ledger ?? RoomTurnLedger();
    _roster = widget.roster ?? const [];
    if (_roster.isNotEmpty) _seedCast();
    unawaited(_boot());
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_refresh());
    });
  }

  Future<void> _boot() async {
    if (widget.roster == null) {
      final registry = await CharacterRegistry.load();
      if (!mounted) return;
      setState(() {
        _roster = registry.all;
        _seedCast();
      });
    }
    await _refresh();
  }

  void _seedCast() {
    // Default cast: the first three of the roster. Registry-only
    // characters are offered too — they can hold recorded turns
    // exactly like configured ones; only live generation (the
    // Roundtable) needs configured voices and baselines.
    final ids = _roster.take(3).map((c) => c.id).toList();
    _activeCast = ids.toSet();
    _activeSpeaker = ids.isNotEmpty ? ids.first : '';
  }

  @override
  void dispose() {
    _poll?.cancel();
    _promptCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await _ledger.load();
      if (!mounted) return;
      setState(() {
        _turns = _ledger.turnsFor(widget.roomId);
        _roomStatus = 'LIVE \u2022 ${_turns.length} TURNS';
      });
    } catch (_) {
      if (mounted) setState(() => _roomStatus = 'RECONNECTING');
    }
  }

  void _showNotice(String text) {
    if (!mounted) return;
    setState(() => _notice = text);
  }

  Future<void> _sendUserTurn() async {
    final text = _promptCtrl.text.trim();
    if (text.isEmpty) return;
    try {
      await _ledger.addTurn(
        roomId: widget.roomId,
        speakerName: 'Richard',
        speakerRole: 'USER',
        targetSpeaker: _targetSpeaker,
        content: text,
      );
      _promptCtrl.clear();
      _showNotice('');
      await _refresh();
    } catch (e) {
      _showNotice('Turn not recorded: $e');
    }
  }

  Future<void> _dispatchCharacterReply() async {
    final draft = _promptCtrl.text.trim();
    if (draft.isEmpty) {
      _showNotice('Type the character\u2019s line first — nothing is '
          'posted on an empty draft.');
      return;
    }
    final lastTurn = _turns.isNotEmpty ? _turns.last : null;
    final lastSpeaker =
        lastTurn?.speakerName ?? 'Richard';
    final nextRound = (lastTurn?.roundIndex ?? 0) + 1;
    try {
      await _ledger.addTurn(
        roomId: widget.roomId,
        speakerName: _activeSpeaker,
        speakerRole: 'CHARACTER',
        targetSpeaker: lastSpeaker,
        replyToTurnId: lastTurn?.id,
        roundIndex: nextRound,
        content: draft,
      );
      _promptCtrl.clear();
      _showNotice('');
      await _refresh();
    } catch (e) {
      _showNotice('Turn not recorded: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeDefs = _roster.where((c) => _activeCast.contains(c.id));
    return Scaffold(
      appBar: AppBar(title: const Text('Character Room')),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Obsidian.panel,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: Obsidian.gold.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('ROOM: ${widget.roomId}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(_roomStatus),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Recorded turns only — nothing here generates a reply. '
              'Live character turns happen in the Roundtable.',
              style: TextStyle(fontSize: 12, color: Obsidian.muted),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final persona in _roster)
                  FilterChip(
                    label: Text(persona.displayName),
                    selected: _activeCast.contains(persona.id),
                    onSelected: (selected) {
                      setState(() {
                        if (selected) {
                          _activeCast.add(persona.id);
                          _activeSpeaker = persona.id;
                        } else if (_activeCast.length > 1) {
                          _activeCast.remove(persona.id);
                          if (_activeSpeaker == persona.id) {
                            _activeSpeaker = _activeCast.first;
                          }
                          if (_targetSpeaker == persona.id) {
                            _targetSpeaker = null;
                          }
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                DropdownButton<String?>(
                  value: _targetSpeaker,
                  hint: const Text('OPEN FLOOR'),
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('OPEN FLOOR')),
                    for (final p in activeDefs)
                      DropdownMenuItem<String?>(
                          value: p.id, child: Text('TO ${p.displayName}')),
                  ],
                  onChanged: (v) => setState(() => _targetSpeaker = v),
                ),
                const SizedBox(width: 12),
                DropdownButton<String>(
                  value: _activeSpeaker.isEmpty ? null : _activeSpeaker,
                  hint: const Text('SPEAKER'),
                  items: [
                    for (final p in activeDefs)
                      DropdownMenuItem<String>(
                          value: p.id,
                          child: Text('SPEAKER: ${p.displayName}')),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _activeSpeaker = v);
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _turns.isEmpty
                  ? const Center(
                      child: Text(
                        'No turns recorded in this room yet.',
                        style:
                            TextStyle(fontSize: 13, color: Obsidian.muted),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _turns.length,
                      itemBuilder: (_, i) {
                        final t = _turns[i];
                        final header = t.targetSpeaker != null
                            ? '${t.speakerName} [${t.speakerRole}] -> '
                                '${t.targetSpeaker}'
                                '${t.replyToTurnId != null ? ' (re #${t.replyToTurnId})' : ''}'
                            : '${t.speakerName} [${t.speakerRole}]'
                                '${t.replyToTurnId != null ? ' (re #${t.replyToTurnId})' : ''}';
                        return Card(
                          color: Obsidian.panel,
                          child: ListTile(
                            title: Text(header,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600)),
                            subtitle: Text(t.content),
                            trailing: Text(t.modelTier),
                          ),
                        );
                      },
                    ),
            ),
            if (_notice.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_notice,
                    style: const TextStyle(color: Obsidian.red)),
              ),
            TextField(
              controller: _promptCtrl,
              decoration: const InputDecoration(
                hintText: 'Speak to the room or enter character reply...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _sendUserTurn,
                    child: const Text('SEND USER TURN'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed:
                        _activeSpeaker.isEmpty ? null : _dispatchCharacterReply,
                    child: const Text('CHARACTER REPLY'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
