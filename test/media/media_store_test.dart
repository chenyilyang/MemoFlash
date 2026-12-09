import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/media/media_store.dart';

void main() {
  test('missing media resolves to null and is counted', () {
    final store = MediaStore(files: {'a.mp3'});
    expect(store.resolve('missing.mp3'), isNull);
    expect(store.missingCounts.total, 1);
  });

  test('present media resolves to a uri', () {
    final store = MediaStore(files: {'a.mp3'});
    final uri = store.resolve('a.mp3');
    expect(uri, isNotNull);
    expect(uri!.scheme, 'file');
    expect(store.missingCounts.total, 0);
  });

  test('missing counts split by track, unique per filename', () {
    final store = MediaStore(files: {'a.mp3'});
    expect(store.resolve('w.mp3', MediaTrack.word), isNull);
    expect(store.resolve('w.mp3', MediaTrack.example), isNull);
    expect(store.resolve('e.mp3', MediaTrack.example), isNull);
    expect(store.resolve('u.mp3'), isNull);
    // w.mp3 is missing under two tracks but is one file.
    expect(store.missingCounts.word, 1);
    expect(store.missingCounts.example, 2);
    expect(store.missingCounts.meaning, 0);
    expect(store.missingCounts.total, 3);
    expect(store.missingFiles, {'w.mp3', 'e.mp3', 'u.mp3'});
  });

  test('repeated resolves of the same missing file do not inflate counts',
      () {
    final store = MediaStore(files: {'a.mp3'});
    store.resolve('missing.mp3', MediaTrack.word);
    store.resolve('missing.mp3', MediaTrack.word);
    store.resolve('missing.mp3');
    expect(store.missingCounts.word, 1);
    expect(store.missingCounts.total, 1);
  });

  test('exists probes without counting a miss', () {
    final store = MediaStore(files: {'a.mp3'});
    expect(store.exists('missing.mp3'), isFalse);
    expect(store.exists('a.mp3'), isTrue);
    expect(store.missingCounts.total, 0);
  });

  test('directory-backed store serves files from disk', () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-media-');
    try {
      await File('${dir.path}/pic.png').writeAsBytes([1, 2, 3]);
      final store = MediaStore(directory: dir);
      final uri = store.resolve('pic.png');
      expect(uri, isNotNull);
      expect(await File.fromUri(uri!).readAsBytes(), [1, 2, 3]);
      expect(store.resolve('nope.png', MediaTrack.meaning), isNull);
      expect(store.missingCounts.meaning, 1);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('resolve sanitizes to basename and cannot escape the directory',
      () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-media-');
    try {
      await File('${dir.path}/a.mp3').writeAsBytes([9]);
      final store = MediaStore(directory: dir);
      // Traversal that would escape resolves to the basename only.
      expect(store.resolve('../outside.mp3'), isNull);
      expect(store.resolve('sub/../a.mp3'), isNotNull);
      expect(store.missingCounts.total, 1);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('local server streams files and 404s missing ones', () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-media-');
    try {
      await File('${dir.path}/hello.mp3').writeAsBytes([4, 5, 6, 7]);
      final store = MediaStore(directory: dir);
      final server = LocalMediaServer(store);
      await server.start();
      try {
        final client = HttpClient();
        try {
          final ok = await client
              .getUrl(server.uriFor('hello.mp3')!)
              .then((req) => req.close());
          expect(ok.statusCode, HttpStatus.ok);
          final bytes = await ok.fold<List<int>>(
              [], (prev, chunk) => prev..addAll(chunk));
          expect(bytes, [4, 5, 6, 7]);
          final missing = await client
              .getUrl(server.uriFor('gone.mp3')!)
              .then((req) => req.close());
          expect(missing.statusCode, HttpStatus.notFound);
          await missing.drain();
        } finally {
          client.close();
        }
      } finally {
        await server.stop();
      }
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('constructor rejects neither or both backing modes', () {
    expect(() => MediaStore(), throwsA(isA<ArgumentError>()));
    expect(
      () => MediaStore(directory: Directory('x'), files: {'a.mp3'}),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('empty name resolves to null without recording a miss', () {
    final store = MediaStore(files: {'a.mp3'});
    expect(store.resolve(''), isNull);
    expect(store.resolve('/'), isNull);
    expect(store.missingCounts.total, 0);
  });

  test('server uriFor is null when stopped', () {
    final store = MediaStore(files: {'a.mp3'});
    final server = LocalMediaServer(store);
    expect(server.uriFor('a.mp3'), isNull);
  });

  test('server start throws for file-set stores', () async {
    final store = MediaStore(files: {'a.mp3'});
    final server = LocalMediaServer(store);
    await expectLater(server.start(), throwsA(isA<StateError>()));
  });
}
