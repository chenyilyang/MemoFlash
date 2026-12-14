import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/audio/audio_service.dart';
import 'package:memojourney/data/anki_database.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/features/review/review_page.dart';
import 'package:memojourney/media/media_store.dart';

/// Records play requests instead of producing sound: unit tests
/// run with no audio device, and real playback is covered by the
/// production backend (AudioplayersBackend) on device.
class FakePlayer implements AudioPlayerBackend {
  final List<Uri> played = [];
  final List<Uri> playedAndWaited = [];
  bool stopped = false;

  @override
  Future<void> play(Uri uri) async {
    played.add(uri);
  }

  @override
  Future<void> playAndWait(Uri uri) async {
    played.add(uri);
    playedAndWaited.add(uri);
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  test('missing track is reported, not played', () async {
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(
      store: store,
      files: const {Track.example: 'example.mp3'},
      player: player,
    );
    expect(await service.play(Track.example), isFalse);
    expect(player.played, isEmpty);
    expect(service.missingCounts.example, 1);
  });

  test('present track plays through the backend', () async {
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(
      store: store,
      files: const {Track.word: 'word.mp3'},
      player: player,
    );
    expect(await service.play(Track.word), isTrue);
    expect(player.played, hasLength(1));
    expect(service.missingCounts.total, 0);
  });

  test('unbound track plays nothing and counts nothing', () async {
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(store: store, player: player);
    expect(await service.play(Track.meaning), isFalse);
    expect(player.played, isEmpty);
    expect(service.missingCounts.total, 0);
  });

  test('mute suppresses autoplay', () async {
    final settings = AudioSettings(autoplayWord: true, muted: true);
    expect(settings.shouldAutoplay(Track.word), isFalse);
  });

  test('autoplay follows the word/example switches when not muted',
      () async {
    const settings = AudioSettings(
      autoplayWord: true,
      autoplayExample: false,
    );
    expect(settings.shouldAutoplay(Track.word), isTrue);
    expect(settings.shouldAutoplay(Track.example), isFalse);
    // Meaning has no autoplay switch in the brief: never autoplays.
    expect(settings.shouldAutoplay(Track.meaning), isFalse);
  });

  test('maybeAutoplay plays only when the settings allow it', () async {
    final store = MediaStore(files: {'word.mp3', 'example.mp3'});
    final player = FakePlayer();
    final service = AudioService(
      store: store,
      files: const {Track.word: 'word.mp3', Track.example: 'example.mp3'},
      settings: const AudioSettings(
        autoplayWord: true,
        autoplayExample: false,
      ),
      player: player,
    );
    expect(await service.maybeAutoplay(Track.word), isTrue);
    expect(await service.maybeAutoplay(Track.example), isFalse);
    expect(player.played, hasLength(1));
  });

  test('isAvailable probes without counting a miss', () async {
    final store = MediaStore(files: {'word.mp3'});
    final service = AudioService(
      store: store,
      files: const {Track.example: 'example.mp3'},
      player: FakePlayer(),
    );
    expect(service.isAvailable(Track.example), isFalse);
    expect(service.missingCounts.total, 0);
    expect(service.isAvailable(Track.word), isFalse);
  });

  test('playFile serves template sounds and counts misses untracked',
      () async {
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(store: store, player: player);
    expect(await service.playFile('word.mp3'), isTrue);
    expect(await service.playFile('gone.mp3'), isFalse);
    expect(player.played, hasLength(1));
    expect(service.missingCounts.total, 1);
    expect(service.missingCounts.word, 0);
    expect(service.missingCounts.example, 0);
  });

  test('playFileAndWait delegates to playAndWait and handles missing files',
      () async {
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(store: store, player: player);
    expect(await service.playFileAndWait('word.mp3'), isTrue);
    expect(await service.playFileAndWait('gone.mp3'), isFalse);
    expect(player.playedAndWaited, hasLength(1));
    expect(service.missingCounts.total, 1);
  });

  test('session bridge playAudio plays through the audio service',
      () async {
    final mediaDir = await Directory.systemTemp.createTemp('memo-audio-');
    addTearDown(() async {
      if (await mediaDir.exists()) {
        await mediaDir.delete(recursive: true);
      }
    });
    final store = MediaStore(files: {'word.mp3'});
    final player = FakePlayer();
    final service = AudioService(store: store, player: player);
    final session = ReviewSession(
      db: AnkiDatabase(InMemoryDatabaseBackend()),
      deck: Deck(id: 1, name: 'Test'),
      entries: const [],
      mediaStore: store,
      audioService: service,
    );
    addTearDown(session.close);
    final reply = await session.bridge.request(
      {'type': 'playAudio', 'src': 'word.mp3'},
    );
    expect(reply['status'], 'ok');
    expect(player.played, hasLength(1));
    // A missing template sound still acks ok (bridge never throws)
    // but plays nothing and counts the miss.
    await session.bridge.request(
      {'type': 'playAudio', 'src': 'gone.mp3'},
    );
    expect(player.played, hasLength(1));
    expect(service.missingCounts.total, 1);
  });

  test('settings store notifies and replaces settings', () {
    final store = AudioSettingsStore();
    var notified = 0;
    store.addListener(() => notified++);
    store.update(const AudioSettings(muted: true));
    expect(store.settings.muted, isTrue);
    expect(notified, 1);
    expect(store.settings.shouldAutoplay(Track.word), isFalse);
  });

  group('AudioSettingsStore persistence (BUG-04)', () {
    test('defaults when storage file does not exist or contains corrupt JSON',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-audio-persist-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/audio_settings.json');

      final missingStore = AudioSettingsStore(storageFileProvider: () async => file);
      await missingStore.load();
      expect(missingStore.isLoaded, isTrue);
      expect(missingStore.settings, const AudioSettings());

      await file.writeAsString('{not valid json');
      final corruptStore = AudioSettingsStore(storageFileProvider: () async => file);
      await corruptStore.load();
      expect(corruptStore.settings, const AudioSettings());

      await file.writeAsString('{"autoplayWord":"bad","muted":123}');
      final invalidTypesStore =
          AudioSettingsStore(storageFileProvider: () async => file);
      await invalidTypesStore.load();
      expect(invalidTypesStore.settings, const AudioSettings());
    });

    test('persists rapid updates serially and restores on new instance',
        () async {
      final dir = await Directory.systemTemp.createTemp('memo-audio-serial-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/nested/audio_settings.json');

      final store1 = AudioSettingsStore(storageFileProvider: () async => file);
      store1.update(const AudioSettings(autoplayWord: false));
      store1.update(const AudioSettings(autoplayWord: false, autoplayExample: true));
      store1.update(
        const AudioSettings(autoplayWord: false, autoplayExample: true, muted: true),
      );
      await store1.flush();

      final store2 = AudioSettingsStore(storageFileProvider: () async => file);
      await store2.load();
      expect(store2.settings.autoplayWord, isFalse);
      expect(store2.settings.autoplayExample, isTrue);
      expect(store2.settings.muted, isTrue);
    });

    test('in-flight load does not overwrite a newer user update', () async {
      final dir = await Directory.systemTemp.createTemp('memo-audio-race-');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/audio_settings.json');
      await file.writeAsString(
        '{"autoplayWord":true,"autoplayExample":false,"muted":false}',
      );

      final gate = Completer<void>();
      final store = AudioSettingsStore(
        storageFileProvider: () async {
          await gate.future;
          return file;
        },
      );
      final loading = store.load();
      store.update(const AudioSettings(autoplayWord: false, muted: true));
      gate.complete();
      await loading;
      await store.flush();

      expect(store.settings.autoplayWord, isFalse);
      expect(store.settings.muted, isTrue);
    });
  });
}
