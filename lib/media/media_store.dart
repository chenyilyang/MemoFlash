import 'dart:async';
import 'dart:collection';
import 'dart:io';

/// Which card field a media reference belongs to, for missing-media
/// accounting. Task 8 consumes the per-track counts (in particular
/// [MissingMediaCounts.example]) to grey out the matching audio
/// buttons; the design doc's missing-media rule is "counted, never
/// blocking".
enum MediaTrack { word, meaning, example }

/// Snapshot of missing-media counts. Counts are per unique filename:
/// resolving the same missing file repeatedly (e.g. across re-renders)
/// never inflates them. [total] is the size of the union of all
/// buckets (tracked + untracked), so a file missing under two tracks
/// still counts once in [total].
class MissingMediaCounts {
  const MissingMediaCounts({
    required this.total,
    required this.word,
    required this.meaning,
    required this.example,
  });

  final int total;
  final int word;
  final int meaning;
  final int example;

  int countFor(MediaTrack track) => switch (track) {
        MediaTrack.word => word,
        MediaTrack.meaning => meaning,
        MediaTrack.example => example,
      };
}

/// Serves card media from the directory Task 3's importer wrote to,
/// and accounts for missing files without ever blocking review.
///
/// Two backing modes, exactly one required:
/// - [MediaStore.directory]: production mode. Presence is checked
///   against the directory on disk; returned URIs are loadable
///   `file:` URIs for the files in that directory.
/// - [MediaStore.files]: test mode. Presence is membership in the
///   given filename set; returned URIs are `file:` URIs naming the
///   file, but they point at no real path and must not be loaded —
///   use directory mode for anything that plays or displays media.
///
/// Filenames are always sanitized to their basename (Task 3 imports
/// media the same way), so a reference can never escape the media
/// directory via `../`.
///
/// Missing-file accounting: [resolve] records every miss (per unique
/// filename per track); [exists] probes without recording. Counts are
/// cumulative observations within this store's lifetime; a file that
/// appears after being counted missing stays counted — at review
/// time imports are complete, so this does not occur in practice.
///
/// Large media is never loaded into memory: [resolve] returns a URI
/// only, and [LocalMediaServer] streams file bytes on demand.
class MediaStore {
  MediaStore({
    Directory? directory,
    Set<String>? files,
    Map<String, String>? mediaMap,
  })  : _directory = directory,
        _files = files?.map(_basename).toSet(),
        _mediaMap = _buildMediaMap(mediaMap) {
    // Exactly one backing mode is required. This is a runtime
    // check, not a debug-only assert: in release, neither mode
    // would otherwise fail until first use, and both modes would
    // silently prefer file-set.
    if ((directory == null) == (files == null)) {
      throw ArgumentError(
          'MediaStore needs exactly one of directory or files');
    }
    if (directory == null && mediaMap != null) {
      throw ArgumentError('mediaMap requires a directory-backed MediaStore');
    }
  }

  final Directory? _directory;
  final Set<String>? _files;
  final Map<String, String>? _mediaMap;

  /// The backing directory in directory mode, null in file-set mode.
  Directory? get directory => _directory;

  final Set<String> _missingUntracked = {};
  final Map<MediaTrack, Set<String>> _missingByTrack = {
    for (final track in MediaTrack.values) track: <String>{},
  };

  /// Non-counting resolution to the underlying [File] in directory mode,
  /// or null when missing, unsafe, or in file-set mode.
  File? resolveFile(String filename) {
    final name = _basename(filename);
    if (name.isEmpty || name == '.' || name == '..') return null;
    final directory = _directory;
    if (directory == null) return null;
    final mediaMap = _mediaMap;
    if (mediaMap != null) {
      final mapped = mediaMap[name];
      if (mapped == null) return null;
      final file = File('${directory.path}/$mapped');
      return file.existsSync() ? file : null;
    }
    final file = File('${directory.path}/$name');
    return file.existsSync() ? file : null;
  }

  /// Non-counting presence probe. Prefer [resolve] when the caller
  /// wants the miss recorded (review/audio UI); use this when
  /// probing must not pollute the counts (e.g. the local server).
  bool exists(String filename) {
    final name = _basename(filename);
    if (name.isEmpty || name == '.' || name == '..') return false;
    final files = _files;
    if (files != null) return files.contains(name);
    return resolveFile(name) != null;
  }

  /// Returns a loadable URI for a present file, or null for a missing
  /// one. A miss is recorded under [track] when given, and always in
  /// [MissingMediaCounts.total]. A present file is never counted.
  /// An empty (or all-separator) name resolves to null WITHOUT
  /// recording: it is not a file, and counting it would inflate
  /// [MissingMediaCounts.total] with a phantom.
  Uri? resolve(String filename, [MediaTrack? track]) {
    final name = _basename(filename);
    if (name.isEmpty || name == '.' || name == '..') return null;
    final files = _files;
    if (files != null) {
      if (!files.contains(name)) {
        _recordMiss(name, track);
        return null;
      }
      // File-set mode has no real path; the URI names the file with an
      // absolute file scheme but must not be loaded (see class doc).
      return Uri(scheme: 'file', path: '/$name');
    }
    final file = resolveFile(name);
    if (file == null) {
      _recordMiss(name, track);
      return null;
    }
    return file.uri;
  }

