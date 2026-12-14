import 'dart:collection';

import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import '../render/harmonization.dart';
import 'language_catalog.dart';
import 'sentence_sanitizer.dart';
import 'source_language_resolver.dart';
import 'translation_service.dart';

/// Mediates between injected WebView scripts ([Bridge]) and [TranslationService].
///
/// Enforces strict whitelisting:
/// - Only accepts messages carrying the current card-side [token].
/// - Only translates sentence IDs (`sid`) previously registered for that token,
///   and verifies that `text` matches the registered sentence and length limit.
/// - Applies a sliding-window rate limit.
/// - Discards stale responses if [invalidate] or a new [beginCardSide] occurs.
class TranslationBridgeController {
  TranslationBridgeController({
    required this.translationService,
    required this.onPushScript,
    this.onConfirmCellularDownload,
    this.maxRequestsPerWindow = 20,
    this.rateWindow = const Duration(seconds: 10),
  });

  final TranslationService translationService;
  final void Function(String jsScript) onPushScript;
  final CellularDownloadConfirmer? onConfirmCellularDownload;
  final int maxRequestsPerWindow;
  final Duration rateWindow;

  static final RegExp _sidPattern = RegExp(r'^[A-Za-z0-9_-]{1,32}$');

  String? _activeToken;
  int _tokenCounter = 0;
  String? _currentCardKey;
  CardLanguageContext _currentContext = const CardLanguageContext();
  bool _currentRevealed = false;
  int _currentActiveClozeOrd = 0;

  final Map<String, String> _whitelist = <String, String>{};
  final Map<String, TranslateLanguage> _cardSourceOverrides =
      <String, TranslateLanguage>{};
  final Queue<DateTime> _requestTimestamps = Queue<DateTime>();

  /// Current active token for the injected card side, or null if inactive.
  String? get activeToken => _activeToken;

  /// Starts a new card-side injection session if translation is available.
  /// Returns the JS injection script, or null when unavailable.
  String? beginCardSide({
    required String cardKey,
    required CardLanguageContext context,
    required bool revealed,
    int activeClozeOrd = 0,
    String? localeHint,
    String sampleText = '',
  }) {
    invalidate();
    if (!translationService.isAvailable ||
        translationService.isBlockedByDeletedModelSync(
          context: context,
          sampleText: sampleText,
        )) {
      return null;
    }
    _tokenCounter++;
    final token = 'mj_${DateTime.now().microsecondsSinceEpoch}_$_tokenCounter';
    _activeToken = token;
    _currentCardKey = cardKey;
    _currentContext = context;
    _currentRevealed = revealed;
    _currentActiveClozeOrd = activeClozeOrd;
    return Harmonization.translationInjectionScript(
      token: token,
      localeHint: localeHint,
    );
  }

  /// Invalidates the active token and clears the sentence whitelist.
  void invalidate() {
    _activeToken = null;
    _whitelist.clear();
  }

  /// Registers whitelisted `(sid, text)` pairs from the current injected script.
  Future<Map<String, Object?>> handleRegister(
    Map<String, Object?> message,
  ) async {
    final token = message['token'];
    if (_activeToken == null || token != _activeToken) {
      return {'status': 'error', 'message': 'invalid token'};
    }
    final items = message['items'];
    if (items is! List) {
      return {'status': 'error', 'message': 'items must be a list'};
    }
    for (final item in items.take(100)) {
      if (item is! Map) continue;
      final sid = item['sid'];
      final text = item['text'];
      if (sid is! String || !_sidPattern.hasMatch(sid)) continue;
      if (text is! String ||
          text.length > SentenceSanitizer.maxSentenceLength) {
        continue;
      }
      final cleaned = SentenceSanitizer.sanitize(
        text,
        revealed: _currentRevealed,
        activeClozeOrd: _currentActiveClozeOrd,
      );
      if (!SentenceSanitizer.isTranslatable(cleaned)) continue;
      _whitelist[sid] = text;
    }
    return {'status': 'ok'};
  }

