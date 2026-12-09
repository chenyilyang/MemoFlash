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
  MediaStore({Directory? directory, Set<String>? files})
      : _directory = directory,
        _files = files?.map(_basename).toSet() {
    // Exactly one backing mode is required. This is a runtime
    // check, not a debug-only assert: in release, neither mode
    // would otherwise fail until first use, and both modes would
    // silently prefer file-set.
    if ((directory == null) == (files == null)) {
      throw ArgumentError(
          'MediaStore needs exactly one of directory or files');
    }
  }

  final Directory? _directory;
  final Set<String>? _files;

  /// The backing directory in directory mode, null in file-set mode.
  Directory? get directory => _directory;

  final Set<String> _missingUntracked = {};
  final Map<MediaTrack, Set<String>> _missingByTrack = {
    for (final track in MediaTrack.values) track: <String>{},
  };

  /// Non-counting presence probe. Prefer [resolve] when the caller
  /// wants the miss recorded (review/audio UI); use this when
  /// probing must not pollute the counts (e.g. the local server).
  bool exists(String filename) {
    final name = _basename(filename);
    if (name.isEmpty) return false;
    final files = _files;
    if (files != null) return files.contains(name);
    return File('${_directory!.path}/$name').existsSync();
  }

  /// Returns a loadable URI for a present file, or null for a missing
  /// one. A miss is recorded under [track] when given, and always in
  /// [MissingMediaCounts.total]. A present file is never counted.
  /// An empty (or all-separator) name resolves to null WITHOUT
  /// recording: it is not a file, and counting it would inflate
  /// [MissingMediaCounts.total] with a phantom.
  Uri? resolve(String filename, [MediaTrack? track]) {
    final name = _basename(filename);
    if (name.isEmpty) return null;
    if (!exists(name)) {
      if (track == null) {
        _missingUntracked.add(name);
      } else {
        _missingByTrack[track]!.add(name);
      }
      return null;
    }
    final directory = _directory;
    if (directory == null) {
      // File-set mode has no real path; the URI names the file with an
      // absolute file scheme but must not be loaded (see class doc).
      return Uri(scheme: 'file', path: '/$name');
    }
    return File('${directory.path}/$name').uri;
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
  LocalMediaServer(this.store);

  final MediaStore store;

  HttpServer? _server;

  bool get isRunning => _server != null;

  /// Base URI for served media; throws if the server is not started.
  Uri get baseUri {
    final server = _server;
    if (server == null) {
      throw StateError('LocalMediaServer is not started.');
    }
    return Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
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
    final directory = store.directory;
    if (directory == null) {
      throw StateError(
          'LocalMediaServer needs a directory-backed MediaStore.');
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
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
    });
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest request, Directory directory) async {
    final response = request.response;
    final segments = request.uri.pathSegments;
    if (request.method != 'GET' || segments.length != 1) {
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
    if (!store.exists(name)) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final file = File('${directory.path}/$name');
    response.headers.contentType = _contentTypeFor(name);
    response.contentLength = await file.length();
    await response.addStream(file.openRead());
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
      _ => ContentType.binary,
    };
  }
}
