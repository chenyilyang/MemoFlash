# MemoJourney （忆途）

An Anki-compatible flashcard app for iOS and Android, built with Flutter.

MemoJourney imports real `.apkg` decks and reviews them with the same
scheduling Anki users expect — while rendering each card exactly the way its
template designed it.

## What it does

- **Full `.apkg` import** on an Anki-compatible data model: cards, notes,
  media, subdecks, and scheduling state.
- **FSRS-6 scheduling**, with mutual recognition of Anki's scheduling state
  (no parameter optimization in phase 1).
- **Faithful template rendering**: card bodies are rendered by their own
  custom HTML/CSS/JS templates in a WebView — including `{{type:}}` fields,
  `[sound:]` tags, cloze syntax, image occlusion, LaTeX, and template
  interactions such as conjugation coloring and show-examples buttons.
  Generic controls (buttons, inputs, links) are visually unified with the
  app shell; meaning-bearing styles are left untouched.
- **Audio and images at scale**, with tolerance for missing media.
- **Four-grade review**, deck home, import page, statistics, and settings.

## Acceptance

Acceptance is checked against real decks: the top 5 highest-rated free
shared decks on AnkiWeb by 👍 count (GRE, 4000 Essential English Words,
JLPT N1–N5, 5000 French words, 考研词汇）. A deck only counts as supported
when its custom templates render and interact exactly as designed.

## Platforms

iOS and Android from phase 1, from a single Flutter codebase. Linux, macOS,
Windows, and web targets exist in the tree as Flutter scaffolding; desktop
review is not the phase-1 target.

## Getting started

```sh
flutter pub get
flutter run
```

## Tests

```sh
flutter test
```

The acceptance tests in `test/acceptance/` need the top-5 AnkiWeb decks.
Those decks are third-party shared decks and are **not** included in this
repository — download them from [AnkiWeb](https://ankiweb.net/shared/decks/)
into `test/fixtures/top5/` (`gre.apkg`, `essential.apkg`, `jlpt.apkg`,
`french.apkg`, `kaoyan.apkg`). The small fixtures in `test/fixtures/`
(`mini.apkg`, `broken-row.apkg`, `missing-media.apkg`, `corrupt.apkg`) are
included and cover the import edge cases.

## Status

Phase 1, in active development. The visual shell was redesigned in
November 2026 (editorial-greeting style, deep-teal accent); the card body
remains template-rendered by design. Dark mode, sync, backup, daily caps,
and points are deferred to phase 2.

## License

MIT — see [LICENSE](LICENSE).
