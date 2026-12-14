import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/foundation.dart';

import '../media/media_store.dart';

/// One of the three audio tracks a card can carry: the keyword
/// (word), its meaning, and its example sentence. The approved
/// interaction shows three audio buttons (Keyword / Meaning /
/// Example) after reveal; this service plays each track
/// independently. It maps 1:1 onto Task 4's [MediaTrack] so the
/// per-track missing counts (ruling R3) are shared, not duplicated.
enum Track { word, meaning, example }

extension _TrackMedia on Track {
  MediaTrack get mediaTrack => switch (this) {
        Track.word => MediaTrack.word,
        Track.meaning => MediaTrack.meaning,
        Track.example => MediaTrack.example,
      };
}

/// Audio settings, edited under 我的→设置.
///
/// - [autoplayWord]/[autoplayExample]: autoplay the word / example
///   track when a card is shown / revealed. Meaning has no autoplay
///   switch in the brief, so it never autoplays.
/// - [muted]: gates AUTOPLAY only (see [shouldAutoplay]). A manual
///   tap on a sound button is an explicit request and still plays;
///   the brief pins only the autoplay interaction for mute.
///
/// Defaults (implementer choice, not brief-pinned): word autoplays
/// (the Anki-desktop behavior), example does not (example audio is
/// long and better on demand), not muted.
class AudioSettings {
  const AudioSettings({
    this.autoplayWord = true,
    this.autoplayExample = false,
    this.muted = false,
  });

  final bool autoplayWord;
  final bool autoplayExample;
  final bool muted;

  bool shouldAutoplay(Track track) {
    if (muted) return false;
    return switch (track) {
      Track.word => autoplayWord,
      Track.example => autoplayExample,
      Track.meaning => false,
    };
  }

  AudioSettings copyWith({
    bool? autoplayWord,
    bool? autoplayExample,
    bool? muted,
  }) {
    return AudioSettings(
      autoplayWord: autoplayWord ?? this.autoplayWord,
      autoplayExample: autoplayExample ?? this.autoplayExample,
      muted: muted ?? this.muted,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AudioSettings &&
      other.autoplayWord == autoplayWord &&
      other.autoplayExample == autoplayExample &&
      other.muted == muted;

  @override
  int get hashCode => Object.hash(autoplayWord, autoplayExample, muted);
}

/// Holds the app's live audio settings. The service reads
/// [settings] on every call, so a change made in the settings page
/// applies to the next playback without rebuilding the session.
///
/// When [storageFileProvider] is supplied, settings are persisted to a JSON
/// file atomically and loaded idempotently via [load]. Without a file provider,
/// the store remains purely in-memory for tests.
class AudioSettingsStore extends ChangeNotifier {
  AudioSettingsStore({
    AudioSettings initial = const AudioSettings(),
    Future<File> Function()? storageFileProvider,
  })  : _settings = initial,
        // ignore: prefer_initializing_formals
        _storageFileProvider = storageFileProvider;

  final Future<File> Function()? _storageFileProvider;
  AudioSettings _settings;
  bool _loaded = false;
  Future<void>? _loadFuture;
  int _version = 0;
  Future<void> _persistQueue = Future<void>.value();

  AudioSettings get settings => _settings;

  /// Whether [load] (or an explicit [update]) has completed.
  bool get isLoaded => _loaded;

  /// Waits for all pending disk writes to finish.
  Future<void> flush() => _persistQueue;

  /// Loads persisted audio settings from disk if available (idempotent).
  /// Falls back to defaults when no file exists or its contents are corrupt.
  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _doLoad();
  }

  Future<void> _doLoad() async {
    final startVersion = _version;
    try {
      final provider = _storageFileProvider;
      if (provider != null) {
        final file = await provider();
        if (await file.exists()) {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map<String, Object?> && _version == startVersion) {
            final autoplayWord = decoded['autoplayWord'];
            final autoplayExample = decoded['autoplayExample'];
            final muted = decoded['muted'];
            final updated = _settings.copyWith(
              autoplayWord: autoplayWord is bool ? autoplayWord : null,
              autoplayExample: autoplayExample is bool ? autoplayExample : null,
              muted: muted is bool ? muted : null,
            );
            if (updated != _settings) {
              _settings = updated;
              notifyListeners();
            }
          }
        }
      }
    } catch (_) {
      // Corrupt or inaccessible settings file falls back to defaults.
    } finally {
      _loaded = true;
      _loadFuture = null;
    }
  }

