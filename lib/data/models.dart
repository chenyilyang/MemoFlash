/// Anki-compatible data model.
///
/// Column names follow Anki's SQLite schema (`collection.anki2`):
/// notes(id, guid, mid, mod, usn, tags, flds),
/// cards(id, nid, did, ord, mod, usn, type, queue, due, ivl, factor,
///   reps, lapses, left, odue, odid, flags, data),
/// revlog(id, cid, usn, ease, ivl, lastIvl, factor, time, type),
/// graves(oid, type, usn).
///
/// Deviations from desktop Anki, deliberate and documented:
/// - Decks live in a `decks` table here instead of the `col` JSON blob,
///   so deck CRUD is a plain table operation. Task 3 maps Anki's `col`
///   decks into this table on import.
/// - Cards carry nullable FSRS memory state (`stability`, `difficulty`)
///   per controller ruling R1; desktop Anki stores FSRS state in its own
///   columns, and these two fields are the phase-1 contract Task 5 uses.
/// - Cards carry NO `left` (remaining learning steps, ruling R10:
///   imported mid-learning cards restart their learning steps),
///   `odue`/`odid` (filtered-deck originals), `flags`, or `data`.
///   In particular `cards.data` — where desktop Anki keeps FSRS
///   memory state — is deliberately NOT imported: phase 1 re-derives
///   FSRS state from revlog (Task 5 migration), so `data` is out of
///   scope here.
/// - `copyWith` on every model uses `?? this.<field>`: passing null
///   keeps the old value, it never clears a field. Nullable fields
///   (notably [Card.stability]/[Card.difficulty]) therefore cannot
///   be reset to null through `copyWith`; construct a fresh value
///   instead.
library;

import 'dart:convert';

/// Field separator inside a note's `flds` string (Anki unit separator).
const String fieldSeparator = '\x1f';

/// A note: one set of fields rendered by a note type's templates.
class Note {
  Note({
    this.id,
    this.guid = '',
    this.mid = 0,
    this.flds = '',
    this.tags = '',
    this.mod = 0,
    this.usn = 0,
  });

  final int? id;
  final String guid;
  final int mid;
  final String flds;
  final String tags;
  final int mod;
  final int usn;

  /// Fields split on the Anki unit separator.
  List<String> get fields => flds.split(fieldSeparator);

  /// Tags split on spaces (Anki stores tags space-separated).
  List<String> get tagsList =>
      tags.split(' ').where((t) => t.isNotEmpty).toList();

  Note copyWith({
    int? id,
    String? guid,
    int? mid,
    String? flds,
    String? tags,
    int? mod,
    int? usn,
  }) {
    return Note(
      id: id ?? this.id,
      guid: guid ?? this.guid,
      mid: mid ?? this.mid,
      flds: flds ?? this.flds,
      tags: tags ?? this.tags,
      mod: mod ?? this.mod,
      usn: usn ?? this.usn,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'guid': guid,
        'mid': mid,
        'mod': mod,
        'usn': usn,
        'tags': tags,
        'flds': flds,
      };

  factory Note.fromMap(Map<String, Object?> map) => Note(
        id: map['id'] as int?,
        guid: map['guid'] as String? ?? '',
        mid: map['mid'] as int? ?? 0,
        mod: map['mod'] as int? ?? 0,
        usn: map['usn'] as int? ?? 0,
        tags: map['tags'] as String? ?? '',
        flds: map['flds'] as String? ?? '',
      );
}

/// A note type (model): question/answer formats and styling.
/// The brief pins one qfmt/afmt/css triple per type; multi-template
/// types are represented by one NoteType per template in phase 1
/// (Task 3's convention: row id = model id * 1000 + template index).
/// [fieldNames] is Task 3's extension: the model's field-name list,
/// stored as a JSON column, because Task 6's template rendering
/// needs field names to substitute `{{Field}}` placeholders and the
/// `.apkg` is the only place they exist at import time.
class NoteType {
  NoteType({
    this.id,
    this.name = '',
    this.qfmt = '',
    this.afmt = '',
    this.css = '',
    this.fieldNames = const [],
  });