  void _recordMiss(String name, MediaTrack? track) {
    if (track == null) {
      _missingUntracked.add(name);
    } else {
      _missingByTrack[track]!.add(name);
    }
  }

  /// Current missing-media counts (snapshot).
  MissingMediaCounts get missingCounts {
    final union = <String>{
      ..._missingUntracked,
      for (final bucket in _missingByTrack.values) ...bucket,
    };
    return MissingMediaCounts(
      total: union.length,
      word: _missingByTrack[MediaTrack.word]!.length,
      meaning: _missingByTrack[MediaTrack.meaning]!.length,
      example: _missingByTrack[MediaTrack.example]!.length,
    );
  }

  /// Every distinct filename observed missing (tracked + untracked).
  Set<String> get missingFiles => UnmodifiableSetView(<String>{
        ..._missingUntracked,
        for (final bucket in _missingByTrack.values) ...bucket,
      });

  /// Basename sanitization, mirroring the importer's: both `/` and
  /// `\` separators are stripped so a reference stays flat.
  static String _basename(String filename) {
    final slash = filename.lastIndexOf('/');
    final backslash = filename.lastIndexOf(r'\');
    final cut = slash > backslash ? slash : backslash;
    return cut < 0 ? filename : filename.substring(cut + 1);
  }

  static Map<String, String>? _buildMediaMap(Map<String, String>? raw) {
    if (raw == null) return null;
    final sanitized = <String, String>{};
    for (final entry in raw.entries) {
      final key = _basename(entry.key);
      final value = _sanitizeRelativePath(entry.value);
      if (key.isEmpty || key == '.' || key == '..' || value == null) continue;
      sanitized[key] = value;
    }
    return Map<String, String>.unmodifiable(sanitized);
  }

  static String? _sanitizeRelativePath(String path) {
    final normalized = path.replaceAll(r'\', '/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.contains(':')) {
      return null;
    }
    final segments = normalized.split('/');
    if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return null;
    }
    return segments.join('/');
  }
}

/// Loopback HTTP server over a directory-backed [MediaStore].
///
/// This is the recommended way for Task 6's WebView to load media:
/// `file:` URIs need per-platform WebView grants (WKWebView read
/// access, Android file-access flags) and break when card HTML is
/// loaded from a string, while `http://127.0.0.1:<port>/` URLs work
/// uniformly as the page base URL on both platforms. [MediaStore]
/// file URIs remain the fallback when no server is running.
///
/// The server streams file bytes ([File.openRead] piped to the
/// response) and never holds a whole file in memory. Missing files
/// answer 404; serving never records a miss (it uses [MediaStore.exists]).
class LocalMediaServer {
  LocalMediaServer(
    this.store, {
    Future<bool> Function(Uri healthUri)? healthProbe,
  }) : _healthProbe = healthProbe; // ignore: prefer_initializing_formals

  /// Loopback health-check path (two segments so it never collides
  /// with flat single-segment media filenames).
  static const String healthPath = '/__memojourney/health';

  final MediaStore store;
  final Future<bool> Function(Uri healthUri)? _healthProbe;

  HttpServer? _server;
  Future<bool>? _ensureInFlight;
  int _stopEpoch = 0;

  bool get isRunning => _server != null;

  /// Base URI for served media; throws if the server is not started.
  Uri get baseUri {
    final server = _server;
    if (server == null) {
      throw StateError('LocalMediaServer is not started.');
    }
    return Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
  }