  void update(AudioSettings settings) {
    _version++;
    _loaded = true;
    final changed = settings != _settings;
    if (changed) {
      _settings = settings;
      notifyListeners();
    }
    _schedulePersist(settings);
  }

  void _schedulePersist(AudioSettings snapshot) {
    final provider = _storageFileProvider;
    if (provider == null) return;
    _persistQueue = _persistQueue.catchError((Object _) {}).then((_) async {
      try {
        final file = await provider();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'autoplayWord': snapshot.autoplayWord,
            'autoplayExample': snapshot.autoplayExample,
            'muted': snapshot.muted,
          }),
          flush: true,
        );
        await tmp.rename(file.path);
      } catch (_) {
        // Persistence failure never breaks the in-memory session.
      }
    });
  }
}

/// Playback backend seam. Production uses [AudioplayersBackend]
/// (real on-device playback); tests inject a fake. Unit tests run
/// with no audio device, so they must never touch the real player.
abstract class AudioPlayerBackend {
  Future<void> play(Uri uri);

  /// Plays [uri] and waits until playback completes or is interrupted
  /// (stopped/paused/disposed). Defaults to [play] for test fakes.
  Future<void> playAndWait(Uri uri) => play(uri);

  Future<void> stop();

  /// Releases player resources. No-op by default; the real backend
  /// disposes its lazily created player.
  Future<void> dispose() async {}
}

/// Real playback via package:audioplayers. File URIs (the
/// directory-mode store's resolution) play as device files, which
/// needs no WebView grant and no running loopback server; anything
/// else plays as a URL.
class AudioplayersBackend implements AudioPlayerBackend {
  // Lazily created: constructing ap.AudioPlayer touches platform
  // channels, which must not happen when merely building a service
  // (e.g. in a unit test that never plays).
  ap.AudioPlayer? _player;

  ap.AudioPlayer get _audioPlayer => _player ??= ap.AudioPlayer();

  @override
  Future<void> play(Uri uri) {
    if (uri.scheme == 'file') {
      return _audioPlayer.play(ap.DeviceFileSource(uri.toFilePath()));
    }
    return _audioPlayer.play(ap.UrlSource(uri.toString()));
  }

  @override
  Future<void> playAndWait(Uri uri) async {
    final player = _audioPlayer;
    if (player.state == ap.PlayerState.playing) {
      await player.stop();
    }
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    var started = false;
    final completeSub = player.onPlayerComplete.listen(
      (_) => finish(),
      onError: (_) => finish(),
      onDone: finish,
    );
    final stateSub = player.onPlayerStateChanged.listen(
      (state) {
        if (state == ap.PlayerState.playing) {
          started = true;
        } else if (started &&
            (state == ap.PlayerState.stopped ||
                state == ap.PlayerState.paused ||
                state == ap.PlayerState.completed ||
                state == ap.PlayerState.disposed)) {
          finish();
        }
      },
      onError: (_) => finish(),
      onDone: finish,
    );
    try {
      await play(uri);
      if (player.state != ap.PlayerState.playing) {
        finish();
      }
      await done.future;
    } finally {
      await completeSub.cancel();
      await stateSub.cancel();
    }
  }

  @override
  Future<void> stop() => _player?.stop() ?? Future.value();

  @override
  Future<void> dispose() => _player?.dispose() ?? Future.value();
}

