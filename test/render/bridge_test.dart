import 'package:flutter_test/flutter_test.dart';
import 'package:memojourney/data/models.dart';
import 'package:memojourney/media/media_store.dart';
import 'package:memojourney/render/bridge.dart';
import 'package:memojourney/render/card_renderer.dart';
import 'package:memojourney/render/harmonization.dart';

// Fixtures shared by the renderer tests. The brief's schematic
// `CardRenderer(brokenScriptCard)` omits the note/template the
// renderer needs, so the tests below pass them as named arguments;
// the asserted behavior (load() returns normally for a broken
// script) is exactly the brief's.
final _brokenNote = Note(id: 1, mid: 7, flds: 'afraid\x1f害怕');
final _brokenNoteType = NoteType(
  id: 7000,
  name: 'Basic',
  qfmt: '<div class="card">{{Word}}<script>throw new Error(\'boom\')</script></div>',
  afmt: '<div class="card">{{Word}} — {{Meaning}}</div>',
  css: '.card { color: red; }',
  fieldNames: ['Word', 'Meaning'],
);
final _brokenCard = Card(id: 1, nid: 1, did: 1, ord: 0);

void main() {
  test('bridge round-trips audio request', () async {
    final reply = await Bridge().request({'type': 'playAudio', 'src': 'a.mp3'});
    expect(reply['status'], 'ok');
  });

  test('harmonization changes only visual tokens', () {
    final out = Harmonization.applyTokens('<div class="card">x</div>');
    expect(out, contains('background'));
    expect(out, contains('>x</div>'));
  });

  test('template script error does not break session', () async {
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: _brokenNoteType,
    );
    expect(() => page.load(), returnsNormally);
  });

  test('platform WebView configs differ', () {
    expect(Bridge.iosConfig.mediaPlaybackRequiresUserGesture, isFalse);
    expect(Bridge.androidConfig.mediaPlaybackRequiresUserGesture, isFalse);
  });

  test('renderer substitutes fields and keeps template structure', () {
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: _brokenNoteType,
    );
    final html = page.load();
    expect(html, contains('afraid'));
    expect(html, isNot(contains('{{Word}}')));
  });

  test('renderer converts sound tags to bridge elements', () {
    final noteType = NoteType(
      id: 7001,
      name: 'Basic',
      qfmt: '<div>{{Word}} [sound:a.mp3]</div>',
      afmt: '<div>{{Word}}</div>',
      css: '',
      fieldNames: ['Word'],
    );
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: noteType,
    );
    final html = page.load();
    expect(html, contains('data-sound="a.mp3"'));
    expect(html, isNot(contains('[sound:a.mp3]')));
  });

  test('renderer converts type fields to inputs, no comparison added', () {
    final noteType = NoteType(
      id: 7002,
      name: 'Basic',
      qfmt: '<div>{{type:Word}}</div>',
      afmt: '<div>{{Word}}</div>',
      css: '',
      fieldNames: ['Word'],
    );
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: noteType,
    );
    final question = page.load();
    expect(question, contains('<input'));
    // Markup-anchored (Task 14): the harmonization style block
    // legitimately mentions these class names as CSS selectors,
    // so the no-comparison property must be asserted on the
    // element, not on the bare substring.
    expect(question, isNot(contains('<span class="memo-type-answer"')));
    final answer = page.load(showAnswer: true);
    expect(answer, isNot(contains('<span class="memo-type-answer"')));
  });

  test('renderer hides the active cloze on the question side', () {
    final note = Note(id: 2, mid: 8, flds: 'Paris is the {{c1::capital}} of France');
    final noteType = NoteType(
      id: 8000,
      name: 'Cloze',
      qfmt: '<div>{{Text}}</div>',
      afmt: '<div>{{Text}}</div>',
      css: '',
      fieldNames: ['Text'],
    );
    final card = Card(id: 2, nid: 2, did: 1, ord: 0);
    final page = CardRenderer(card, note: note, noteType: noteType);
    expect(page.load(), contains('[...]'));
    expect(page.load(), isNot(contains('capital')));
    expect(page.load(showAnswer: true), contains('capital'));
  });

  test('answer side shows typed comparison only when template has a type field', () {
    final noteType = NoteType(
      id: 7003,
      name: 'Basic',
      qfmt: '<div>{{type:Word}}</div>',
      afmt: '<div>{{type:Word}}</div>',
      css: '',
      fieldNames: ['Word'],
    );
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: noteType,
      typedAnswer: 'affraid',
    );
    final answer = page.load(showAnswer: true);
    expect(answer, contains('memo-type-answer'));
    expect(answer, contains('affraid'));
    expect(answer, contains('afraid'));
  });

  test('file-set store never emits loadable sound URLs', () {
    final noteType = NoteType(
      id: 7004,
      name: 'Basic',
      qfmt: '<div>[sound:present.mp3] [sound:gone.mp3]</div>',
      afmt: '<div>x</div>',
      css: '',
      fieldNames: ['Word'],
    );
    final store = MediaStore(files: {'present.mp3'});
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: noteType,
      mediaStore: store,
    );
    final html = page.load();
    expect(html, isNot(contains('data-src')));
    expect(html, contains('data-sound="present.mp3"'));
    expect(html, contains('data-sound="gone.mp3" data-missing="true"'));
  });

  test('bridge rejects unknown types without throwing', () async {
    final reply = await Bridge().request({'type': 'explode'});
    expect(reply['status'], 'error');
  });

  test('bridge records submitted answers and grade state', () async {
    final bridge = Bridge();
    await bridge.request({'type': 'submitAnswer', 'value': 'afraid'});
    expect(bridge.lastSubmittedAnswer, 'afraid');
    await bridge.request({'type': 'gradeState', 'grade': 'good'});
    expect(bridge.lastGradeState, 'good');
  });

  test('bridge routes translateRegister and translateRequest when wired', () async {
    Map<String, Object?>? registered;
    Map<String, Object?>? requested;
    final bridge = Bridge(
      onTranslateRegister: (msg) async {
        registered = msg;
        return {'status': 'ok'};
      },
      onTranslateRequest: (msg) async {
        requested = msg;
        return {'status': 'ok'};
      },
    );

    final regReply = await bridge.request({
      'type': 'translateRegister',
      'token': 't1',
      'items': [
        {'sid': 's0', 'text': 'Hello.'},
      ],
    });
    expect(regReply['status'], 'ok');
    expect(registered?['token'], 't1');

    final reqReply = await bridge.request({
      'type': 'translateRequest',
      'token': 't1',
      'sid': 's0',
      'text': 'Hello.',
    });
    expect(reqReply['status'], 'ok');
    expect(requested?['sid'], 's0');
  });

  test('bridge rejects translate requests cleanly when unwired', () async {
    final reply = await Bridge().request({
      'type': 'translateRequest',
      'token': 't1',
      'sid': 's0',
    });
    expect(reply['status'], 'error');
  });

  test('renderer emits viewport meta tag for mobile width and no zoom', () {
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: _brokenNoteType,
    );
    final html = page.load();
    expect(
      html,
      contains(
        '<meta name="viewport" content="width=device-width, initial-scale=1.0, '
        'maximum-scale=1.0, user-scalable=no">',
      ),
    );
  });

  test('renderer bridge shim scrolls focused memo-type input into view', () {
    final page = CardRenderer(
      _brokenCard,
      note: _brokenNote,
      noteType: _brokenNoteType,
    );
    final html = page.load();
    expect(html, contains("addEventListener('focusin'"));
    expect(html, contains("addEventListener('resize'"));
    expect(html, contains('memo-type'));
    expect(html, contains('scrollIntoView'));
  });
}
