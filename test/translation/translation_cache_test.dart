import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:memojourney/translation/translation_cache.dart';

void main() {
  void runContractTests(
    String name,
    Future<TranslationCacheStore> Function() createStore,
  ) {
    group(name, () {
      test('miss returns null and put/get returns cached translation', () async {
        final cache = await createStore();
        addTearDown(cache.close);

        expect(
          await cache.get(
            sentence: 'Hello world.',
            source: TranslateLanguage.english,
            target: TranslateLanguage.chinese,
          ),
          isNull,
        );

        await cache.put(
          sentence: 'Hello world.',
          source: TranslateLanguage.english,
          target: TranslateLanguage.chinese,
          translatedText: '你好，世界。',
        );

        expect(
          await cache.get(
            sentence: 'Hello world.',
            source: TranslateLanguage.english,
            target: TranslateLanguage.chinese,
          ),
          '你好，世界。',
        );
      });

      test('isolates by target and source language', () async {
        final cache = await createStore();
        addTearDown(cache.close);

        await cache.put(
          sentence: 'Bonjour',
          source: TranslateLanguage.french,
          target: TranslateLanguage.chinese,
          translatedText: '你好',
        );

        expect(
          await cache.get(
            sentence: 'Bonjour',
            source: TranslateLanguage.french,
            target: TranslateLanguage.english,
          ),
          isNull,
        );
        expect(
          await cache.get(
            sentence: 'Bonjour',
            source: TranslateLanguage.english,
            target: TranslateLanguage.chinese,
          ),
          isNull,
        );
      });

      test('upsert overwrites existing entry cleanly', () async {
        final cache = await createStore();
        addTearDown(cache.close);

        await cache.put(
          sentence: 'Test',
          source: TranslateLanguage.english,
          target: TranslateLanguage.chinese,
          translatedText: '旧译文',
        );
        await cache.put(
          sentence: 'Test',
          source: TranslateLanguage.english,
          target: TranslateLanguage.chinese,
          translatedText: '新译文',
        );

        expect(
          await cache.get(
            sentence: 'Test',
            source: TranslateLanguage.english,
            target: TranslateLanguage.chinese,
          ),
          '新译文',
        );
      });
    });
  }

  runContractTests(
    'InMemoryTranslationCache',
    () async => InMemoryTranslationCache(),
  );

  runContractTests(
    'SqliteTranslationCache',
    () async {
      final dir = await Directory.systemTemp.createTemp('memo-tcache-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      return SqliteTranslationCache.open('${dir.path}/translation_cache.db');
    },
  );

  test('SqliteTranslationCache persists across close and reopen', () async {
    final dir = await Directory.systemTemp.createTemp('memo-tcache-persist-');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final path = '${dir.path}/translation_cache.db';

    final first = SqliteTranslationCache.open(path);
    await first.put(
      sentence: 'Good morning.',
      source: TranslateLanguage.english,
      target: TranslateLanguage.chinese,
      translatedText: '早上好。',
    );
    await first.close();

    final second = SqliteTranslationCache.open(path);
    addTearDown(second.close);
    expect(
      await second.get(
        sentence: 'Good morning.',
        source: TranslateLanguage.english,
        target: TranslateLanguage.chinese,
      ),
      '早上好。',
    );
  });
}