  /// Handles a whitelisted translation request and pushes UI updates back to JS.
  Future<Map<String, Object?>> handleRequest(
    Map<String, Object?> message,
  ) async {
    final requestToken = message['token'];
    if (_activeToken == null || requestToken != _activeToken) {
      return {'status': 'error', 'message': 'stale or invalid token'};
    }
    final sid = message['sid'];
    final text = message['text'];
    if (sid is! String || text is! String) {
      return {'status': 'error', 'message': 'sid and text required'};
    }
    final expected = _whitelist[sid];
    if (expected == null || expected != text) {
      return {'status': 'error', 'message': 'unregistered sentence'};
    }
    if (text.length > SentenceSanitizer.maxSentenceLength) {
      return {'status': 'error', 'message': 'sentence too long'};
    }

    if (!_allowRate()) {
      return {'status': 'error', 'message': 'rate limit exceeded'};
    }

    TranslateLanguage? sourceOverride;
    final rawSource = message['sourceLang'];
    if (rawSource != null) {
      if (rawSource is! String) {
        return {'status': 'error', 'message': 'invalid sourceLang'};
      }
      sourceOverride = LanguageCatalog.fromBcp47(rawSource);
      if (sourceOverride == null) {
        return {'status': 'error', 'message': 'unsupported sourceLang'};
      }
      final cardKey = _currentCardKey;
      if (cardKey != null) {
        _cardSourceOverrides[cardKey] = sourceOverride;
      }
    } else if (_currentCardKey != null) {
      sourceOverride = _cardSourceOverrides[_currentCardKey!];
    }

    final outcome = await translationService.translateSentence(
      rawText: expected,
      context: _currentContext,
      sourceOverride: sourceOverride,
      revealed: _currentRevealed,
      activeClozeOrd: _currentActiveClozeOrd,
      onProgress: (stage) {
        if (_activeToken != requestToken) return;
        if (stage == 'downloading' || stage == 'translating') {
          _push({
            'token': requestToken,
            'sid': sid,
            'status': stage,
          });
        }
      },
      confirmCellularDownload: onConfirmCellularDownload == null
          ? null
          : (missingModels) async {
              if (_activeToken != requestToken) return false;
              final confirmed = await onConfirmCellularDownload!(missingModels);
              if (_activeToken != requestToken) return false;
              return confirmed;
            },
    );

    if (_activeToken != requestToken) {
      return {'status': 'ok'};
    }

    switch (outcome) {
      case TranslationSuccess(:final translatedText):
        _push({
          'token': requestToken,
          'sid': sid,
          'status': 'translated',
          'translatedText': translatedText,
        });
      case TranslationSameLanguage():
        _push({
          'token': requestToken,
          'sid': sid,
          'status': 'sameLanguage',
        });
      case TranslationDownloadCancelled():
        _push({
          'token': requestToken,
          'sid': sid,
          'status': 'cancelled',
        });
      case TranslationNeedsSourceConfirmation(:final candidates):
        final list = candidates.isEmpty
            ? LanguageCatalog.orderedLanguages().take(5).toList()
            : candidates;
        _push({
          'token': requestToken,
          'sid': sid,
          'status': 'chooseSource',
          'candidates': [
            for (final c in list)
              {
                'code': c.bcpCode,
                'label': LanguageCatalog.displayName(c),
              },
          ],
        });
      case TranslationFailed(:final message):
        _push({
          'token': requestToken,
          'sid': sid,
          'status': 'error',
          'message': message,
        });
    }
    return {'status': 'ok'};
  }

  bool _allowRate() {
    final now = DateTime.now();
    while (_requestTimestamps.isNotEmpty &&
        now.difference(_requestTimestamps.first) > rateWindow) {
      _requestTimestamps.removeFirst();
    }
    if (_requestTimestamps.length >= maxRequestsPerWindow) {
      return false;
    }
    _requestTimestamps.addLast(now);
    return true;
  }

  void _push(Map<String, Object?> payload) {
    onPushScript(Harmonization.applyTranslationPayloadScript(payload));
  }
}