  final int? id;
  final String name;
  final String qfmt;
  final String afmt;
  final String css;
  final List<String> fieldNames;

  NoteType copyWith({
    int? id,
    String? name,
    String? qfmt,
    String? afmt,
    String? css,
    List<String>? fieldNames,
  }) {
    return NoteType(
      id: id ?? this.id,
      name: name ?? this.name,
      qfmt: qfmt ?? this.qfmt,
      afmt: afmt ?? this.afmt,
      css: css ?? this.css,
      fieldNames: fieldNames ?? this.fieldNames,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'qfmt': qfmt,
        'afmt': afmt,
        'css': css,
        'flds': _encodeFieldNames(fieldNames),
      };

  factory NoteType.fromMap(Map<String, Object?> map) => NoteType(
        id: map['id'] as int?,
        name: map['name'] as String? ?? '',
        qfmt: map['qfmt'] as String? ?? '',
        afmt: map['afmt'] as String? ?? '',
        css: map['css'] as String? ?? '',
        fieldNames: _decodeFieldNames(map['flds']),
      );

  static String _encodeFieldNames(List<String> names) {
    final buffer = StringBuffer('[');
    for (var i = 0; i < names.length; i++) {
      if (i > 0) buffer.write(',');
      buffer.write(jsonEncode(names[i]));
    }
    buffer.write(']');
    return buffer.toString();
  }

  static List<String> _decodeFieldNames(Object? value) {
    if (value is! String || value.isEmpty) return [];
    final decoded = jsonDecode(value);
    if (decoded is! List) return [];
    return decoded.whereType<String>().toList();
  }
}

/// A card: one note rendered through one template.
///
/// Anki card `type`/`queue` codes: 0 new, 1 learning, 2 review,
/// 3 relearning. `ord` is the template index within the note type.
class Card {
  const Card({
    this.id,
    this.nid = 0,
    this.did = 0,
    this.ord = 0,
    this.due = 0,
    this.ivl = 0,
    this.factor = 0,
    this.reps = 0,
    this.lapses = 0,
    this.type = 0,
    this.queue = 0,
    this.mod = 0,
    this.usn = 0,
    this.stability,
    this.difficulty,
  });

  final int? id;
  final int nid;
  final int did;
  final int ord;
  final int due;
  final int ivl;
  final int factor;
  final int reps;
  final int lapses;
  final int type;
  final int queue;
  final int mod;
  final int usn;

  /// FSRS memory state (ruling R1). Null until the card has an
  /// FSRS-derived state (legacy cards start null; Task 5 migrates them).
  final double? stability;
  final double? difficulty;

  /// Template index within the note type — identical to `ord`.
  int get templateIndex => ord;