  /// Health-check URI for this server, or null when not running.
  Uri? get healthUri {
    final server = _server;
    if (server == null) return null;
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: healthPath,
    );
  }

  /// HTTP URI for [filename] under this server's base URI, or null
  /// when the server is not running. Existence is answered by the
  /// server itself (404 for missing files).
  Uri? uriFor(String filename) {
    if (_server == null) return null;
    final segments = baseUri.pathSegments.toList()
      ..add(Uri.encodeComponent(MediaStore._basename(filename)));
    return baseUri.replace(pathSegments: segments);
  }

  /// Binds to loopback on an ephemeral port. Only directory-backed
  /// stores can be served; file-set (test) stores have no files on
  /// disk and throw [StateError].
  Future<void> start() async {
    if (_server != null) return;
    await _bind();
  }

  Future<void> _bind() async {
    final directory = store.directory;
    if (directory == null) {
      throw StateError(
          'LocalMediaServer needs a directory-backed MediaStore.');
    }
    final stopEpoch = _stopEpoch;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (stopEpoch != _stopEpoch) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen(
      (request) async {
        try {
          await _handle(request, directory);
        } catch (_) {
          try {
            request.response.statusCode = HttpStatus.internalServerError;
            await request.response.close();
          } catch (_) {
            // Response already closed; nothing left to do.
          }
        }
      },
      onError: (Object _) {
        if (identical(_server, server)) {
          _server = null;
        }
      },
      onDone: () {
        if (identical(_server, server)) {
          _server = null;
        }
      },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    _stopEpoch++;
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  /// Probes the running loopback server. Returns false if stopped,
  /// unreachable, or timed out. Never throws.
  Future<bool> checkHealth({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final uri = healthUri;
    if (uri == null) return false;
    final probe = _healthProbe;
    if (probe != null) {
      try {
        return await probe(uri).timeout(timeout);
      } catch (_) {
        return false;
      }
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.persistentConnection = false;
      final response = await request.close().timeout(timeout);
      await response.drain<void>().timeout(timeout);
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Closes the current socket (if any) and binds a fresh loopback
  /// socket unless [stop] was called concurrently.
  Future<void> restart() async {
    if (store.directory == null) {
      throw StateError(
          'LocalMediaServer needs a directory-backed MediaStore.');
    }
    final stopEpoch = _stopEpoch;
    final previous = _server;
    _server = null;
    if (previous != null) {
      try {
        await previous.close(force: true);
      } catch (_) {
        // Ignore close errors on an already broken socket.
      }
    }
    if (stopEpoch != _stopEpoch) return;
    await _bind();
  }

  /// Ensures the server is running and responsive, restarting on a
  /// fresh loopback port when stopped, unhealthy, or [forceRestart]
  /// is true. Returns true if the server was (re)started.
  Future<bool> ensureRunning({
    bool forceRestart = false,
    Duration healthTimeout = const Duration(seconds: 1),
  }) async {
    if (store.directory == null) {
      throw StateError(
          'LocalMediaServer needs a directory-backed MediaStore.');
    }
    if (!forceRestart) {
      final existing = _ensureInFlight;
      if (existing != null) return existing;
    } else {
      final existing = _ensureInFlight;
      if (existing != null) {
        try {
          await existing;
        } catch (_) {
          // Proceed with forced restart regardless of prior attempt.
        }
      }
    }
    late final Future<bool> future;
    future = () async {
      final stopEpoch = _stopEpoch;
      if (!forceRestart && _server != null) {
        final healthy = await checkHealth(timeout: healthTimeout);
        if (stopEpoch != _stopEpoch) return false;
        if (healthy) return false;
      }
      if (stopEpoch != _stopEpoch) return false;
      await restart();
      return _server != null && stopEpoch == _stopEpoch;
    }();
    _ensureInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_ensureInFlight, future)) {
        _ensureInFlight = null;
      }
    }
  }

  Future<void> _handle(HttpRequest request, Directory directory) async {
    final response = request.response;
    response.persistentConnection = false;
    final isGetOrHead = request.method == 'GET' || request.method == 'HEAD';
    if (request.uri.path == healthPath) {
      if (!isGetOrHead) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType.text;
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.contentLength = 2;
      if (request.method == 'GET') {
        response.write('ok');
      }
      await response.close();
      return;
    }
    final segments = request.uri.pathSegments;
    if (!isGetOrHead || segments.length != 1) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    // Basename-sanitize BEFORE opening: the existence check
    // basenames, but the open used the raw segment, so a request
    // like `/..%2Fcollection.db` (one segment after decoding)
    // would pass the check against a media file of that basename
    // and then open the parent directory's file — the app database
    // itself. The server's invariant is unconditional: it never
    // serves outside its directory.
    final name = MediaStore._basename(segments.single);
    final file = store.resolveFile(name);
    if (file == null) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    response.headers.contentType = _contentTypeFor(name);
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.contentLength = await file.length();
    if (request.method == 'GET') {
      await response.addStream(file.openRead());
    }
    await response.close();
  }

  static ContentType _contentTypeFor(String filename) {
    final dot = filename.lastIndexOf('.');
    final ext = dot < 0 ? '' : filename.substring(dot + 1).toLowerCase();
    return switch (ext) {
      'mp3' => ContentType('audio', 'mpeg'),
      'ogg' || 'oga' => ContentType('audio', 'ogg'),
      'wav' => ContentType('audio', 'wav'),
      'm4a' => ContentType('audio', 'mp4'),
      'opus' => ContentType('audio', 'opus'),
      'flac' => ContentType('audio', 'flac'),
      'aac' => ContentType('audio', 'aac'),
      'jpg' || 'jpeg' => ContentType('image', 'jpeg'),
      'png' => ContentType('image', 'png'),
      'gif' => ContentType('image', 'gif'),
      'webp' => ContentType('image', 'webp'),
      'svg' => ContentType('image', 'svg+xml'),
      'bmp' => ContentType('image', 'bmp'),
      'tif' || 'tiff' => ContentType('image', 'tiff'),
      'avif' => ContentType('image', 'avif'),
      'otf' => ContentType('font', 'otf'),
      'ttf' => ContentType('font', 'ttf'),
      'woff' => ContentType('font', 'woff'),
      'woff2' => ContentType('font', 'woff2'),
      _ => ContentType.binary,
    };
  }
}
