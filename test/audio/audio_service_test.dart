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
}