  Card copyWith({
    int? id,
    int? nid,
    int? did,
    int? ord,
    int? due,
    int? ivl,
    int? factor,
    int? reps,
    int? lapses,
    int? type,
    int? queue,
    int? mod,
    int? usn,
    double? stability,
    double? difficulty,
  }) {
    return Card(
      id: id ?? this.id,
      nid: nid ?? this.nid,
      did: did ?? this.did,
      ord: ord ?? this.ord,
      due: due ?? this.due,
      ivl: ivl ?? this.ivl,
      factor: factor ?? this.factor,
      reps: reps ?? this.reps,
      lapses: lapses ?? this.lapses,
      type: type ?? this.type,
      queue: queue ?? this.queue,
      mod: mod ?? this.mod,
      usn: usn ?? this.usn,
      stability: stability ?? this.stability,
      difficulty: difficulty ?? this.difficulty,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'nid': nid,
        'did': did,
        'ord': ord,
        'mod': mod,
        'usn': usn,
        'type': type,
        'queue': queue,
        'due': due,
        'ivl': ivl,
        'factor': factor,
        'reps': reps,
        'lapses': lapses,
        'stability': stability,
        'difficulty': difficulty,
      };

  factory Card.fromMap(Map<String, Object?> map) => Card(
        id: map['id'] as int?,
        nid: map['nid'] as int? ?? 0,
        did: map['did'] as int? ?? 0,
        ord: map['ord'] as int? ?? 0,
        mod: map['mod'] as int? ?? 0,
        usn: map['usn'] as int? ?? 0,
        type: map['type'] as int? ?? 0,
        queue: map['queue'] as int? ?? 0,
        due: map['due'] as int? ?? 0,
        ivl: map['ivl'] as int? ?? 0,
        factor: map['factor'] as int? ?? 0,
        reps: map['reps'] as int? ?? 0,
        lapses: map['lapses'] as int? ?? 0,
        stability: (map['stability'] as num?)?.toDouble(),
        difficulty: (map['difficulty'] as num?)?.toDouble(),
      );
}

/// Whether [card] belongs in a review session opening now.
/// Shared by the review session queue and deck progress counts,
/// so the two can never drift apart (final-review fix: the rule
/// used to live in both files).
///
/// Type-aware, because Anki stores dues in two units: new cards
/// are always due (no daily-limit scope in phase 1); review cards
/// carry Anki day numbers (days since their collection's
/// creation); learning and relearning cards carry epoch seconds.
/// Unknown types are shown rather than hidden.
///
/// [todayAnkiDay] is days since THE CARD'S OWN collection's
/// creation (per-deck `crt_<deckId>` meta, falling back to the
/// global `crt`); passing a foreign collection's day number here
/// mis-schedules the card. [nowSeconds] is epoch seconds.
bool isCardDue(Card card, int todayAnkiDay, int nowSeconds) {
  switch (card.type) {
    case 0:
      return true;
    case 2:
      return card.due <= todayAnkiDay;
    case 1:
    case 3:
      return card.due <= nowSeconds;
    default:
      return true;
  }
}

/// One review log entry: a single grading event on a card.
class Revlog {
  Revlog({
    this.id,
    this.cid = 0,
    this.usn = 0,
    this.ease = 0,
    this.ivl = 0,
    this.lastIvl = 0,
    this.factor = 0,
    this.time = 0,
    this.type = 0,
  });

  final int? id;
  final int cid;
  final int usn;
  final int ease;
  final int ivl;
  final int lastIvl;
  final int factor;
  final int time;
  final int type;

  Revlog copyWith({
    int? id,
    int? cid,
    int? usn,
    int? ease,
    int? ivl,
    int? lastIvl,
    int? factor,
    int? time,
    int? type,
  }) {
    return Revlog(
      id: id ?? this.id,
      cid: cid ?? this.cid,
      usn: usn ?? this.usn,
      ease: ease ?? this.ease,
      ivl: ivl ?? this.ivl,
      lastIvl: lastIvl ?? this.lastIvl,
      factor: factor ?? this.factor,
      time: time ?? this.time,
      type: type ?? this.type,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'cid': cid,
        'usn': usn,
        'ease': ease,
        'ivl': ivl,
        'lastIvl': lastIvl,
        'factor': factor,
        'time': time,
        'type': type,
      };

  factory Revlog.fromMap(Map<String, Object?> map) => Revlog(
        id: map['id'] as int?,
        cid: map['cid'] as int? ?? 0,
        usn: map['usn'] as int? ?? 0,
        ease: map['ease'] as int? ?? 0,
        ivl: map['ivl'] as int? ?? 0,
        lastIvl: map['lastIvl'] as int? ?? 0,
        factor: map['factor'] as int? ?? 0,
        time: map['time'] as int? ?? 0,
        type: map['type'] as int? ?? 0,
      );
}

/// A tombstone for a deleted note, card, or deck, used by sync to propagate
/// deletions. `type`: 0 note, 1 card, 2 deck (Anki graves convention).
class Grave {
  Grave({required this.oid, this.type = 0, this.usn = 0});

