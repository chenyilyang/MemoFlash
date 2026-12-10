import 'dart:async';

/// Platform WebView configuration for one platform's WebView.
///
/// These values map to the widget layer's controller settings
/// (webview_flutter: `WebViewController.setJavaScriptMode`,
/// `setMediaPlaybackRequiresUserGesture`, platform-specific
/// creation params). The design doc requires autoplay without a
/// user gesture on both platforms (iOS WKWebView defaults to
/// requiring a gesture for audio; Android's system WebView differs
/// in file access), so both configs pin
/// [mediaPlaybackRequiresUserGesture] to false.
class WebViewConfig {
  const WebViewConfig({
    required this.mediaPlaybackRequiresUserGesture,
    this.allowsInlineMediaPlayback = true,
    this.javaScriptEnabled = true,
    this.allowFileAccess = true,
  });

  /// False on both platforms: card audio may autoplay (the design
  /// doc's autoplay rule; Task 8 owns the mute setting).
  final bool mediaPlaybackRequiresUserGesture;

  /// Inline playback (no fullscreen takeover) on both platforms.
  final bool allowsInlineMediaPlayback;

  /// Templates are HTML/CSS/JS by design; JS must be enabled for
  /// custom-template interactions to work at all.
  final bool javaScriptEnabled;

  /// Local media loading (loopback server base URL; file URIs as
  /// fallback). Android needs this explicitly; WKWebView gates file
  /// access through read-access URLs instead.
  final bool allowFileAccess;
}

/// JSON bridge between card-page JavaScript and native Dart.
///
/// The page-side shim (see [CardRenderer]) posts messages of the
/// form `{'type': ..., ...}`; the widget layer forwards them to
/// [request] (webview_flutter `JavaScriptChannel` named
/// `MemoBridgeChannel`). Channels (brief-pinned):
/// - `playAudio` (`src`): native audio playback. With no handler
///   wired, the request is acknowledged with `ok` — Task 8 wires
///   real playback via [onPlayAudio].
/// - `submitAnswer` (`value`): a `{{type:}}` input answer, recorded
///   in [lastSubmittedAnswer] for Task 7's grading flow.
/// - `gradeState` (`grade`): grading-state sync, recorded in
///   [lastGradeState].
///
/// The bridge never throws for unknown or malformed messages: it
/// answers with `{'status': 'error', ...}` instead, so a template
/// script error can never crash the review session from this side.
/// A handler that throws is likewise converted to an error reply.
class Bridge {
  Bridge({
    this.onPlayAudio,
    this.onSubmitAnswer,
    this.onGradeState,
    this.onTranslateRegister,
    this.onTranslateRequest,
  });

  /// iOS (WKWebView) configuration.
  static const WebViewConfig iosConfig = WebViewConfig(
    mediaPlaybackRequiresUserGesture: false,
  );

  /// Android (system WebView / Chromium) configuration.
  static const WebViewConfig androidConfig = WebViewConfig(
    mediaPlaybackRequiresUserGesture: false,
  );

  /// Called for `playAudio` messages when wired (Task 8). Receives
  /// the sound filename from the template's `[sound:]` tag.
  final FutureOr<void> Function(String src)? onPlayAudio;

  /// Called for `submitAnswer` messages when wired (Task 7).
  final FutureOr<void> Function(String value)? onSubmitAnswer;

  /// Called for `gradeState` messages when wired (Task 7).
  final FutureOr<void> Function(String grade)? onGradeState;

  /// Called when the harmonization translation injector registers
  /// whitelisted sentences for the current card side.
  final FutureOr<Map<String, Object?>> Function(Map<String, Object?> message)?
      onTranslateRegister;

  /// Called when the user taps an injected sentence translation button.
  final FutureOr<Map<String, Object?>> Function(Map<String, Object?> message)?
      onTranslateRequest;

  /// Last answer received via `submitAnswer`, if any.
  String? lastSubmittedAnswer;

  /// Last grade state received via `gradeState`, if any.
  String? lastGradeState;

  /// Handles one JSON message from the page and returns a reply
  /// map. Always completes normally with a `status` of `ok` or
  /// `error`; never throws.
  Future<Map<String, Object?>> request(Map<String, Object?> message) async {
    try {
      switch (message['type']) {
        case 'playAudio':
          final src = message['src'];
          if (src is! String || src.isEmpty) {
            return _error('playAudio requires a non-empty src');
          }
          await onPlayAudio?.call(src);
          return {'status': 'ok'};
        case 'submitAnswer':
          final value = message['value'];
          if (value is! String) {
            return _error('submitAnswer requires a string value');
          }
          lastSubmittedAnswer = value;
          await onSubmitAnswer?.call(value);
          return {'status': 'ok'};
        case 'gradeState':
          final grade = message['grade'];
          if (grade is! String) {
            return _error('gradeState requires a string grade');
          }
          lastGradeState = grade;
          await onGradeState?.call(grade);
          return {'status': 'ok'};
        case 'translateRegister':
          final handler = onTranslateRegister;
          if (handler == null) {
            return _error('translateRegister is not enabled');
          }
          return await handler(message);
        case 'translateRequest':
          final handler = onTranslateRequest;
          if (handler == null) {
            return _error('translateRequest is not enabled');
          }
          return await handler(message);
        default:
          return _error('unknown message type: ${message['type']}');
      }
    } catch (e) {
      return _error('$e');
    }
  }

  Map<String, Object?> _error(String message) =>
      {'status': 'error', 'message': message};
}