/// Three-track audio service over Task 4's [MediaStore].
///
/// Two play paths:
/// - [play]: the bound track files for the current card (set via
///   [files] / [bindFiles] by the caller that knows which note
///   fields carry the word / meaning / example audio). Resolution
///   is TRACKED, so a missing track lands in [missingCounts] under
///   its own track — the counts the settings/stats surfaces grey
///   buttons by. A missing track returns false and never blocks
///   review.
/// - [playFile]: the bridge path. Task 6's page shim posts
///   `playAudio` with the template `[sound:]` filename; the
///   session wires this as [Bridge.onPlayAudio], so a template
///   sound button actually plays instead of acking `ok` into the
///   void. Template sounds belong to no track, so their misses
///   count untracked (total only).
///
/// Missing counts are the store's cumulative counts (Task 4): a
/// store used for reporting must be scoped to the session/deck it
/// reports, never shared across decks.
class AudioService {
  AudioService({
    required this.store,
    Map<Track, String?>? files,
    AudioSettings? settings,
    // Public named parameter for a private field: it cannot be an
    // initializing formal (callers in other libraries could not
    // pass a private-named parameter), hence the ignore below.
    AudioSettingsStore? settingsStore,
    AudioPlayerBackend? player,
  })  : _files = Map.of(files ?? const {}),
        _settings = settings ?? const AudioSettings(),
        _settingsStore = settingsStore, // ignore: prefer_initializing_formals
        _player = player ?? AudioplayersBackend();

  final MediaStore store;

  final Map<Track, String?> _files;
  final AudioSettings _settings;
  final AudioSettingsStore? _settingsStore;
  final AudioPlayerBackend _player;

  /// Live settings: the store's when one is attached, else the
  /// snapshot given at construction.
  AudioSettings get settings => _settingsStore?.settings ?? _settings;

  /// Bound files for the current card, per track.
  Map<Track, String?> get files => Map.unmodifiable(_files);

  /// (Re)binds the current card's track files. Callers that know
  /// the note's fields call this when the card changes.
  void bindFiles(Map<Track, String?> files) {
    _files
      ..clear()
      ..addAll(files);
  }

  /// Plays a bound track. Returns false (and plays nothing) when
  /// the track has no bound file or the file is missing; a missing
  /// bound file is counted under its track. Manual playback
  /// ignores [AudioSettings.muted] — mute gates autoplay only.
  Future<bool> play(Track track) async {
    final filename = _files[track];
    if (filename == null || filename.isEmpty) return false;
    final uri = store.resolve(filename, track.mediaTrack);
    if (uri == null) return false;
    await _player.play(uri);
    return true;
  }

  /// Plays one template sound file (bridge `playAudio` path).
  /// Returns false when the file is missing; the miss counts
  /// untracked (total only) because a template sound belongs to
  /// no track.
  Future<bool> playFile(String filename) async {
    if (filename.isEmpty) return false;
    final uri = store.resolve(filename);
    if (uri == null) return false;
    await _player.play(uri);
    return true;
  }

  /// Plays one template sound file and waits for playback to complete
  /// (or be interrupted). Used by multi-sound autoplay sequences.
  Future<bool> playFileAndWait(String filename) async {
    if (filename.isEmpty) return false;
    final uri = store.resolve(filename);
    if (uri == null) return false;
    await _player.playAndWait(uri);
    return true;
  }

  /// Plays [track] only when [AudioSettings.shouldAutoplay] allows
  /// it. Returns false when autoplay is off or the track is
  /// missing — never throws for a missing file.
  Future<bool> maybeAutoplay(Track track) async {
    if (!settings.shouldAutoplay(track)) return false;
    return play(track);
  }

  /// Whether [track] has a bound file that exists right now.
  /// Probes with [MediaStore.exists], so checking never pollutes
  /// the missing counts — this is what greys a button out.
  bool isAvailable(Track track) {
    final filename = _files[track];
    if (filename == null || filename.isEmpty) return false;
    return store.exists(filename);
  }

  /// Current missing-media counts from the store (R3 shape).
  MissingMediaCounts get missingCounts => store.missingCounts;

  Future<void> stop() => _player.stop();

  /// Releases the playback backend (the lazily created player, if
  /// any). Called by [ReviewSession.close] so players do not
  /// accumulate across sessions.
  Future<void> dispose() => _player.dispose();
}
