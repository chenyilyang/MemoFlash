import 'dart:io';

import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:sqlite3/sqlite3.dart';

/// Local cache for translated sentences, keyed by
/// `(sentence, sourceLang, targetLang)`. Never writes to card fields or
/// Anki's `collection.db`.
abstract class TranslationCacheStore {
  Future<String?> get({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
  });

  Future<void> put({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
    required String translatedText,
  });

  Future<void> close();
}

/// In-memory cache implementation for unit/widget tests.
class InMemoryTranslationCache implements TranslationCacheStore {
  final Map<String, String> _entries = <String, String>{};

  static String _key(
    String sentence,
    TranslateLanguage source,
    TranslateLanguage target,
  ) =>
      '${source.bcpCode}\x00${target.bcpCode}\x00$sentence';

  @override
  Future<String?> get({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
  }) async =>
      _entries[_key(sentence, source, target)];

  @override
  Future<void> put({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
    required String translatedText,
  }) async {
    _entries[_key(sentence, source, target)] = translatedText;
  }

  @override
  Future<void> close() async {}
}

/// Persistent SQLite translation cache stored in its own local database file.
class SqliteTranslationCache implements TranslationCacheStore {
  SqliteTranslationCache._(this._db);

  factory SqliteTranslationCache.open(String path) {
    final parent = File(path).parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    final db = sqlite3.open(path);
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS sentence_translations (
          source_lang TEXT NOT NULL,
          target_lang TEXT NOT NULL,
          sentence TEXT NOT NULL,
          translated_text TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (source_lang, target_lang, sentence)
        )
      ''');
    } catch (_) {
      db.close();
      rethrow;
    }
    return SqliteTranslationCache._(db);
  }

  final Database _db;
  bool _closed = false;

  @override
  Future<String?> get({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
  }) async {
    if (_closed) return null;
    final rows = _db.select(
      'SELECT translated_text FROM sentence_translations '
      'WHERE source_lang = ? AND target_lang = ? AND sentence = ? LIMIT 1',
      [source.bcpCode, target.bcpCode, sentence],
    );
    if (rows.isEmpty) return null;
    return rows.first['translated_text'] as String?;
  }

  @override
  Future<void> put({
    required String sentence,
    required TranslateLanguage source,
    required TranslateLanguage target,
    required String translatedText,
  }) async {
    if (_closed) return;
    _db.execute(
      'INSERT OR REPLACE INTO sentence_translations '
      '(source_lang, target_lang, sentence, translated_text, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      [
        source.bcpCode,
        target.bcpCode,
        sentence,
        translatedText,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
  }

  @override
  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      _db.close();
    }
  }
}