  final int oid;
  final int type;
  final int usn;

  Map<String, Object?> toMap() => {
        'oid': oid,
        'type': type,
        'usn': usn,
      };

  factory Grave.fromMap(Map<String, Object?> map) => Grave(
        oid: map['oid'] as int? ?? 0,
        type: map['type'] as int? ?? 0,
        usn: map['usn'] as int? ?? 0,
      );
}

/// A deck. Anki stores decks in the `col` JSON blob; phase 1 uses a
/// plain table (see the file doc comment) and Task 3 maps on import.
/// [configId] is the Deck→DeckConfig link (ruling R9b, Task 5):
/// null means the default config (Anki defaults on [DeckConfig]).
class Deck {
  Deck({this.id, this.name = '', this.configId});

  final int? id;
  final String name;
  final int? configId;

  Deck copyWith({int? id, String? name, int? configId}) {
    return Deck(
      id: id ?? this.id,
      name: name ?? this.name,
      configId: configId ?? this.configId,
    );
  }

  Map<String, Object?> toMap() =>
      {'id': id, 'name': name, 'config_id': configId};

  factory Deck.fromMap(Map<String, Object?> map) => Deck(
        id: map['id'] as int?,
        name: map['name'] as String? ?? '',
        configId: map['config_id'] as int?,
      );
}

/// Deck options (Anki `dconf`). Phase 1 carries only the subset
/// needed for grading previews (design decision): learning steps,
/// graduating interval, lapse relearning steps — all with Anki
/// defaults. Added by Task 5 (ruling R9b); Task 2 stored the name
/// only. Steps are minute lists; the graduating interval is days.
class DeckConfig {
  const DeckConfig({
    this.id,
    this.name = '',
    this.learningSteps = const [
      Duration(minutes: 1),
      Duration(minutes: 10),
    ],
    this.graduatingInterval = const Duration(days: 1),
    this.lapseRelearningSteps = const [Duration(minutes: 10)],
  });

  final int? id;
  final String name;
  final List<Duration> learningSteps;
  final Duration graduatingInterval;
  final List<Duration> lapseRelearningSteps;

  DeckConfig copyWith({
    int? id,
    String? name,
    List<Duration>? learningSteps,
    Duration? graduatingInterval,
    List<Duration>? lapseRelearningSteps,
  }) {
    return DeckConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      learningSteps: learningSteps ?? this.learningSteps,
      graduatingInterval: graduatingInterval ?? this.graduatingInterval,
      lapseRelearningSteps: lapseRelearningSteps ?? this.lapseRelearningSteps,
    );
  }

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'lsteps': _encodeSteps(learningSteps),
        'gradIvl': graduatingInterval.inDays,
        'rlsteps': _encodeSteps(lapseRelearningSteps),
      };

  factory DeckConfig.fromMap(Map<String, Object?> map) => DeckConfig(
        id: map['id'] as int?,
        name: map['name'] as String? ?? '',
        learningSteps: _decodeSteps(map['lsteps'], const [
          Duration(minutes: 1),
          Duration(minutes: 10),
        ]),
        graduatingInterval:
            Duration(days: (map['gradIvl'] as num?)?.toInt() ?? 1),
        lapseRelearningSteps: _decodeSteps(
            map['rlsteps'], const [Duration(minutes: 10)]),
      );

  static String _encodeSteps(List<Duration> steps) =>
      '[${steps.map((s) => s.inMinutes).join(',')}]';

  static List<Duration> _decodeSteps(Object? value, List<Duration> fallback) {
    if (value is! String || value.isEmpty) return fallback;
    try {
      final decoded = jsonDecode(value);
      if (decoded is! List) return fallback;
      final minutes = decoded
          .whereType<num>()
          .map((n) => n.toInt())
          .where((m) => m > 0)
          .toList();
      return minutes.isEmpty
          ? fallback
          : minutes.map((m) => Duration(minutes: m)).toList();
    } catch (_) {
      return fallback;
    }
  }
}
