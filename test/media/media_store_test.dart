import 'dart:async';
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

  test('healthUri responds 200 for GET/HEAD without counting misses and disables keep-alive',
      () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-health-');
    try {
      await File('${dir.path}/pic.png').writeAsBytes([1, 2, 3]);
      final store = MediaStore(directory: dir);
      final server = LocalMediaServer(store);
      await server.start();
      try {
        final client = HttpClient();
        try {
          final getReq = await client.getUrl(server.healthUri!);
          final getRes = await getReq.close();
          expect(getRes.statusCode, HttpStatus.ok);
          expect(getRes.headers.value(HttpHeaders.connectionHeader), 'close');
          expect(
            getRes.headers.value(HttpHeaders.cacheControlHeader),
            'no-store',
          );
          final body = await getRes.fold<List<int>>(
              [], (prev, chunk) => prev..addAll(chunk));
          expect(String.fromCharCodes(body), 'ok');

          final headReq = await client.headUrl(server.healthUri!);
          final headRes = await headReq.close();
          expect(headRes.statusCode, HttpStatus.ok);
          await headRes.drain<void>();

          final imgReq = await client.getUrl(server.uriFor('pic.png')!);
          final imgRes = await imgReq.close();
          expect(imgRes.statusCode, HttpStatus.ok);
          expect(imgRes.headers.value(HttpHeaders.connectionHeader), 'close');
          expect(
            imgRes.headers.value(HttpHeaders.cacheControlHeader),
            'no-store',
          );
          await imgRes.drain<void>();
          expect(store.missingCounts.total, 0);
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

  test('checkHealth reflects running, stopped, and failing probes', () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-probe-');
    try {
      final store = MediaStore(directory: dir);
      var probeHealthy = true;
      final server = LocalMediaServer(
        store,
        healthProbe: (_) async => probeHealthy,
      );
      expect(await server.checkHealth(), isFalse);
      await server.start();
      try {
        expect(await server.checkHealth(), isTrue);
        probeHealthy = false;
        expect(await server.checkHealth(), isFalse);
      } finally {
        await server.stop();
      }
      expect(await server.checkHealth(), isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('ensureRunning keeps healthy port, restarts unhealthy/stopped, and forceRestart rotates port',
      () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-ensure-');
    try {
      await File('${dir.path}/pic.png').writeAsBytes([7, 8, 9]);
      final store = MediaStore(directory: dir);
      var probeHealthy = true;
      final server = LocalMediaServer(
        store,
        healthProbe: (_) async => probeHealthy,
      );
      await server.start();
      try {
        final firstPort = server.baseUri.port;
        expect(await server.ensureRunning(), isFalse);
        expect(server.baseUri.port, firstPort);

        // Unhealthy socket restarts onto a fresh port serving media.
        probeHealthy = false;
        expect(await server.ensureRunning(), isTrue);
        final secondPort = server.baseUri.port;
        expect(secondPort, isNot(firstPort));

        probeHealthy = true;
        expect(await server.ensureRunning(forceRestart: true), isTrue);
        final thirdPort = server.baseUri.port;
        expect(thirdPort, isNot(secondPort));

        // Stopped server is started back up by ensureRunning.
        await server.stop();
        expect(server.isRunning, isFalse);
        expect(await server.ensureRunning(), isTrue);
        expect(server.isRunning, isTrue);

        final client = HttpClient();
        try {
          final res = await client
              .getUrl(server.uriFor('pic.png')!)
              .then((req) => req.close());
          expect(res.statusCode, HttpStatus.ok);
          final bytes = await res.fold<List<int>>(
              [], (prev, chunk) => prev..addAll(chunk));
          expect(bytes, [7, 8, 9]);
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

  test('concurrent stop prevents ensureRunning from reviving a stopped server',
      () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-stop-race-');
    try {
      final store = MediaStore(directory: dir);
      final probeGate = Completer<bool>();
      final server = LocalMediaServer(
        store,
        healthProbe: (_) => probeGate.future,
      );
      await server.start();
      final ensureFuture = server.ensureRunning();
      await server.stop();
      probeGate.complete(false);
      expect(await ensureFuture, isFalse);
      expect(server.isRunning, isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('mediaMap scopes resolution to blobs and blocks flat fallback and traversal',
      () async {
    final dir = await Directory.systemTemp.createTemp('memojourney-map-');
    try {
      await File('${dir.path}/flat.mp3').writeAsBytes([1, 1]);
      await File('${dir.path}/secret.mp3').writeAsBytes([9, 9]);
      final blobFile = File('${dir.path}/_blobs/ab/ab12.mp3');
      await blobFile.parent.create(recursive: true);
      await blobFile.writeAsBytes([2, 3, 4]);
      final fontFile = File('${dir.path}/_blobs/cd/cd34.otf');
      await fontFile.parent.create(recursive: true);
      await fontFile.writeAsBytes([5, 6]);

      expect(
        () => MediaStore(files: {'a.mp3'}, mediaMap: {'a.mp3': 'b.mp3'}),
        throwsA(isA<ArgumentError>()),
      );

      final store = MediaStore(
        directory: dir,
        mediaMap: {
          'hello.mp3': '_blobs/ab/ab12.mp3',
          'font.otf': '_blobs/cd/cd34.otf',
          'escape.mp3': '../secret.mp3',
          'abs.mp3': '/secret.mp3',
        },
      );

      expect(store.exists('hello.mp3'), isTrue);
      expect(await File.fromUri(store.resolve('hello.mp3')!).readAsBytes(),
          [2, 3, 4]);
      expect(store.exists('flat.mp3'), isFalse);
      expect(store.resolve('flat.mp3'), isNull);
      expect(store.exists('escape.mp3'), isFalse);
      expect(store.exists('abs.mp3'), isFalse);

      final server = LocalMediaServer(store);
      await server.start();
      try {
        final client = HttpClient();
        try {
          final audioRes = await client
              .getUrl(server.uriFor('hello.mp3')!)
              .then((req) => req.close());
          expect(audioRes.statusCode, HttpStatus.ok);
          expect(audioRes.headers.contentType?.mimeType, 'audio/mpeg');
          expect(
            await audioRes.fold<List<int>>([], (p, c) => p..addAll(c)),
            [2, 3, 4],
          );

          final fontRes = await client
              .getUrl(server.uriFor('font.otf')!)
              .then((req) => req.close());
          expect(fontRes.statusCode, HttpStatus.ok);
          expect(fontRes.headers.contentType?.mimeType, 'font/otf');
          await fontRes.drain<void>();

          final flatRes = await client
              .getUrl(server.uriFor('flat.mp3')!)
              .then((req) => req.close());
          expect(flatRes.statusCode, HttpStatus.notFound);
          await flatRes.drain<void>();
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
}
